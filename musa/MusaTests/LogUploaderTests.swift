import XCTest
@testable import Musa

/// Which log lines go to musa-stats, and in which file.
@MainActor
final class LogUploaderTests: XCTestCase {
    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000))!

    private func entries(_ ids: ClosedRange<Int>, at date: Date? = nil) -> [AppLog.Entry] {
        ids.map { AppLog.Entry(id: $0, date: (date ?? noon).addingTimeInterval(Double($0)), category: .app, text: "line \($0)", isError: false) }
    }

    func testFirstSendStartsABatch() throws {
        let batch = try XCTUnwrap(LogUploader.nextBatch(entries(1...10), batchStart: 0, batchName: "", sentThrough: 0))
        XCTAssertEqual(batch.start, 1)
        XCTAssertEqual(batch.entries.map(\.id), Array(1...10))
        XCTAssertTrue(batch.name.hasPrefix("applog-"))
    }

    func testNothingNew() {
        XCTAssertNil(LogUploader.nextBatch(entries(1...10), batchStart: 1, batchName: "applog-x", sentThrough: 10))
        XCTAssertNil(LogUploader.nextBatch([], batchStart: 0, batchName: "", sentThrough: 0))
    }

    func testNewLinesGrowTheSameBatch() throws {
        let batch = try XCTUnwrap(LogUploader.nextBatch(entries(1...15), batchStart: 1, batchName: "applog-x", sentThrough: 10))
        XCTAssertEqual(batch.name, "applog-x")
        XCTAssertEqual(batch.entries.map(\.id), Array(1...15))
    }

    func testAFullBatchMakesANewOne() throws {
        let batch = try XCTUnwrap(LogUploader.nextBatch(entries(1...12), batchStart: 1, batchName: "applog-x", sentThrough: 8, size: 10))
        XCTAssertNotEqual(batch.name, "applog-x")
        XCTAssertEqual(batch.entries.map(\.id), Array(9...12))
    }

    func testManyUnsentGoInFullBatches() throws {
        let first = try XCTUnwrap(LogUploader.nextBatch(entries(1...25), batchStart: 0, batchName: "", sentThrough: 0, size: 10))
        XCTAssertEqual(first.entries.map(\.id), Array(1...10))
        let second = try XCTUnwrap(LogUploader.nextBatch(entries(1...25), batchStart: first.start, batchName: first.name, sentThrough: 10, size: 10))
        XCTAssertEqual(second.entries.map(\.id), Array(11...20))
        XCTAssertNotEqual(second.name, first.name)
    }

    func testANewDayMakesANewBatch() throws {
        let today = entries(1...5)
        let tomorrow = entries(6...8, at: noon.addingTimeInterval(86_400))
        let batch = try XCTUnwrap(LogUploader.nextBatch(today + tomorrow, batchStart: 1, batchName: "applog-x", sentThrough: 5))
        XCTAssertEqual(batch.entries.map(\.id), [6, 7, 8])
    }

    func testABatchPartlyGoneFromTheLogIsNotSentAgain() throws {
        let batch = try XCTUnwrap(LogUploader.nextBatch(entries(50...60), batchStart: 40, batchName: "applog-x", sentThrough: 55))
        XCTAssertNotEqual(batch.name, "applog-x")
        XCTAssertEqual(batch.entries.map(\.id), Array(56...60))
    }

    func testAfterTheLogWasCleared() throws {
        let batch = try XCTUnwrap(LogUploader.nextBatch(entries(1...3), batchStart: 1, batchName: "applog-x", sentThrough: 900))
        XCTAssertNotEqual(batch.name, "applog-x")
        XCTAssertEqual(batch.entries.map(\.id), [1, 2, 3])
    }

    /// The server unpacks it, and gets the text that Copy gives on the Logs page.
    func testAPackedBatchHoldsTheTextOfItsEntries() async throws {
        let all = entries(1...40)
        let packed = try await Task.detached {
            try LogUploader.pack(all, phone: "Musa 1.0 (1), iPhone, iOS 26.0", batchStart: 1, batchName: "applog-x", sentThrough: 10)
        }.value
        let batch = try XCTUnwrap(packed)
        XCTAssertEqual(batch.name, "applog-x")
        XCTAssertEqual(batch.start, 1)
        XCTAssertEqual(batch.lastID, 40)
        XCTAssertEqual(batch.count, 40)
        let text = String(decoding: try (batch.body as NSData).decompressed(using: .zlib) as Data, as: UTF8.self)
        XCTAssertEqual(text, "Musa 1.0 (1), iPhone, iOS 26.0, 40 entries\n" + all.map(\.line).joined(separator: "\n"))
        XCTAssertNil(try LogUploader.pack(all, phone: "", batchStart: 1, batchName: "applog-x", sentThrough: 40))
    }
}
