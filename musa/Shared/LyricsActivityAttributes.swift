import ActivityKit
import Foundation

/// The Live Activity that shows the line being sung on the lock screen and
/// in the Dynamic Island. Shared by Musa and its widget extension.
struct LyricsActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        /// The line being sung. Nil between lines and without synced lyrics.
        var line: String?
        var next: String?
        var isPlaying: Bool
        /// The cover as a small JPEG in base64. A Live Activity can't load
        /// images itself, and its state has to stay under 4 KB. ActivityKit
        /// writes a `Data` value as a list of numbers, about 3.6 bytes for
        /// each byte, so a 2.5 KB cover made the state 9 KB and iOS dropped
        /// every update that carried it. A string costs 1.33 bytes a byte.
        var cover: String?
        /// How a new line takes the old one's place.
        var transition: LyricTransition = .fade
        /// When the line started and when the next one starts, while
        /// playing. iOS moves the karaoke between them by itself.
        var lineStart: Date?
        var lineEnd: Date?
        var karaoke: LyricKaraoke = .off
        /// When the track started and ends, while playing, for a bar that
        /// follows the song. Nil hides the bar.
        var songStart: Date?
        var songEnd: Date?
    }
}
