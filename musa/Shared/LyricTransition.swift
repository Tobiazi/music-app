import Foundation

/// How one lyric line gives way to the next on the lock screen. Used by
/// the lyric artwork and by the Live Activity.
enum LyricTransition: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    /// The new line shows at once.
    case cut
    /// The old line fades out as the new one fades in.
    case fade
    /// The old line drifts up and fades, the new one rises into its place.
    case rise
    /// The new line pushes the old one up and out, like a scrolling list.
    case push
    /// The old line grows and fades, the new one settles in from smaller.
    case zoom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cut: "Cut"
        case .fade: "Fade"
        case .rise: "Rise"
        case .push: "Push"
        case .zoom: "Zoom"
        }
    }
}
