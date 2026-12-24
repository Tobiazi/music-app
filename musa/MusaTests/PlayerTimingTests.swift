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
