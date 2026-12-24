import Observation
import XCTest
@testable import Musa

/// The queue as the player holds it: what views are told about, the saved
/// file in its old and new form, and lists whose rest loads later.
@MainActor
final class PlayerQueueTests: XCTestCase {
    private let context = PlayContext(kind: .playlist, id: "p", name: "Playlist")

    private func track(_ id: String, album: AlbumRef? = nil, isStreamable: Bool = true) -> Track {
        Track(
            id: id, title: "Title \(id)", version: nil, artists: [ArtistRef(id: "1", name: "Artist")], album: album,
            duration: 180, isrc: nil, explicit: false, mediaTags: ["LOSSLESS"], isStreamable: isStreamable,
            trackNumber: nil, volumeNumber: 1
        )
    }

    private func tracks(_ ids: [String]) -> [Track] { ids.map { track($0) } }

    private func ids(_ queue: PlayQueue) -> [String] { queue.entries.map(\.track.id) }

    /// Edits a queue at random, with shuffle, repeats and queued tracks.
    private func randomQueue(_ check: (PlayQueue) -> Void = { _ in }) -> PlayQueue {
        var queue = PlayQueue()
        queue.replace(
            with: (0..<Int.random(in: 1...20)).map { _ in track("\(Int.random(in: 0..<15))") }, context: context,
            startAt: Int.random(in: 0..<5), shuffle: Bool.random()
        )
        check(queue)
        for _ in 0..<8 {
            let more = (0..<Int.random(in: 0...3)).map { _ in track("\(Int.random(in: 0..<15))") }
            switch Int.random(in: 0..<9) {
            case 0: queue.playNext(more, context: .queue)
            case 1: queue.addToQueue(more, context: .favorites)
            case 2: queue.append(more, context: context)
            case 3: queue.appendRest(more, context: context)
            case 4: queue.moveUpNext(fromOffsets: IndexSet([0, 2]), toOffset: 3)
            case 5: queue.removeUpNext(atOffsets: IndexSet(integer: 1))
            case 6: queue.setShuffle(!queue.shuffle)
            case 7: queue.repeatMode = queue.repeatMode.next
            default: queue.setCurrent(Int.random(in: 0..<queue.entries.count))
            }
            check(queue)
        }
        return queue
    }

    // MARK: - Reading the queue

    func testTheNextEntryIsTheFirstOfUpNext() {
        XCTAssertNil(PlayQueue().nextEntry)
        for _ in 0..<200 {
            _ = randomQueue { queue in XCTAssertEqual(queue.nextEntry, queue.upNext.first) }
        }
    }

    func testAPlayedQueuedTrackCountsAsHistoryWithShuffleTurnedOff() {
        var queue = PlayQueue()
        queue.replace(with: tracks(["a", "b"]), context: context, startAt: 0, shuffle: true)
        queue.addToQueue(tracks(["x"]), context: context)
        XCTAssertEqual(queue.nextEntry?.isUserQueued, true)
        queue.setCurrent(1)
        XCTAssertEqual(queue.current?.isUserQueued, false)
        queue.setCurrent(2)
        queue.setCurrent(1)
        queue.setShuffle(false)
        XCTAssertFalse(queue.entries.contains(where: \.isUserQueued))
        XCTAssertEqual(ids(queue), ["a", "x", "b"])
    }

    // MARK: - What views are told

    /// The same copies as MusaPlayer keeps.
    @MainActor
    @Observable
    final class Holder {
        var queue = PlayQueue() {
            didSet {
                if current != queue.current { current = queue.current }
                if shuffle != queue.shuffle { shuffle = queue.shuffle }
                if repeatMode != queue.repeatMode { repeatMode = queue.repeatMode }
            }
        }
        private(set) var current: QueueEntry?
        private(set) var shuffle = false
        private(set) var repeatMode: RepeatMode = .off
    }

    private final class Counter: @unchecked Sendable { var calls = 0 }

    /// Counts the times that a view reading `read` would be drawn again.
    private func redraws(of read: @escaping () -> Void, during change: () -> Void) -> Int {
        let counter = Counter()
        withObservationTracking(read) { counter.calls += 1 }
        change()
        return counter.calls
    }

    func testAChangeBehindTheCurrentTrackDoesNotRedrawIt() {
        let holder = Holder()
        holder.queue.replace(with: tracks(["a", "b", "c"]), context: context, startAt: 0, shuffle: false)
        XCTAssertEqual(holder.current?.track.id, "a")
        XCTAssertEqual(redraws(of: { _ = holder.current }) { holder.queue.addToQueue(self.tracks(["x"]), context: self.context) }, 0)
        XCTAssertEqual(redraws(of: { _ = (holder.shuffle, holder.repeatMode) }) { holder.queue.setCurrent(1) }, 0)
        XCTAssertEqual(redraws(of: { _ = holder.current }) { holder.queue.setCurrent(2) }, 1)
        XCTAssertEqual(redraws(of: { _ = holder.repeatMode }) { holder.queue.repeatMode = .all }, 1)
        XCTAssertEqual(redraws(of: { _ = holder.shuffle }) { holder.queue.setShuffle(true) }, 1)
        XCTAssertEqual(holder.current, holder.queue.current)
        XCTAssertTrue(holder.shuffle)
        XCTAssertEqual(holder.repeatMode, .all)
        holder.queue.clear()
        XCTAssertNil(holder.current)
    }
}
