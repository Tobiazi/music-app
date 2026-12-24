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

/// When a track that couldn't be loaded ahead is asked for again: after 15
/// seconds, then 30, 60 and every 2 minutes.
struct PrefetchRetry {
    private(set) var at: Date
    let wait: Double

    init(after last: PrefetchRetry?, now: Date = Date()) {
        wait = last.map { min($0.wait * 2, 120) } ?? 15
        at = now.addingTimeInterval(wait)
    }

    func isDue(at now: Date = Date()) -> Bool { now >= at }

    /// The next try has started. It sets a new time when it fails too.
    mutating func started() { at = .distantFuture }
}

/// Measures the time from a tap to the first sound, for the log.
struct StartTiming {
    let from: Date
    /// Seconds from the tap until the stream's address was there, and until
    /// the player was ready to play it.
    var stream: Double?
    var ready: Double?

    init(from: Date = Date()) { self.from = from }

    mutating func streamArrived(at now: Date = Date()) { stream = stream ?? now.timeIntervalSince(from) }
    mutating func becameReady(at now: Date = Date()) { ready = ready ?? now.timeIntervalSince(from) }

    /// "Sound after 0.92 s: stream 0.21, ready 0.35".
    func line(at now: Date = Date()) -> String {
        func text(_ seconds: Double?) -> String { seconds.map { String(format: "%.2f", $0) } ?? "unknown" }
        return "Sound after \(text(now.timeIntervalSince(from))) s: stream \(text(stream)), ready \(text(ready))"
    }
}

/// How long the lyrics wait until they look at the position again.
enum LyricsPause {
    static let longest = 0.2

    /// Until the next line starts, but at most `longest`. `position` has the
    /// offset added. `lead` is how much earlier the lock screen shows a line,
    /// so both moments count. While the song stands still it's always
    /// `longest`: the next line never comes closer then.
    static func seconds(lyrics: Lyrics, position: Double, lead: Double, isMoving: Bool) -> Double {
        guard isMoving else { return longest }
        var pause = longest
        for time in [position, position + lead] {
            let next = lyrics.lineIndex(at: time).map { $0 + 1 } ?? 0
            guard lyrics.lines.indices.contains(next) else { continue }
            // A moment after the start, so the line counts as current.
            pause = min(pause, lyrics.lines[next].time - time + 0.005)
        }
        return max(pause, 0.02)
    }
}
