import XCTest
@testable import Musa

/// The small decisions about time in the player and the lyrics, made by
/// functions without a player: when the position counts as stuck, how long
/// the lyrics wait, and when the next track is asked for again.
final class PlayerTimingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Loading at launch

    func testAnEarlyLoadIsWaitedFor() {
        let early = EarlyLoad<Int> {
            Thread.sleep(forTimeInterval: 0.05)
            return 7
        }
        XCTAssertEqual(early.wait(), 7)
        XCTAssertEqual(early.wait(), 7)
        XCTAssertNil(EarlyLoad<Int> { nil }.wait())
    }

    // MARK: - Loading the next track ahead

    func testAFailedLoadAheadWaitsLongerEachTime() {
        var retry: PrefetchRetry?
        var waits: [Double] = []
        for _ in 0..<5 {
            retry = PrefetchRetry(after: retry, now: start)
            waits.append(retry?.wait ?? 0)
        }
        XCTAssertEqual(waits, [15, 30, 60, 120, 120])
    }

    func testARetryRunsOnceWhenItsTimeComes() {
        var retry = PrefetchRetry(after: nil, now: start)
        XCTAssertFalse(retry.isDue(at: start.addingTimeInterval(14)))
        XCTAssertTrue(retry.isDue(at: start.addingTimeInterval(15)))
        retry.started()
        XCTAssertFalse(retry.isDue(at: start.addingTimeInterval(1000)))
        XCTAssertEqual(PrefetchRetry(after: retry, now: start).wait, 30)
    }

    // MARK: - Waiting for the next line

    func testTheLyricsWakeAsTheNextLineStarts() {
        let lyrics = Lyrics(lrc: "[00:10.00]One\n[00:12.00]Two\n[00:12.00]Three", text: nil, provider: nil)
        func pause(_ position: Double, lead: Double = 0, isMoving: Bool = true) -> Double {
            LyricsPause.seconds(lyrics: lyrics, position: position, lead: lead, isMoving: isMoving)
        }
        // Far from a line, before the first one and after the last one.
        for position in [0, 5, 10.5, 12, 100] { XCTAssertEqual(pause(position), 0.2) }
        // Just before a line. The wake comes after its start.
        XCTAssertEqual(pause(9.95), 0.055, accuracy: 0.0001)
        XCTAssertEqual(pause(11.9), 0.105, accuracy: 0.0001)
        // Never so short that it wakes all the time.
        XCTAssertEqual(pause(9.996), 0.02, accuracy: 0.0001)
        // The lock screen shows the line 0.3 s earlier.
        XCTAssertEqual(pause(9.6, lead: 0.3), 0.105, accuracy: 0.0001)
        XCTAssertEqual(pause(9.9, lead: 0.3), 0.105, accuracy: 0.0001)
        XCTAssertEqual(pause(9.95, isMoving: false), 0.2)
        XCTAssertEqual(LyricsPause.seconds(lyrics: Lyrics(lrc: nil, text: "a", provider: nil), position: 1, lead: 0, isMoving: true), 0.2)
    }

    // MARK: - From a tap to the sound

    func testTheStartIsMeasuredFromTheTap() {
        var timing = StartTiming(from: start)
        timing.streamArrived(at: start.addingTimeInterval(0.21))
        timing.streamArrived(at: start.addingTimeInterval(5))
        XCTAssertEqual(timing.line(at: start.addingTimeInterval(0.5)), "Sound after 0.50 s: stream 0.21, ready unknown")
        timing.becameReady(at: start.addingTimeInterval(0.35))
        XCTAssertEqual(timing.line(at: start.addingTimeInterval(0.92)), "Sound after 0.92 s: stream 0.21, ready 0.35")
    }

    // MARK: - A position that stands still

    func testAPauseIsNotAStuckPosition() {
        var check = StuckCheck()
        XCTAssertNil(check.note(position: 10, isPlaying: true, at: start))
        for second in 1...60 {
            XCTAssertNil(check.note(position: 10, isPlaying: false, at: start.addingTimeInterval(Double(second))))
        }
        XCTAssertNil(check.note(position: 10, isPlaying: true, at: start.addingTimeInterval(60.2)))
        XCTAssertNil(check.note(position: 10.2, isPlaying: true, at: start.addingTimeInterval(60.4)))
    }

    func testStandingStillWhilePlayingIsNotedOnce() {
        var check = StuckCheck()
        var events: [StuckCheck.Event] = []
        for tick in 0...50 {
            if let event = check.note(position: 10, isPlaying: true, at: start.addingTimeInterval(Double(tick) / 5)) { events.append(event) }
        }
        XCTAssertEqual(events, [.stuck])
        XCTAssertEqual(check.note(position: 10.1, isPlaying: true, at: start.addingTimeInterval(11)), .movesAgain)
        XCTAssertNil(check.note(position: 10.3, isPlaying: true, at: start.addingTimeInterval(11.2)))
    }
}
