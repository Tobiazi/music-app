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

    /// The first request hangs, as on a connection that is gone. A new tap
    /// doesn't wait for it, and its late answer doesn't replace the new one.
    func testAFetchThatHangsIsNotJoined() async throws {
        let cache = StreamCache<String, String>(limit: 3, sharing: 0) { _ in true }
        var release: CheckedContinuation<Void, Never>?
        let hanging = Task {
            try await cache.stream(for: "a") {
                await withCheckedContinuation { release = $0 }
                return "old"
            }
        }
        for _ in 0..<200 where release == nil { try await Task.sleep(for: .milliseconds(5)) }
        let new = try await cache.stream(for: "a") { "new" }
        XCTAssertEqual(new, "new")
        try XCTUnwrap(release).resume()
        let old = try await hanging.value
        XCTAssertEqual(old, "old")
        let kept = try await cache.stream(for: "a") { "third" }
        XCTAssertEqual(kept, "new")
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

    func testAStreamTooOldForThisPlayIsFetchedAgain() async throws {
        _ = try await stream("a")
        now += 30
        let old = now
        let fetch: @MainActor () async throws -> Stream = { [self] in
            fetches += 1
            return Stream(name: "new", madeAt: now)
        }
        let kept = try await cache.stream(for: "a", fits: { $0.madeAt < old }, fetch: fetch)
        XCTAssertEqual(kept.name, "a1")
        let new = try await cache.stream(for: "a", fits: { $0.madeAt >= old }, fetch: fetch)
        XCTAssertEqual(new.name, "new")
        // The new one took its place.
        let next = try await stream("a")
        XCTAssertEqual(next, "new")
    }

    /// As with a preview, which is never kept.
    func testAnAnswerThatIsNotFreshIsNotKept() async throws {
        let cache = StreamCache<String, Stream>(limit: 3) { $0.name != "preview" }
        for _ in 0..<2 {
            let got = try await cache.stream(for: "a") { [self] in
                fetches += 1
                return Stream(name: "preview", madeAt: now)
            }
            XCTAssertEqual(got.name, "preview")
        }
        XCTAssertEqual(fetches, 2)
    }

    // MARK: - Which streams the player uses again

    private func info(age: Double = 0, presentation: String = "FULL", url: String = "https://x.invalid/a.m3u8") throws -> StreamInfo {
        StreamInfo(
            trackID: "1", url: try XCTUnwrap(URL(string: url)), requestedQuality: .lossless, formats: ["FLAC"],
            presentation: presentation, previewReason: nil, hasDRM: false, fetchedAt: Date(timeIntervalSinceNow: -age)
        )
    }

    func testPreviewsAndFilesAreNotUsedAgain() throws {
        XCTAssertTrue(try info().canPlayAgain)
        XCTAssertFalse(try info(presentation: "PREVIEW").canPlayAgain)
        XCTAssertFalse(try info(presentation: "unknown").canPlayAgain)
        XCTAssertFalse(try info(url: "file:///1.mp4").canPlayAgain)
    }

    func testALongTrackNeedsAYoungStream() throws {
        XCTAssertTrue(try info(age: 39 * 60).lasts(4 * 60))
        XCTAssertFalse(try info(age: 39 * 60).lasts(25 * 60))
        XCTAssertTrue(try info(age: 60).lasts(25 * 60))
        XCTAssertFalse(try info().lasts(80 * 60))
    }

    func testAnotherLoginHasStreamsOfItsOwn() {
        let one = StreamKey(userID: 1, trackID: "5", quality: .lossless, network: .wifi)
        let two = StreamKey(userID: 2, trackID: "5", quality: .lossless, network: .wifi)
        XCTAssertNotEqual(one, two)
        XCTAssertNotEqual(one, StreamKey(userID: nil, trackID: "5", quality: .lossless, network: .wifi))
    }
}
