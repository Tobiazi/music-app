import XCTest
@testable import Musa

/// The play queue's edge cases: starts out of range, shuffle, and lyrics
/// that come out of order.
final class QueueTests: XCTestCase {
    private func tracks(_ count: Int) -> [Track] {
        (0..<count).map { index in
            Track(
                id: "t\(index)", title: "Track \(index)", version: nil, artists: [], album: nil, duration: 180,
                isrc: nil, explicit: false, mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
            )
        }
    }

    private let context = PlayContext(kind: .album, id: "a", name: "Album")

    func testShuffleWithAStartOutOfRangeStartsFromAnEnd() {
        for start in [-3, 5, 50] {
            var queue = PlayQueue()
            queue.replace(with: tracks(5), context: context, startAt: start, shuffle: true)
            XCTAssertEqual(queue.entries.count, 5)
            XCTAssertEqual(queue.currentIndex, 0)
            XCTAssertEqual(queue.current?.track.id, start < 0 ? "t0" : "t4")
            XCTAssertEqual(Set(queue.entries.map(\.track.id)).count, 5)
        }
    }

    func testShuffleStartsFromTheChosenTrack() {
        var queue = PlayQueue()
        queue.replace(with: tracks(8), context: context, startAt: 3, shuffle: true)
        XCTAssertEqual(queue.current?.track.id, "t3")
        XCTAssertEqual(Set(queue.entries.map(\.track.id)), Set(tracks(8).map(\.id)))
    }

    func testStartOutOfRangeWithoutShuffle() {
        var queue = PlayQueue()
        queue.replace(with: tracks(3), context: context, startAt: 9, shuffle: false)
        XCTAssertEqual(queue.currentIndex, 2)
        queue.replace(with: tracks(3), context: context, startAt: -1, shuffle: false)
        XCTAssertEqual(queue.currentIndex, 0)
    }

    func testEmptyQueue() {
        var queue = PlayQueue()
        queue.replace(with: [], context: context, startAt: 0, shuffle: true)
        XCTAssertNil(queue.current)
        XCTAssertTrue(queue.entries.isEmpty)
    }

    func testTheRestOfAListComesAfterItsFirstPages() {
        var queue = PlayQueue()
        queue.replace(with: Array(tracks(6)[..<3]), context: context, startAt: 1, shuffle: false)
        queue.appendRest(Array(tracks(6)[3...]), context: context)
        XCTAssertEqual(queue.entries.map(\.track.id), (0..<6).map { "t\($0)" })
        XCTAssertEqual(queue.current?.track.id, "t1")
    }

    func testTheRestOfAListIsShuffledBehindQueuedTracks() {
        var queue = PlayQueue()
        queue.replace(with: Array(tracks(40)[..<3]), context: context, startAt: 0, shuffle: true)
        queue.addToQueue([tracks(41)[40]], context: context)
        queue.appendRest(Array(tracks(40)[3...]), context: context)
        XCTAssertEqual(queue.current?.track.id, "t0")
        XCTAssertEqual(queue.upNext.first?.track.id, "t40")
        XCTAssertEqual(Set(queue.entries.map(\.track.id)).count, 41)
        XCTAssertNotEqual(queue.upNext.dropFirst().map(\.track.id), (1..<40).map { "t\($0)" })
        queue.setShuffle(false)
        XCTAssertEqual(queue.entries.map(\.track.id), ["t0", "t40"] + (1..<40).map { "t\($0)" })
    }

    func testLyricsOutOfOrderAreSorted() {
        let lyrics = Lyrics(lrc: "[ar:Someone]\n[00:20.00] Second\r\n[00:05.50] First\n\n[01:00.00]\n", text: nil, provider: nil)
        XCTAssertEqual(lyrics.lines.map(\.text), ["First", "Second", ""])
        XCTAssertNil(lyrics.lineIndex(at: 5.0))
        XCTAssertEqual(lyrics.lineIndex(at: 5.5), 0)
        XCTAssertEqual(lyrics.lineIndex(at: 30), 1)
        XCTAssertEqual(lyrics.lineIndex(at: 500), 2)
        // Ids follow the sorted order, so views keyed by id stay in step.
        XCTAssertEqual(lyrics.lines.map(\.id), [0, 1, 2])
    }

    func testLyricsLineWithTwoTimesShowsTwice() {
        let lyrics = Lyrics(lrc: "[00:01.00]Verse\n[00:02.00][00:04.00]Chorus\n[00:03.00]Bridge\n", text: nil, provider: nil)
        XCTAssertEqual(lyrics.lines.map(\.text), ["Verse", "Chorus", "Bridge", "Chorus"])
        XCTAssertEqual(lyrics.lines.map(\.time), [1, 2, 3, 4])
        XCTAssertEqual(lyrics.lines.map(\.id), [0, 1, 2, 3])
    }

    func testTimelineIndexAndParts() {
        let timeline = LyricTimeline(
            trackID: "t", lines: [.init(start: 0, text: "A"), .init(start: 0, text: "B"), .init(start: 14.9, text: "C")],
            style: LyricArtworkStyle.allCases[0], duration: 0
        )
        // Lines at the same moment: the later one shows.
        XCTAssertEqual(timeline.index(at: 0), 1)
        XCTAssertEqual(timeline.index(at: 20), 2)
        // A length not known yet still makes one part.
        XCTAssertEqual(timeline.chunkCount, 1)
        XCTAssertFalse(timeline.frameTimes(of: 0).isEmpty)
    }
}
