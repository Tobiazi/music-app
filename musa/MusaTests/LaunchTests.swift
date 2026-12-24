import SwiftUI
import UIKit
import XCTest
@testable import Musa

/// What the launch reads ahead of time and what it notes in the log.
@MainActor
final class LaunchTests: XCTestCase {
    private struct SavedColors: Codable {
        var colors: [String: [Double]]
        var order: [String]?
    }

    private let colorsKey = "artwork-colours"
    private var before: SavedColors?

    override func setUp() async throws {
        before = DiskCache.load(SavedColors.self, key: colorsKey)
    }

    override func tearDown() async throws {
        if let before { DiskCache.save(before, key: colorsKey) } else { DiskCache.remove(key: colorsKey) }
    }

    func testLaunchTimeLine() {
        XCTAssertEqual(LaunchTime.line(sinceInit: .milliseconds(412), beforeInit: nil), "First page after 412 ms")
        XCTAssertEqual(
            LaunchTime.line(sinceInit: .milliseconds(412), beforeInit: .milliseconds(200)),
            "First page after 412 ms, 612 ms after the process started"
        )
        // Started in the background for a play command and opened an hour later.
        XCTAssertNil(LaunchTime.line(sinceInit: .seconds(3600), beforeInit: .milliseconds(200)))
    }

    func testCoverColorsReadAheadAreTheSame() throws {
        let url = try XCTUnwrap(URL(string: "https://covers.invalid/\(UUID().uuidString)/160x160.jpg"))
        let broken = "https://covers.invalid/broken.jpg"
        DiskCache.save(
            SavedColors(colors: [url.absoluteString: [0.25, 0.5, 0.75], broken: [1]], order: [broken, url.absoluteString]),
            key: colorsKey
        )
        for colors in [ArtworkColors(), ArtworkColors(early: ArtworkColors.startLoading())] {
            XCTAssertEqual(colors.color(for: url), UIColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1))
            XCTAssertNil(colors.color(for: URL(string: broken)))
            XCTAssertNil(colors.color(for: nil))
        }
        DiskCache.remove(key: colorsKey)
        XCTAssertNil(ArtworkColors(early: ArtworkColors.startLoading()).color(for: url))
    }

    /// A new colour is saved with the ones from before, in the order they came.
    func testCoverColorsAreSaved() async throws {
        let id = UUID().uuidString
        let old = "https://covers.invalid/\(id)/old.jpg"
        let new = try XCTUnwrap(URL(string: "https://covers.invalid/\(id)/new.jpg"))
        DiskCache.save(SavedColors(colors: [old: [0.25, 0.5, 0.75]], order: [old]), key: colorsKey)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        // A cover saved with a download, so no request is made.
        let file = ImageStore.localFile(for: new)
        try picture.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let colors = ArtworkColors()
        await colors.load(new)
        var saved: SavedColors?
        for _ in 0..<100 {
            saved = DiskCache.load(SavedColors.self, key: colorsKey)
            if saved?.order?.count == 2 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(saved?.order, [old, new.absoluteString])
        XCTAssertEqual(saved?.colors[old], [0.25, 0.5, 0.75])
        XCTAssertGreaterThan(saved?.colors[new.absoluteString]?.first ?? 0, 0.9)
        XCTAssertNotNil(colors.color(for: new))
    }

    // MARK: - Logs page

    func testTheSharedLogTextIsTheSameAsTheCopiedOne() async {
        let entries = (1...20).map { id in
            AppLog.Entry(
                id: id, date: Date(timeIntervalSince1970: 1_800_000_000 + Double(id)), category: id.isMultiple(of: 2) ? .app : .network,
                text: "Entry \(id)\nsecond line", isError: id.isMultiple(of: 5)
            )
        }
        for part in [entries, Array(entries.prefix(1)), []] {
            let shared = await LogsView.text(of: part)
            XCTAssertEqual(shared, AppLog.text(part))
        }
    }

    // MARK: - New releases

    private actor Counter {
        private(set) var running = 0
        private(set) var most = 0

        func start() {
            running += 1
            most = max(most, running)
        }

        func end() { running -= 1 }
    }

    func testFourArtistsAtATimeAndEachOnce() async {
        for count in [0, 1, 3, 4, 5, 41] {
            let counter = Counter()
            let answers = await UpdatesStore.answers(for: Array(0..<count), atOnce: 4) { item -> Int? in
                await counter.start()
                // The first one is slow and mustn't hold up the others.
                try? await Task.sleep(for: .milliseconds(item == 0 ? 60 : 2))
                await counter.end()
                return item == 3 ? nil : item
            }
            XCTAssertEqual(answers.count, count)
            XCTAssertEqual(answers.compactMap { $0 }.sorted(), (0..<count).filter { $0 != 3 })
            let most = await counter.most
            XCTAssertLessThanOrEqual(most, 4)
        }
    }

    func testDayStringFollowsTheTimeZone() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        // 2027-01-15 08:00 in Greenwich.
        let ahead = try XCTUnwrap(TimeZone(secondsFromGMT: 14 * 3600)), behind = try XCTUnwrap(TimeZone(secondsFromGMT: -11 * 3600))
        XCTAssertEqual(UpdatesStore.dayString(date, in: .gmt), "2027-01-15")
        XCTAssertEqual(UpdatesStore.dayString(date, in: ahead), "2027-01-15")
        XCTAssertEqual(UpdatesStore.dayString(date, in: behind), "2027-01-14")
        XCTAssertEqual(UpdatesStore.dayString(date, in: .gmt), "2027-01-15")
    }
}
