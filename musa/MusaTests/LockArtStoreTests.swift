import AVFoundation
import UIKit
import XCTest
@testable import Musa

/// The clip store, the measured load time, the status and the log of the
/// lock screen artwork, with awkward input.
final class LockArtStoreTests: XCTestCase {
    private struct Refused: Error {}

    private actor Counter {
        private(set) var count = 0
        func add() { count += 1 }
    }

    /// Clips a test left in the store.
    private var left: [URL] = []

    override func tearDownWithError() throws {
        for url in left { try? FileManager.default.removeItem(at: url) }
        left = []
    }

    private func newID(_ start: String = "test") -> String { "\(start)-\(UUID().uuidString)" }

    /// Waits without giving way to a cancellation, as work in progress does.
    private static func pause(_ seconds: Double) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { done.resume() }
        }
    }

    private static func write(_ text: String, _ target: URL, _ ext: String = "mp4") throws -> URL {
        let file = target.appendingPathExtension(ext)
        try Data(text.utf8).write(to: file)
        return file
    }

    // MARK: - Load times

    /// One sample taken after the screen was off for a while
    /// makes the next clip start seconds ahead of the song.
    func testOneLateAskDoesNotSetTheLoadTime() {
        let times = LockScreenArt.LoadTimes()
        times.add(1.2)
        times.add(12)
        XCTAssertEqual(times.typical, 1.5, accuracy: 0.001)
    }

    func testLoadTimesIgnoreWhatIsNoTime() {
        let times = LockScreenArt.LoadTimes()
        for seconds in [Double.nan, .infinity, -.infinity, -0.001, 30, 1e12] { times.add(seconds) }
        XCTAssertEqual(times.typical, 1.8, accuracy: 0.001)
        times.add(0)
        XCTAssertEqual(times.typical, 0.3, accuracy: 0.001)
    }

    func testLoadTimesForgetOldOnes() {
        let times = LockScreenArt.LoadTimes()
        for _ in 0..<9 { times.add(4) }
        for _ in 0..<9 { times.add(1) }
        XCTAssertEqual(times.typical, 1.3, accuracy: 0.001)
    }

    // MARK: - The clip store

    func testAClipIsMadeOnceAndFoundAgain() async throws {
        let store = LockArtStore.shared
        let id = newID(), counter = Counter()
        let make: @Sendable (URL) async throws -> URL = { target in
            await counter.add()
            await Self.pause(0.3)
            return try Self.write("clip", target)
        }
        let before = await store.has(id)
        XCTAssertFalse(before)
        async let first = store.clip(id: id, requested: false, make: make)
        async let second = store.clip(id: id, requested: false, make: make)
        let both = await [first, second]
        let url = try XCTUnwrap(both[0])
        left.append(url)
        XCTAssertEqual(both[0], both[1])
        let third = await store.clip(id: id, requested: false, make: make)
        XCTAssertEqual(third, url)
        let made = await counter.count
        XCTAssertEqual(made, 1)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "clip")
        let after = await store.has(id)
        XCTAssertTrue(after)
    }

    func testAFailedClipIsMadeAgainWhenAsked() async throws {
        let store = LockArtStore.shared
        let id = newID()
        let failed = await store.clip(id: id, requested: false) { _ in throw Refused() }
        XCTAssertNil(failed)
        let made = await store.clip(id: id, requested: false) { try Self.write("clip", $0) }
        left.append(try XCTUnwrap(made))
    }

    /// One of two that wait stops waiting: the other still gets the clip.
    func testOneWaiterLeavingKeepsTheMaking() async throws {
        let store = LockArtStore.shared
        let id = newID()
        let make: @Sendable (URL) async throws -> URL = { target in
            await Self.pause(0.5)
            try Task.checkCancellation()
            return try Self.write("clip", target)
        }
        let stays = Task { await store.clip(id: id, requested: false, make: make) }
        let leaves = Task { await store.clip(id: id, requested: false, make: make) }
        await Self.pause(0.1)
        leaves.cancel()
        let url = await stays.value
        left.append(try XCTUnwrap(url))
    }

    /// A clip asked for while its cancelled making winds down
    /// must be made, not answered with none.
    func testAClipAskedAgainAfterACancelIsMade() async throws {
        let store = LockArtStore.shared
        let id = newID()
        let first = Task {
            await store.clip(id: id, requested: false) { target in
                await Self.pause(1)
                try Task.checkCancellation()
                return try Self.write("old", target)
            }
        }
        await Self.pause(0.2)
        first.cancel()
        await Self.pause(0.2)
        let again = await store.clip(id: id, requested: false) { try Self.write("new", $0) }
        if let again { left.append(again) }
        _ = await first.value
        XCTAssertNotNil(again)
    }

    /// A cover's Motion JPEG clip goes only once a better one is
    /// made. Offline the new try fails, and the old clip is all there is.
    func testACoverClipStaysWhenItCannotBeMadeAgain() async throws {
        ClipWriter.setH264Refused(false)
        let store = LockArtStore.shared
        let id = newID("cover")
        let made = await store.clip(id: id, requested: false) { try Self.write("jpeg", $0, "mov") }
        let old = try XCTUnwrap(made)
        left.append(old)
        XCTAssertEqual(old.pathExtension, "mov")
        let again = await store.clip(id: id, requested: false) { _ in throw Refused() }
        XCTAssertNotNil(again)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
    }

    /// Ids with signs that can't be in a file name.
    func testIdsBecomeSafeFileNames() async throws {
        let store = LockArtStore.shared
        let id = newID("../a b/ä.♪")
        let made = await store.clip(id: id, requested: false) { try Self.write("clip", $0) }
        let url = try XCTUnwrap(made)
        left.append(url)
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "LockArt")
        XCTAssertFalse(url.deletingPathExtension().lastPathComponent.contains("."))
    }

    func testTrimmingAtItsEdges() {
        let now = Date()
        func file(_ name: String, _ age: Double, _ size: Int) -> LockArtStore.StoredFile {
            .init(name: name, date: now.addingTimeInterval(-age), size: size)
        }
        XCTAssertEqual(LockArtStore.toRemove([], limit: 0, pinned: []), [])
        let files = [file("tl-a-0.mp4", 1, 50), file("tl-b-0.mp4", 2, 50), file("tl-c-0.mp4", 3, 1)]
        XCTAssertEqual(LockArtStore.toRemove(files, limit: 100, pinned: []), ["tl-c-0.mp4"], "exactly full stays")
        XCTAssertEqual(LockArtStore.toRemove(files, limit: 0, pinned: ["tl-"]), [], "pinned stays without any room")
        XCTAssertEqual(LockArtStore.toRemove(files, limit: 0, pinned: [], shown: ["tl-b-0"]), ["tl-a-0.mp4", "tl-c-0.mp4"])
        let joined = (0..<4).map { file("tl-a-0-to-3-from-\($0).mp4", Double($0), 1000) }
        XCTAssertEqual(LockArtStore.toRemove(joined, limit: 0, pinned: ["tl-a"]),
                       ["tl-a-0-to-3-from-2.mp4", "tl-a-0-to-3-from-3.mp4"], "two joined clips stay, pinned or not")
    }

    // MARK: - Status, log and diagnostics

    @MainActor func testStatusTimes() {
        XCTAssertEqual(LockArtStatus.time(0), "0:00")
        XCTAssertEqual(LockArtStatus.time(-5), "0:00")
        XCTAssertEqual(LockArtStatus.time(59.4), "0:59")
        XCTAssertEqual(LockArtStatus.time(59.6), "1:00")
        XCTAssertEqual(LockArtStatus.time(3725), "62:05")
    }

    /// "Chocolate" has "late" in it.
    func testASongTitleIsNoError() throws {
        let mark = UUID().uuidString
        LockArtLog.note("Next song Chocolate \(mark): 14 clips made ahead in 20 s")
        let entry = try XCTUnwrap(AppLog.entries.last { $0.text.contains(mark) })
        XCTAssertFalse(entry.isError)
        XCTAssertTrue(try XCTUnwrap(LockArtLog.recent.first { $0.contains(mark) }).contains("Chocolate"))
    }

    func testTheLogKeepsTheLast400() {
        for number in 0..<450 { LockArtLog.note("Test entry \(number)") }
        XCTAssertLessThanOrEqual(LockArtLog.recent.count, 400)
    }

    func testEveryBlockerIsNamed() {
        let all = LockScreenDiagnostics(
            lowPowerMode: true, reduceMotion: true, videoAutoplay: false, supportsTallArtwork: false, animatedKeys: ["k"], h264Refused: true
        )
        XCTAssertEqual(all.blockers.count, 4)
        XCTAssertTrue(all.blockers.contains { $0.contains("Reduce Motion") })
        XCTAssertTrue(all.blockers.contains { $0.contains("Auto-Play") })
        XCTAssertTrue(all.blockers.contains { $0.contains("iOS 26") })
        XCTAssertTrue(all.summary.contains("H.264 refused"))
    }

    // MARK: - Processor share

    @MainActor func testProcessorShareAtItsEdges() throws {
        let now = Date()
        XCTAssertNil(CPUBudget.share([]))
        // The clock was set back between two samples.
        XCTAssertNil(CPUBudget.share([(now, 10), (now.addingTimeInterval(-3600), 20)]))
        XCTAssertNil(CPUBudget.share([(now, 10), (now, 10)]))
        XCTAssertEqual(try XCTUnwrap(CPUBudget.share([(now, 10), (now.addingTimeInterval(5), 10)])), 0, accuracy: 0.0001)
        XCTAssertGreaterThan(CPUBudget.used(), 0)
    }

    // MARK: - The order of parts

    func testPartsAreMadeFromWhereTheSongWillBe() {
        func order(_ position: Double, _ makeTime: Double, _ count: Int = 14) -> [Int] {
            LockScreenArt.order(position: position, makeTime: makeTime, count: count)
        }
        XCTAssertEqual(order(0, 5).first, 0, "quick making starts with the first part")
        XCTAssertEqual(order(0, 25).first, 1)
        XCTAssertEqual(order(100, 3).first, 7)
        XCTAssertEqual(order(400, 3).first, 13, "past the end the last part comes first")
        XCTAssertEqual(order(0, 5, 1), [0])
        for position in [0.0, 14, 100, 400] {
            XCTAssertEqual(order(position, 3).sorted(), Array(0..<14), "every part once")
        }
    }

    // MARK: - Ids and crops

    func testPartIdsFromThePrefixAreTheSame() {
        let song = LyricTimeline(trackID: "1", lines: [.init(start: 1, text: "A")], style: .record, duration: 40)
        let options = LockScreenArt.standardOptions
        for chunk in 0..<song.chunkCount {
            for hasLook in [true, false] {
                XCTAssertEqual(
                    LockScreenArt.chunkID(prefix: LockScreenArt.timelinePrefix(song), chunk, hasLook: hasLook, options: options),
                    LockScreenArt.chunkID(song, chunk, hasLook: hasLook, options: options)
                )
            }
        }
    }

    /// One look into the folder finds what asking for each clip finds.
    func testMadeClipsAreFoundTogether() async throws {
        let store = LockArtStore.shared
        let video = newID("tl"), movie = newID("tl.♪"), missing = newID("tl")
        let first = await store.clip(id: video, requested: false) { try Self.write("clip", $0) }
        left.append(try XCTUnwrap(first))
        let second = await store.clip(id: movie, requested: false) { try Self.write("clip", $0, "mov") }
        left.append(try XCTUnwrap(second))
        let found = await store.made(of: [video, movie, missing])
        XCTAssertEqual(found, [video, movie])
        let nothing = await store.made(of: [])
        XCTAssertEqual(nothing, [])
    }

    func testPartIdsStartWithThePinnedPrefix() {
        let line = LyricTimeline(trackID: "1", lines: [.init(start: 1, text: "A")], style: .neon, duration: 40)
        let options = LockScreenArt.standardOptions
        let id = LockScreenArt.chunkID(line, 2, hasLook: true, options: options)
        XCTAssertTrue(id.hasPrefix(LockScreenArt.timelinePrefix(line) + "-2-c-"))
        XCTAssertNotEqual(id, LockScreenArt.chunkID(line, 2, hasLook: false, options: options))
        XCTAssertFalse(id.contains("-to-"), "a part must not count as a joined clip")
        XCTAssertEqual(options.size.width / options.size.height, 0.75, accuracy: 0.0001)
    }

    /// The middle of a square cover fills the frame, neither stretched nor
    /// off to one side. The sides that must go are red and blue.
    func testTheMiddleOfASquareCoverIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bands: [(UIColor, CGFloat, CGFloat)] = [(.red, 0, 80), (.green, 80, 480), (.blue, 560, 80), (.white, 300, 40)]
        let square = try await ClipWriter.write(to: folder.appendingPathComponent("square"), size: CGSize(width: 640, height: 640), fps: 25) { frame, context in
            guard frame < 25 else { return false }
            for (colour, x, width) in bands {
                context.setFillColor(colour.cgColor)
                context.fill(CGRect(x: x, y: 0, width: width, height: 640))
            }
            return true
        }
        let tall = try await VideoClips.cropToTall(square.url, to: folder.appendingPathComponent("tall"))
        let image = try await AVAssetImageGenerator(asset: AVURLAsset(url: tall)).image(at: CMTime(value: 1, timescale: 2)).image
        XCTAssertEqual(image.width, 480)
        XCTAssertEqual(image.height, 640)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        func pixel(_ x: Int) -> (red: Int, green: Int, blue: Int) {
            let at = (320 * image.width + x) * 4
            return (Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
        }
        for x in [12, 200, 280, 467] {
            let colour = pixel(x)
            XCTAssertGreaterThan(colour.green, colour.red + 60, "at \(x)")
            XCTAssertGreaterThan(colour.green, colour.blue + 60, "at \(x)")
        }
        // The white stripe in the middle stays in the middle.
        XCTAssertGreaterThan(pixel(240).red, 180)
        XCTAssertGreaterThan(pixel(240).blue, 180)
    }
}
