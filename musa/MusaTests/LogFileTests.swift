import XCTest
@testable import Musa

/// The app log's file over several launches. Each `LogFile` here stands for
/// one launch and has a file of its own.
final class LogFileTests: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Writes a file with the entries 1 to `count`, like the launches before.
    private func fill(_ count: Int, cutOff: Bool = false) throws {
        var data = Data()
        for id in 1...count {
            let entry = AppLog.Entry(id: id, date: Date(), category: .lockScreen, text: "A line about a clip, number \(id)", isError: false)
            data.append(try JSONEncoder().encode(entry))
            data.append(0x0A)
        }
        if cutOff { data.append(Data(#"{"id":99999,"da"#.utf8)) }
        try data.write(to: url)
    }

    private func idsInFile() throws -> [Int] {
        try Data(contentsOf: url).split(separator: 0x0A).compactMap { try? JSONDecoder().decode(AppLog.Entry.self, from: Data($0)).id }
    }

    /// Waits until the entry is in the file, as its last line.
    private func waitForWrite(of id: Int) async throws {
        func isThere() throws -> Bool {
            let data = try Data(contentsOf: url)
            guard data.last == 0x0A, let line = data.split(separator: 0x0A).last else { return false }
            return try JSONDecoder().decode(AppLog.Entry.self, from: Data(line)).id == id
        }
        for _ in 0..<500 {
            if (try? isThere()) == true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func note(_ log: LogFile, _ text: String) { log.add(.app, text, isError: false) }

    func testTheIDsGoOnFromTheLastLaunch() throws {
        try fill(300)
        let log = LogFile(url: url)
        XCTAssertEqual(log.lastID, 300)
        note(log, "started")
        XCTAssertEqual(log.lastID, 301)
        XCTAssertEqual(log.entries.map(\.id), Array(1...301))
        XCTAssertEqual(log.entries.last?.text, "started")
    }

    func testWithoutAFileTheIDsStartAtOne() async throws {
        let log = LogFile(url: url)
        XCTAssertEqual(log.lastID, 0)
        XCTAssertTrue(log.entries.isEmpty)
        note(log, "a")
        XCTAssertEqual(log.entries.map(\.id), [1])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try idsInFile(), [1])
    }

    func testALongFileIsCutBackAndNothingNewIsLost() async throws {
        try fill(2600, cutOff: true)
        let log = LogFile(url: url)
        DispatchQueue.concurrentPerform(iterations: 200) { note(log, "\($0)") }
        let ids = log.entries.map(\.id)
        XCTAssertEqual(ids, ids.sorted())
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(ids.last, 2800)
        XCTAssertTrue(ids.contains(2600) && ids.contains(2601))
        try await waitForWrite(of: 2800)
        XCTAssertEqual(try idsInFile(), ids)
    }

    /// Musa was stopped while it wrote a line. The next one mustn't join it.
    func testAnEntryAfterACutOffLineIsWhole() async throws {
        try fill(10, cutOff: true)
        let log = LogFile(url: url)
        note(log, "after")
        XCTAssertEqual(log.entries.map(\.id), Array(1...11))
        try await waitForWrite(of: 11)
        XCTAssertEqual(try idsInFile(), Array(1...11))
        XCTAssertEqual(LogFile(url: url).entries.map(\.id), Array(1...11))
    }

    /// A line longer than the part of the file that is read first.
    func testAFileWithoutAWholeLineAtItsEnd() throws {
        try fill(5)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":6,"text":""#.utf8) + Data(repeating: 0x61, count: 200_000))
        try handle.close()
        XCTAssertEqual(LogFile(url: url).lastID, 5)
    }

    func testClearingWhileTheOldEntriesLoad() async throws {
        try fill(2000)
        let log = LogFile(url: url)
        note(log, "a")
        log.clear()
        note(log, "b")
        XCTAssertEqual(log.entries.map(\.id), [2002])
        try await waitForWrite(of: 2002)
        XCTAssertEqual(try idsInFile(), [2002])
        let next = LogFile(url: url)
        note(next, "c")
        XCTAssertEqual(next.entries.map(\.id), [2002, 2003])
    }

    func testManyEntriesAtOnceStartTheFileOver() async throws {
        try fill(1500)
        let log = LogFile(url: url)
        for index in 0..<5000 { note(log, "\(index)") }
        let entries = log.entries
        XCTAssertEqual(entries.last?.id, 6500)
        XCTAssertLessThanOrEqual(entries.count, 2500)
        try await waitForWrite(of: 6500)
        let ids = try idsInFile()
        XCTAssertEqual(ids, ids.sorted())
        XCTAssertGreaterThanOrEqual(ids.count, 2000)
        // The next launch has no gap in what it keeps.
        let next = LogFile(url: url).entries.map(\.id)
        XCTAssertEqual(next, Array(ids.suffix(next.count)))
        XCTAssertEqual(next.last, 6500)
    }
}
