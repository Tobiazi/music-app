import SwiftUI
import XCTest
@testable import Musa

/// Play queue edge cases around the current track, with shuffle, repeat and
/// tracks that are in the queue twice, and the hub that hands out play events.
@MainActor
final class QueueEdgeTests: XCTestCase {
    private let context = PlayContext(kind: .playlist, id: "p", name: "Playlist")

    private func track(_ id: String) -> Track {
        Track(
            id: id, title: id, version: nil, artists: [], album: nil, duration: 180,
            isrc: nil, explicit: false, mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
        )
    }

    private func tracks(_ ids: [String]) -> [Track] { ids.map { track($0) } }

    private func makeQueue(_ ids: [String], startAt: Int = 0, shuffle: Bool = false) -> PlayQueue {
        var queue = PlayQueue()
        queue.replace(with: tracks(ids), context: context, startAt: startAt, shuffle: shuffle)
        return queue
    }

    private func ids(_ entries: [QueueEntry]) -> [String] { entries.map(\.track.id) }

    // MARK: - Findings

    /// Z goes in front of x and y.
    func testAddToQueueGoesAfterQueuedTracksBehindAMovedRow() {
        var queue = makeQueue(["a", "b", "c", "d"])
        queue.addToQueue(tracks(["x"]), context: context)
        queue.addToQueue(tracks(["y"]), context: context)
        queue.moveUpNext(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(ids(queue.upNext), ["b", "x", "y", "c", "d"])
        queue.addToQueue(tracks(["z"]), context: context)
        XCTAssertEqual(ids(queue.upNext), ["b", "x", "y", "z", "c", "d"])
    }

    /// X, which has played, comes again.
    func testShuffleOffDoesNotReplayAQueuedTrackThatPlayed() {
        var queue = makeQueue(["a", "b", "c", "d"], shuffle: true)
        queue.addToQueue(tracks(["x"]), context: context)
        queue.addToQueue(tracks(["y"]), context: context)
        queue.setCurrent(1)
        queue.setCurrent(2)
        XCTAssertEqual(queue.current?.track.id, "y")
        queue.setShuffle(false)
        XCTAssertEqual(ids(queue.entries), ["a", "x", "y", "b", "c", "d"])
        XCTAssertEqual(ids(queue.upNext), ["b", "c", "d"])
    }

    // MARK: - Moving and removing

    func testMovesMatchSwiftUIForEveryPickAndPlace() {
        let next = ["b", "c", "b", "d"]
        for mask in 0..<16 {
            for destination in 0...4 {
                for shuffle in [false, true] {
                    let source = IndexSet((0..<4).filter { mask & (1 << $0) != 0 })
                    var queue = makeQueue(["a"], shuffle: shuffle)
                    queue.append(tracks(next), context: context)
                    var expected = queue.upNext.map(\.id)
                    expected.move(fromOffsets: source, toOffset: destination)
                    let current = queue.current?.id
                    queue.moveUpNext(fromOffsets: source, toOffset: destination)
                    XCTAssertEqual(queue.upNext.map(\.id), expected)
                    XCTAssertEqual(queue.current?.id, current)
                }
            }
        }
    }

    func testRemovingOneCopyOfATrackKeepsTheOther() {
        for shuffle in [false, true] {
            var queue = makeQueue(["a"], shuffle: shuffle)
            queue.append(tracks(["b", "b", "a"]), context: context)
            let kept = queue.upNext[1].id
            queue.removeUpNext(atOffsets: IndexSet(integer: 0))
            XCTAssertEqual(ids(queue.entries), ["a", "b", "a"])
            XCTAssertEqual(queue.upNext.first?.id, kept)
            XCTAssertEqual(queue.currentIndex, 0)
            queue.setShuffle(!shuffle)
            XCTAssertEqual(queue.entries.count, 3)
        }
    }

    func testEditsKeepHistoryAndTheCurrentTrack() {
        var queue = makeQueue(["a", "b", "c", "d"], startAt: 2)
        let current = queue.current?.id
        queue.playNext(tracks(["x", "y"]), context: context)
        queue.playNext(tracks(["z"]), context: context)
        XCTAssertEqual(ids(queue.entries), ["a", "b", "c", "z", "x", "y", "d"])
        XCTAssertEqual(queue.current?.id, current)
        queue.clearUpNext()
        XCTAssertEqual(ids(queue.entries), ["a", "b", "c"])
        XCTAssertEqual(queue.current?.id, current)
        XCTAssertTrue(queue.upNext.isEmpty)
        queue.removeUpNext(atOffsets: IndexSet())
        XCTAssertEqual(queue.entries.count, 3)
    }

    func testClearedTracksStayAwayWhenShuffleTurnsOff() {
        var queue = makeQueue(["a", "b", "c", "d"], startAt: 1, shuffle: true)
        queue.clearUpNext()
        queue.setShuffle(false)
        XCTAssertEqual(ids(queue.entries), ["b"])
        XCTAssertEqual(queue.currentIndex, 0)
    }

    // MARK: - Shuffle

    func testShuffleOnAndOffKeepsQueuedTracksNext() {
        var queue = makeQueue(["a", "b", "c", "d", "e"], startAt: 2)
        queue.addToQueue(tracks(["x", "y"]), context: context)
        let current = queue.current?.id
        queue.setShuffle(true)
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(queue.current?.id, current)
        XCTAssertEqual(Array(ids(queue.upNext).prefix(2)), ["x", "y"])
        XCTAssertEqual(queue.entries.count, 7)
        queue.setShuffle(false)
        XCTAssertEqual(ids(queue.entries), ["a", "b", "c", "x", "y", "d", "e"])
        XCTAssertEqual(queue.current?.id, current)
        XCTAssertEqual(queue.currentIndex, 2)
    }

    // MARK: - Repeat and the ends

    func testNextAndPreviousAtTheEnds() {
        var queue = makeQueue(["a", "b"], startAt: 1)
        XCTAssertNil(queue.nextIndex(automatic: true))
        XCTAssertNil(queue.nextIndex(automatic: false))
        queue.repeatMode = .all
        XCTAssertEqual(queue.nextIndex(automatic: true), 0)
        queue.setCurrent(0)
        XCTAssertEqual(queue.previousIndex(), 1)
        queue.repeatMode = .one
        XCTAssertEqual(queue.nextIndex(automatic: true), 0)
        XCTAssertEqual(queue.nextIndex(automatic: false), 1)
        XCTAssertNil(queue.previousIndex())
        queue.setCurrent(1)
        XCTAssertNil(queue.nextIndex(automatic: false))
        queue.setCurrent(-1)
        queue.setCurrent(2)
        XCTAssertEqual(queue.currentIndex, 1)
    }

    func testEmptyQueueHasNoWhereToGo() {
        var queue = PlayQueue()
        for mode in RepeatMode.allCases {
            queue.repeatMode = mode
            XCTAssertNil(queue.nextIndex(automatic: true))
            XCTAssertNil(queue.previousIndex())
        }
        queue.setCurrent(0)
        queue.setShuffle(true)
        queue.clearUpNext()
        XCTAssertNil(queue.current)
        queue.append(tracks(["a", "b"]), context: context)
        XCTAssertEqual(queue.current?.track.id, "a")
        XCTAssertEqual(ids(queue.upNext), ["b"])
    }

    // MARK: - Saving

    func testSavedQueueComesBackTheSame() throws {
        var queue = makeQueue(["a", "b", "c", "b"], startAt: 1, shuffle: true)
        queue.repeatMode = .all
        queue.addToQueue(tracks(["x"]), context: context)
        var restored = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
        XCTAssertEqual(restored.entries, queue.entries)
        XCTAssertEqual(restored.current?.id, queue.current?.id)
        XCTAssertEqual(restored.repeatMode, .all)
        XCTAssertTrue(restored.shuffle)
        restored.setShuffle(false)
        XCTAssertEqual(ids(restored.entries), ["a", "b", "x", "c", "b"])
    }

    func testContextSavedBeforeCoversStillReads() throws {
        let old = Data(#"{"kind":"album","id":"a","name":"Album"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(PlayContext.self, from: old), PlayContext(kind: .album, id: "a", name: "Album"))
    }

    // MARK: - Events

    func testEverySubscriberGetsEveryEventInOrder() async {
        let hub = PlaybackEventHub()
        let first = hub.stream()
        let second = hub.stream()
        let sent = (0..<50).map { _ in UUID() }
        for id in sent { hub.send(.paused(playID: id, position: 1, at: Date())) }
        for stream in [first, second] {
            var got: [UUID] = []
            for await event in stream {
                got.append(event.playID)
                if got.count == sent.count { break }
            }
            XCTAssertEqual(got, sent)
        }
    }
}
