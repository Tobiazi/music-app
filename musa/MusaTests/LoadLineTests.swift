import XCTest
@testable import Musa

/// Covers for views wait in line, and nobody waits forever.
@MainActor
final class LoadLineTests: XCTestCase {
    /// Loads that end only when the test opens the gate.
    private actor Gate {
        private(set) var started: [Int] = []
        private(set) var most = 0
        private var running = 0
        private var isOpen = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func load(_ key: Int) async -> String? {
            started.append(key)
            running += 1
            most = max(most, running)
            if !isOpen { await withCheckedContinuation { held.append($0) } }
            running -= 1
            return key < 0 ? nil : "\(key)"
        }

        func open() {
            isOpen = true
            for one in held { one.resume() }
            held = []
        }
    }

    private func makeLine(_ gate: Gate, limit: Int, patience: Duration = .seconds(60), loaded: @escaping @MainActor (Int, String) -> Void = { _, _ in }) -> LoadLine<Int, String> {
        LoadLine(limit: limit, patience: patience, load: { await gate.load($0) }, loaded: loaded)
    }

    private func settle(until condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Nothing happened for 5 seconds")
    }

    func testTheNewestLoadsFirstAndRowsThatLeftDoNotLoad() async throws {
        let gate = Gate()
        let line = makeLine(gate, limit: 1)
        var rows: [Task<String?, Never>] = []
        // One after another, as rows come on the screen.
        for key in 0..<30 {
            rows.append(Task { await line.valueInLine(for: key) })
            await Task.yield()
        }
        try await settle { await gate.started.count == 1 }
        // All but the first and the last three have scrolled away.
        for row in rows[1..<27] { row.cancel() }
        for row in rows[1..<27] {
            let value = await row.value
            XCTAssertNil(value)
        }
        await gate.open()
        for key in 27..<30 {
            let value = await rows[key].value
            XCTAssertEqual(value, "\(key)")
        }
        try await settle { line.isIdle }
        let started = await gate.started, most = await gate.most
        XCTAssertEqual(started, [0, 29, 28, 27])
        XCTAssertEqual(most, 1)
    }

    func testAStartedLoadEndsForTheOthersAndIsKept() async throws {
        let gate = Gate()
        var kept: [Int: String] = [:]
        let line = makeLine(gate, limit: 1) { kept[$0] = $1 }
        let leaves = Task { await line.valueInLine(for: 1) }
        let stays = Task { await line.valueInLine(for: 1) }
        let alone = Task { await line.valueInLine(for: 2) }
        try await settle { await gate.started.count == 1 }
        leaves.cancel()
        let nothing = await leaves.value
        XCTAssertNil(nothing)
        await gate.open()
        let value = await stays.value, other = await alone.value
        XCTAssertEqual(value, "1")
        XCTAssertEqual(other, "2")
        XCTAssertEqual(kept, [1: "1", 2: "2"])
        // Nobody waits for it any more, and it's kept all the same.
        let gone = Task { await line.valueInLine(for: 3) }
        try await settle { await gate.started.contains(3) }
        gone.cancel()
        try await settle { kept[3] != nil }
        XCTAssertTrue(line.isIdle)
    }

    func testThePlayerDoesNotWaitInLine() async throws {
        let gate = Gate()
        let line = makeLine(gate, limit: 1)
        let row = Task { await line.valueInLine(for: 1) }
        try await settle { await gate.started == [1] }
        let waits = Task { await line.valueInLine(for: 2) }
        await Task.yield()
        let player = Task { await line.valueNow(for: 2) }
        try await settle { await gate.started == [1, 2] }
        // As before, a cancelled one gets the cover too.
        player.cancel()
        await gate.open()
        let first = await row.value, second = await waits.value, third = await player.value
        XCTAssertEqual([first, second, third], ["1", "2", "2"])
        XCTAssertTrue(line.isIdle)
    }

    /// As on a network that answers nothing: covers that are on the phone
    /// still load.
    func testLoadsThatHangGiveUpTheirPlace() async throws {
        let gate = Gate()
        let line = makeLine(gate, limit: 2, patience: .milliseconds(50))
        let rows = (0..<3).map { key in Task { await line.valueInLine(for: key) } }
        try await settle { await gate.started.count == 3 }
        await gate.open()
        for (key, row) in rows.enumerated() {
            let value = await row.value
            XCTAssertEqual(value, "\(key)")
        }
        XCTAssertTrue(line.isIdle)
    }

    func testAFailedLoadIsNilAndTriedAgain() async {
        let gate = Gate()
        await gate.open()
        let line = makeLine(gate, limit: 4) { key, _ in XCTFail("\(key) has no value") }
        let first = await line.valueInLine(for: -1), second = await line.valueNow(for: -1)
        XCTAssertNil(first)
        XCTAssertNil(second)
        let started = await gate.started
        XCTAssertEqual(started, [-1, -1])
    }

    func testRandomRowsAllEnd() async throws {
        let line = LoadLine<Int, String>(
            limit: 16,
            load: { key in
                await Task.yield()
                return "\(key)"
            },
            loaded: { _, _ in }
        )
        for round in 0..<100 {
            let rows = (0..<60).map { index in
                (leaves: index % 3 == 0, key: index * 7 % 30, task: Task { await line.valueInLine(for: index * 7 % 30) })
            }
            if round.isMultiple(of: 2) { await Task.yield() }
            for row in rows where row.leaves { row.task.cancel() }
            for row in rows {
                let value = await row.task.value
                if !row.leaves { XCTAssertEqual(value, "\(row.key)") }
            }
        }
        try await settle { line.isIdle }
    }
}
