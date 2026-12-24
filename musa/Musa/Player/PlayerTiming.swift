import Foundation

// Small decisions about time, kept apart from the player so they can be tested.

/// Tells when the playing position hasn't moved for 3 seconds of playing.
struct StuckCheck {
    enum Event { case stuck, movesAgain }

    private var position = -1.0
    private var since = Date.distantFuture
    private var isNoted = false

    mutating func note(position: Double, isPlaying: Bool, at now: Date) -> Event? {
        if position != self.position {
            let wasNoted = isNoted
            self.position = position
            since = now
            isNoted = false
            return wasNoted ? .movesAgain : nil
        }
        // Time spent paused doesn't count, or the first moment after a
        // long pause would look stuck.
        guard isPlaying else {
            since = now
            return nil
        }
        guard !isNoted, now.timeIntervalSince(since) > 3 else { return nil }
        isNoted = true
        return .stuck
    }
}
