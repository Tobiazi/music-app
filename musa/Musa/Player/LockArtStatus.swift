import Foundation
import Observation

/// What Musa is doing for the lock screen right now, for the Lock screen
/// page in Settings: the playing track's lyrics, what shows, how many of
/// the song's lyric clips are made, and what is being made.
@MainActor
@Observable
final class LockArtStatus {
    static let shared = LockArtStatus()

    var trackTitle: String?
    /// Whether the playing track has synced lyrics.
    var lyrics = "No track"
    /// What the lock screen shows.
    var showing = "Nothing yet"
    /// The playing song's 15 second lyric clips: made and in all.
    var partsMade = 0
    var partsTotal = 0
    /// What is being made now, if anything.
    var making: String?
    /// Seconds the lock screen takes to start a new clip, as measured.
    var loadSeconds: Double?
    /// The downloaded songs' lyric clips.
    var downloads = "Not started"
    var downloadsMaking: String?

    private init() {}

    func trackChanged(_ title: String?) {
        trackTitle = title
        lyrics = title == nil ? "No track" : "Looking for lyrics"
        showing = title == nil ? "Nothing" : "The cover"
        partsMade = 0
        partsTotal = 0
        making = nil
    }

    /// Seconds as m:ss.
    static func time(_ seconds: Double) -> String {
        let whole = Int(max(seconds, 0).rounded())
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}
