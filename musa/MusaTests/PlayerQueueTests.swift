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

    // MARK: - The saved file

    /// Compares two queues, then once more with shuffle turned off, since
    /// the order without shuffle shows only then.
    private func assertSame(_ read: PlayQueue, _ queue: PlayQueue, line: UInt = #line) {
        XCTAssertEqual(read.entries, queue.entries, line: line)
        XCTAssertEqual(read.currentIndex, queue.currentIndex, line: line)
        XCTAssertEqual(read.shuffle, queue.shuffle, line: line)
        XCTAssertEqual(read.repeatMode, queue.repeatMode, line: line)
        var read = read, queue = queue
        read.setShuffle(false)
        queue.setShuffle(false)
        XCTAssertEqual(read.entries, queue.entries, line: line)
        XCTAssertEqual(read.currentIndex, queue.currentIndex, line: line)
    }

    private func readBack(_ queue: some Encodable) throws -> PlayQueue {
        try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
    }

    func testSavedQueuesComeBackTheSame() throws {
        assertSame(try readBack(PlayQueue()), PlayQueue())
        for _ in 0..<200 {
            let queue = randomQueue()
            assertSame(try readBack(queue), queue)
        }
    }

    func testEveryPartOfATrackIsSaved() throws {
        let cover = Artwork(files: [160, 640].map { ImageFile(width: $0, url: URL(string: "https://covers.invalid/a/\($0).jpg?x=1&y=2")!) })
        let full = Track(
            id: "1", title: "Näin \"se\" käy 🎵", version: "Live", artists: [ArtistRef(id: "1", name: "A"), ArtistRef(id: "2", name: "B")],
            album: AlbumRef(id: "9", title: "Album", cover: cover), duration: 201.25, isrc: "FIXXX0000001", explicit: true,
            mediaTags: ["LOSSLESS", "HIRES_LOSSLESS"], isStreamable: false, trackNumber: 3, volumeNumber: 2
        )
        let bare = Track(
            id: "2", title: "", version: nil, artists: [], album: AlbumRef(id: "9", title: "Album", cover: nil), duration: 0, isrc: nil,
            explicit: false, mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
        )
        var queue = PlayQueue()
        queue.replace(with: [full, bare, full], context: PlayContext(kind: .album, id: "9", name: nil, cover: cover), startAt: 1, shuffle: false)
        queue.playNext([bare], context: .search)
        assertSame(try readBack(queue), queue)
        // Each cover is in the file once.
        let text = String(decoding: try JSONEncoder().encode(queue), as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "640.jpg").count, 2)
    }

    /// The form that 0.14.3 and earlier wrote.
    private struct OldQueue: Codable {
        var entries: [QueueEntry]
        var unshuffled: [QueueEntry]
        var currentIndex: Int?
        var shuffle: Bool
        var repeatMode: RepeatMode
    }

    private func oldEntry(_ id: String, _ track: String, queued: Bool) -> String {
        """
        {"id":"\(id)","isUserQueued":\(queued),"context":{"kind":"album","id":"9","name":"Album"},
         "track":{"id":"\(track)","title":"T","artists":[{"id":"1","name":"A"}],"duration":180,"explicit":false,"mediaTags":["LOSSLESS"],
                  "isStreamable":true,"album":{"id":"9","title":"Album","cover":{"files":[{"width":160,"url":"https://covers.invalid/160.jpg"}]}}}}
        """
    }

    func testAQueueSavedByAnOlderVersionLoads() throws {
        let a = oldEntry("11111111-1111-1111-1111-111111111111", "a", queued: false)
        let b = oldEntry("22222222-2222-2222-2222-222222222222", "b", queued: false)
        let x = oldEntry("33333333-3333-3333-3333-333333333333", "x", queued: true)
        let old = """
        {"entries":[\(b),\(x),\(a)],"unshuffled":[\(a),\(b),\(x)],"currentIndex":0,"shuffle":true,"repeatMode":"all"}
        """
        var queue = try JSONDecoder().decode(PlayQueue.self, from: Data(old.utf8))
        XCTAssertEqual(ids(queue), ["b", "x", "a"])
        XCTAssertEqual(queue.current?.id.uuidString, "22222222-2222-2222-2222-222222222222")
        XCTAssertEqual(queue.entries.map(\.isUserQueued), [false, true, false])
        XCTAssertEqual(queue.current?.track.coverURL(width: 160)?.absoluteString, "https://covers.invalid/160.jpg")
        XCTAssertTrue(queue.shuffle)
        XCTAssertEqual(queue.repeatMode, .all)
        // Saved again in the new form, it's still the same queue.
        assertSame(try readBack(queue), queue)
        queue.setShuffle(false)
        XCTAssertEqual(ids(queue), ["a", "b", "x"])
    }

    func testRandomQueuesInTheOldFormLoad() throws {
        for _ in 0..<50 {
            var queue = randomQueue()
            queue.setShuffle(false)
            let old = OldQueue(
                entries: queue.entries, unshuffled: queue.entries, currentIndex: queue.currentIndex, shuffle: false, repeatMode: queue.repeatMode
            )
            assertSame(try readBack(old), queue)
        }
    }

    func testADamagedFileGivesAnErrorAndNotACrash() throws {
        let data = try JSONEncoder().encode(randomQueue())
        for cut in stride(from: 0, to: data.count, by: 29) {
            XCTAssertNil(try? JSONDecoder().decode(PlayQueue.self, from: data.prefix(cut)))
        }
        // A place outside the queue, in both forms.
        let old = #"{"entries":[],"unshuffled":[],"currentIndex":4,"shuffle":false,"repeatMode":"off"}"#
        let new = #"{"version":2,"covers":[],"albums":[],"artists":[],"tags":[],"contexts":[],"tracks":[],"ids":[],"track":[],"context":[],"queued":[],"current":0,"shuffle":false,"repeatMode":"off"}"#
        XCTAssertNil(try? JSONDecoder().decode(PlayQueue.self, from: Data(old.utf8)))
        XCTAssertNil(try? JSONDecoder().decode(PlayQueue.self, from: Data(new.utf8)))
        XCTAssertNotNil(try? JSONDecoder().decode(PlayQueue.self, from: Data(new.replacingOccurrences(of: #""current":0,"#, with: "").utf8)))
    }

    // MARK: - Lists whose rest loads later

    func testTheRestOfAListComesAfterWhatPlayed() {
        func left(_ items: String, after played: String) -> String {
            String(rest(of: Array(items), after: played.map { String($0) }) { String($0) })
        }
        XCTAssertEqual(left("abcd", after: "ab"), "cd")
        XCTAssertEqual(left("ab", after: "ab"), "")
        XCTAssertEqual(left("", after: "ab"), "")
        XCTAssertEqual(left("abc", after: ""), "abc")
        // Liked meanwhile, so a new row is on top.
        XCTAssertEqual(left("nabcd", after: "ab"), "cd")
        // A track that is in the list twice.
        XCTAssertEqual(left("abac", after: "ab"), "ac")
        XCTAssertEqual(left("nabcbd", after: "ab"), "cbd")
        // A played one was removed meanwhile, so every other one follows.
        XCTAssertEqual(left("bc", after: "ab"), "c")
        XCTAssertEqual(left("acd", after: "ab"), "cd")
        XCTAssertEqual(left("cab", after: "ba"), "")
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
