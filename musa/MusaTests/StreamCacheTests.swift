import XCTest
@testable import Musa

/// Streams that the player fetched lately and uses again.
@MainActor
final class StreamCacheTests: XCTestCase {
    private struct Failed: Error {}

    private struct Stream: Equatable {
        let name: String
        let madeAt: Date
    }

    /// Goes up with every fetch, so a test sees which answer it got.
    private var fetches = 0
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private lazy var cache = StreamCache<String, Stream>(limit: 3) { [unowned self] in now.timeIntervalSince($0.madeAt) < 60 }

    private func stream(_ key: String, fails: Bool = false) async throws -> String {
        try await cache.stream(for: key) { [self] in
            fetches += 1
            let name = "\(key)\(fetches)"
            try await Task.sleep(for: .milliseconds(50))
            if fails { throw Failed() }
            return Stream(name: name, madeAt: now)
        }.name
    }

    private func waitForFetch(_ count: Int) async throws {
        for _ in 0..<200 where fetches < count { try await Task.sleep(for: .milliseconds(5)) }
    }

    func testAStreamIsUsedAgainUntilItIsOld() async throws {
        let first = try await stream("a")
        let second = try await stream("a")
        XCTAssertEqual([first, second], ["a1", "a1"])
        now += 61
        let third = try await stream("a")
        XCTAssertEqual(third, "a2")
    }

    func testTwoCallersShareAFetchAndOneCanGiveUp() async throws {
        let first = Task { try await stream("a") }
        try await waitForFetch(1)
        let second = Task { try await stream("a") }
        await Task.yield()
        first.cancel()
        let name = try await second.value
        XCTAssertEqual(name, "a1")
        XCTAssertEqual(fetches, 1)
    }

    func testAFailedFetchIsNotKept() async throws {
        do {
            _ = try await stream("a", fails: true)
            XCTFail("the error got lost")
        } catch {
            XCTAssertTrue(error is Failed)
        }
        let name = try await stream("a")
        XCTAssertEqual(name, "a2")
    }

    /// As when the player reports that a track's address stopped working.
    func testARemovedStreamIsFetchedAgainAndOthersStay() async throws {
        _ = try await stream("a")
        _ = try await stream("b")
        cache.removeAll { $0 == "a" }
        let a = try await stream("a")
        let b = try await stream("b")
        XCTAssertEqual([a, b], ["a3", "b2"])
    }

    func testAnAnswerFromBeforeARemovalIsNotKept() async throws {
        let late = Task { try await stream("a") }
        try await waitForFetch(1)
        cache.removeAll()
        let old = try await late.value
        XCTAssertEqual(old, "a1")
        let new = try await stream("a")
        XCTAssertEqual(new, "a2")
    }

    func testTheOldestLeavesFirst() async throws {
        for key in ["a", "b", "c", "d"] { _ = try await stream(key) }
        _ = try await stream("d")
        XCTAssertEqual(fetches, 4)
        let a = try await stream("a")
        XCTAssertEqual(a, "a5")
    }
}
