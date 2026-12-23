import CoreMedia
import XCTest
@testable import Musa

/// Edge cases of the lyrics: reading LRC, finding the line, the song's
/// timeline, the Live Activity's state and the lyrics kept on the phone.
final class LyricsTests: XCTestCase {
    private func lyrics(_ lrc: String) -> Lyrics {
        Lyrics(lrc: lrc, text: nil, provider: nil)
    }

    private func timeline(_ starts: [Double], duration: Double, transition: LyricTransition = .rise, seconds: Double = 0.4,
                          style: LyricArtworkStyle = .gradient) -> LyricTimeline {
        LyricTimeline(
            trackID: "t", lines: starts.enumerated().map { LyricTimeline.Line(start: $0.element, text: "Line \($0.offset)") },
            style: style, textScale: 1, transition: transition, transitionSeconds: seconds, duration: duration
        )
    }

    // MARK: - LRC

    func testDecimalsAndLongMinutes() {
        let lines = lyrics("[00:01]a\n[00:02.5]b\n[00:03.25]c\n[00:04.125]d\n[125:06.00]e").lines
        XCTAssertEqual(lines.map(\.text), ["a", "b", "c", "d", "e"])
        for (line, time) in zip(lines, [1, 2.5, 3.25, 4.125, 7506]) {
            XCTAssertEqual(line.time, time, accuracy: 0.000001)
        }
    }

    func testLineEndsBlankLinesAndTags() {
        let text = "[ar:Someone]\r\n[length:3:45]\r\n[offset:+500]\r\n\r\n[00:01.00]One\r\n\r\n[00:02.00]\r\nno time\r\n[00:03.00][Chorus] Three\r\n"
        XCTAssertEqual(lyrics(text).lines.map(\.text), ["One", "", "[Chorus] Three"])
        XCTAssertEqual(lyrics("[00:01.00]One\r[00:02.00]Two").lines.count, 2)
    }

    func testTextWithoutTimesIsNotSynced() {
        for text in ["", "\n\n", "Just words\nand more", "[ar:Someone]", "[", "[]", "[:]", "[00:01.00", "[aa:bb]x"] {
            XCTAssertFalse(lyrics(text).isSynced, text)
            XCTAssertNil(lyrics(text).lineIndex(at: 10), text)
        }
        XCTAssertFalse(Lyrics(lrc: nil, text: "Words", provider: nil).isSynced)
    }

    func testLinesWithTheSameTimeKeepTheirOrder() {
        let found = lyrics("[00:05.00]first\n[00:05.00]second\n[00:01.00]before")
        XCTAssertEqual(found.lines.map(\.text), ["before", "first", "second"])
        XCTAssertEqual(found.lineIndex(at: 5), 2)
    }

    func testLineIndexAgreesWithALinearSearch() {
        let found = lyrics("[00:00.00]a\n[00:01.00]b\n[00:01.00]c\n[00:02.50]d\n[00:07.00]e")
        for step in -10...100 {
            let time = Double(step) / 10
            XCTAssertEqual(found.lineIndex(at: time), found.lines.lastIndex { $0.time <= time }, "\(time)")
        }
    }

    /// Such a time makes `LyricTimeline.key` trap in `Int(_:)`.
    func testTimesThatAreNotNumbersAreSkipped() {
        for text in ["[nan:00.00]x", "[inf:00.00]x", "[00:inf]x", "[9e30:00.00]x"] {
            XCTAssertTrue(lyrics(text).lines.isEmpty, text)
        }
    }

    /// 1:08.21 is read as 68.21000000000001, and the player
    /// stands at 68.21 after a seek there.
    func testASeekToALineLandsOnThatLine() {
        let found = lyrics("[00:01.00]before\n[01:08.21]this")
        let landed = CMTime(seconds: found.lines[1].time, preferredTimescale: 600).seconds
        XCTAssertEqual(found.lineIndex(at: landed), 1)
    }

    func testRoundingTheOffset() {
        XCTAssertEqual((0.1 + 0.2).rounded(toPlaces: 1), 0.3)
        XCTAssertEqual((-0.5 + 0.5).rounded(toPlaces: 1), 0)
        XCTAssertEqual((-1.25).rounded(toPlaces: 0), -1)
    }

    // MARK: - Timeline

    func testTimelineWithoutLines() {
        let empty = timeline([], duration: 40)
        XCTAssertNil(empty.index(at: 10))
        XCTAssertFalse(empty.isChanging(at: 10))
        XCTAssertNil(empty.upcoming(after: nil))
        XCTAssertEqual(empty.content(nil).current, "♪")
        XCTAssertNil(empty.content(nil).next)
        XCTAssertNil(empty.content(nil).lineEnd)
        XCTAssertEqual(empty.content(3).current, "♪", "an index out of range is before the first line")
    }

    func testPartsCoverTheWholeSong() {
        for duration in [0, 1, 14.9, 15, 15.01, 30, 30.5, 31, 200, 3600] {
            let line = timeline([1, 5], duration: duration)
            XCTAssertGreaterThanOrEqual(Double(line.chunkCount) * LyricTimeline.chunkSeconds, duration)
            for chunk in 0..<line.chunkCount {
                let span = line.span(of: chunk)
                XCTAssertGreaterThanOrEqual(span.upperBound - span.lowerBound, 1)
                if chunk + 1 < line.chunkCount {
                    XCTAssertGreaterThanOrEqual(span.upperBound, line.span(of: chunk + 1).lowerBound, "\(duration), \(chunk)")
                }
            }
        }
    }

    func testEveryChangeStartsOnTime() {
        let starts = [0, 0, 0.05, 3, 3.1, 8, 14.9, 15, 16.9, 29]
        for style in LyricArtworkStyle.allCases {
            for seconds in [0.1, 0.25, 0.4, 0.6, 1] {
                let line = timeline(starts, duration: 31, seconds: seconds, style: style)
                for chunk in 0..<line.chunkCount {
                    let span = line.span(of: chunk)
                    let times = line.frameTimes(of: chunk)
                    XCTAssertEqual(times.first, 0)
                    XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
                    for start in starts.map({ $0 - line.lead }) where start >= span.lowerBound && start < span.upperBound - 0.05 {
                        let near = times.contains { (0...0.034).contains(span.lowerBound + Double($0) / 600 - start + 0.0000001) }
                        XCTAssertTrue(near, "\(style.rawValue), \(seconds) s, part \(chunk), change at \(start)")
                    }
                }
            }
        }
    }

    func testKeyFollowsWhatTheClipShows() {
        let base = timeline([1, 5], duration: 40)
        var other = base
        other.duration = 41
        XCTAssertEqual(other.key, base.key, "the length isn't in it")
        other = base
        other.lines[1].start = 5.5
        XCTAssertNotEqual(other.key, base.key)
        other = base
        other.lines[1].text = "Else"
        XCTAssertNotEqual(other.key, base.key)
        other = base
        other.textScale = 1.05
        XCTAssertNotEqual(other.key, base.key)
        other = base
        other.transitionSeconds = 0.6
        XCTAssertNotEqual(other.key, base.key)
    }

    /// Clips made before the colours changed look different from the stills.
    func testClipsFromOlderVersionsAreMadeAgain() {
        XCTAssertNotEqual(timeline([1, 5], duration: 40).key, Self.oldKey(timeline([1, 5], duration: 40)))
    }

    /// The key as version 3 made it.
    private static func oldKey(_ timeline: LyricTimeline) -> String {
        var text = "v3|\(timeline.trackID)|\(timeline.style.rawValue)|\(timeline.textScale)|\(timeline.transition.rawValue)|\(timeline.transitionSeconds)"
        for line in timeline.lines { text += "|\(Int(line.start * 100)):\(line.text)" }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return String(hash, radix: 36)
    }

    // MARK: - Live Activity

    func testTheLargestCoverThatFitsIsUsed() {
        let state = LyricsActivityAttributes.ContentState(title: "T", artist: "A", line: "L", next: "N", isPlaying: true)
        let covers = [6000, 3300, 1000].map { String(repeating: "A", count: $0) }
        XCTAssertEqual(LyricsLiveActivity.fitted(state, covers: covers).cover?.count, 3300)
        XCTAssertNil(LyricsLiveActivity.fitted(state, covers: []).cover)
        // A slash takes two bytes in JSON, and is counted so.
        let slashes = [String(repeating: "/", count: 3300), "AAAA"]
        XCTAssertEqual(LyricsLiveActivity.fitted(state, covers: slashes).cover, "AAAA")
    }

    func testLongTextInAnyScriptFits() {
        for text in ["x", "歌", "ж", "\"", "🎵", "\n"].map({ String(repeating: $0, count: 3000) }) {
            let state = LyricsActivityAttributes.ContentState(title: text, artist: text, line: text, next: text, isPlaying: true)
            let fitted = LyricsLiveActivity.fitted(state, covers: ["AAAA"])
            XCTAssertLessThanOrEqual(LyricsLiveActivity.size(of: fitted), LyricsLiveActivity.budget)
            XCTAssertEqual(fitted.line?.isEmpty, false)
        }
    }

    func testStateKeepsItsValuesBetweenAppAndWidget() throws {
        for transition in LyricTransition.allCases {
            for karaoke in LyricKaraoke.allCases {
                var state = LyricsActivityAttributes.ContentState(title: "T/\"", artist: "Ä", line: nil, next: nil, isPlaying: false)
                state.transition = transition
                state.karaoke = karaoke
                state.songStart = Date()
                state.songEnd = Date().addingTimeInterval(200.123)
                let data = try JSONEncoder().encode(state)
                XCTAssertEqual(try JSONDecoder().decode(LyricsActivityAttributes.ContentState.self, from: data), state)
            }
        }
    }

    func testSteadyTimeAtItsLimits() {
        let now = Date()
        XCTAssertEqual(LyricsLiveActivity.steady(now, now.addingTimeInterval(-0.3)), now.addingTimeInterval(-0.3))
        XCTAssertEqual(LyricsLiveActivity.steady(now, now.addingTimeInterval(-0.4)), now)
    }

    // MARK: - Lock screen page

    /// Lyrics found at once are noted before the lock screen
    /// artwork notices the new track, which then wrote over them.
    @MainActor
    func testANewTrackKeepsTheLyricsAlreadyNoted() {
        let status = LockArtStatus.shared
        let (title, lyrics) = (status.trackTitle, status.lyrics)
        defer {
            status.trackChanged(title)
            status.lyrics = lyrics
        }
        status.lyrics = "Synced, 12 lines"
        status.trackChanged("New track")
        XCTAssertEqual(status.lyrics, "Synced, 12 lines")
    }

    // MARK: - Lyrics on the phone

    func testBrokenOldAndEmptyFiles() throws {
        let id = "musatestlyricstest"
        let file = LyricsDisk.folder.appending(path: id + ".json")
        defer { LyricsDisk.remove(id) }
        for broken in ["", "{", "[]", "{\"lrc\": 5}"] {
            try Data(broken.utf8).write(to: file)
            XCTAssertNil(LyricsDisk.load(id), broken)
        }
        // Missing and unknown keys, as from another version of Musa.
        try Data("{\"lrc\": \"[00:01.00]One\", \"later\": true}".utf8).write(to: file)
        XCTAssertEqual(LyricsDisk.load(id)?.lines.map(\.text), ["One"])
        try Data("{}".utf8).write(to: file)
        let none = try XCTUnwrap(LyricsDisk.load(id))
        XCTAssertFalse(none.isSynced)
        XCTAssertNil(none.text)
        LyricsDisk.remove(id)
        XCTAssertNil(LyricsDisk.load(id))
        LyricsDisk.remove(id)
    }

    func testTextAndProviderAreKept() {
        let id = "musatestlyricstext"
        defer { LyricsDisk.remove(id) }
        LyricsDisk.save(Lyrics(lrc: nil, text: "Words 👩‍👩‍👧\n\"more\"", provider: "P"), for: id)
        XCTAssertEqual(LyricsDisk.load(id)?.text, "Words 👩‍👩‍👧\n\"more\"")
        XCTAssertEqual(LyricsDisk.load(id)?.provider, "P")
        XCTAssertEqual(LyricsDisk.load(id)?.isSynced, false)
    }
}
