import ActivityKit
import UIKit

/// Starts, updates and ends the lyrics Live Activity. Musa plays in the
/// background, so it can update the activity itself as each line starts.
@MainActor
final class LyricsLiveActivity {
    private var activity: Activity<LyricsActivityAttributes>?
    private var state: LyricsActivityAttributes.ContentState?
    private var coverTrackID: String?
    private var cover: Data?
    private var starting = false

    init() {
        // An activity left over from before Musa was closed.
        for old in Activity<LyricsActivityAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Where playback is, for the parts of the activity that iOS moves on
    /// its own between updates.
    struct Timing {
        var elapsed: Double
        var duration: Double
        var lineStart: Double?
        var lineEnd: Double?
        var karaoke: LyricKaraoke
        var showsProgress: Bool
    }

    func update(
        enabled: Bool, track: Track?, line: String?, next: String?, isPlaying: Bool,
        transition: LyricTransition = .fade, timing: Timing? = nil
    ) {
        guard enabled, let track, ActivityAuthorizationInfo().areActivitiesEnabled else {
            end()
            return
        }
        if coverTrackID != track.id {
            coverTrackID = track.id
            cover = nil
            loadCover(for: track)
        }
        var newState = LyricsActivityAttributes.ContentState(
            title: track.displayTitle, artist: track.artistNames,
            line: line, next: next, isPlaying: isPlaying, cover: cover, transition: transition
        )
        if let timing, isPlaying {
            let now = Date()
            newState.karaoke = timing.karaoke
            if timing.karaoke != .off, line != nil, let start = timing.lineStart, let end = timing.lineEnd, end > start {
                newState.lineStart = Self.steady(now.addingTimeInterval(start - timing.elapsed), state?.lineStart)
                newState.lineEnd = Self.steady(now.addingTimeInterval(end - timing.elapsed), state?.lineEnd)
            }
            if timing.showsProgress, timing.duration > 0 {
                newState.songStart = Self.steady(now.addingTimeInterval(-timing.elapsed), state?.songStart)
                newState.songEnd = Self.steady(now.addingTimeInterval(timing.duration - timing.elapsed), state?.songEnd)
            }
        }
        guard newState != state else { return }
        state = newState
        let content = ActivityContent(state: newState, staleDate: nil)
        if let activity, activity.activityState == .active {
            Task { await activity.update(content) }
        } else if isPlaying, !starting {
            starting = true
            do {
                activity = try Activity.request(attributes: LyricsActivityAttributes(), content: content, pushType: nil)
                LockArtLog.note("Live Activity started")
            } catch {
                LockArtLog.note("Live Activity didn't start: \(error)")
            }
            starting = false
        }
    }

    /// The time already sent when it's within a third of a second of the
    /// new one, so small wobbles in the playback clock don't cause updates.
    nonisolated static func steady(_ new: Date, _ old: Date?) -> Date {
        guard let old, abs(old.timeIntervalSince(new)) < 0.35 else { return new }
        return old
    }

    private func end() {
        state = nil
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// A 60 pixel JPEG of the cover, small enough for the activity's state.
    private func loadCover(for track: Track) {
        guard let url = track.coverURL(width: 160) else { return }
        let id = track.id
        Task { [weak self] in
            guard let image = await ImageStore.shared.image(for: url) else { return }
            let data = await Task.detached(priority: .utility) { () -> Data? in
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let small = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60), format: format).image { _ in
                    image.draw(in: CGRect(x: 0, y: 0, width: 60, height: 60))
                }
                return small.jpegData(compressionQuality: 0.6)
            }.value
            guard let self, self.coverTrackID == id else { return }
            self.cover = data
            // The next update carries it.
            self.state = nil
        }
    }
}
