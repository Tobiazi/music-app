import ActivityKit
import UIKit

/// Starts, updates and ends the lyrics Live Activity. Musa plays in the
/// background, so it can update the activity itself as each line starts.
@MainActor
final class LyricsLiveActivity {
    private var activity: Activity<LyricsActivityAttributes>?
    /// The last state shown. Empty when the next one must be sent anyway.
    private var state: LyricsActivityAttributes.ContentState? {
        didSet { if state == nil { lastInput = nil } }
    }
    /// The last state before a cover was fitted into it. The same one again
    /// needs no work, and measuring a state means encoding it.
    private var lastInput: LyricsActivityAttributes.ContentState?
    /// Whether iOS allows Live Activities, asked at most once a second.
    private var allowed = (value: false, askedAt: Date.distantPast)
    private var coverTrackID: String?
    /// The cover in falling sizes, base64, for the largest that fits.
    private var covers: [String] = []
    /// The largest cover size allowed, raised after iOS refused a state
    /// as too big even though it measured under the limit here.
    private var smallestFirst = 0
    /// The last start failure logged, so a refusal that repeats every
    /// tick is logged once.
    private var lastStartError: String?
    private var loggedSizeFor: String?
    private var starting = false
    /// The newest state not yet sent, and the task sending states one
    /// after another.
    private var waiting: (content: ActivityContent<LyricsActivityAttributes.ContentState>, activity: Activity<LyricsActivityAttributes>)?
    private var sending: Task<Void, Never>?
    /// When the card was started. iOS ends a card 8 hours after its start,
    /// paused or not, so Musa starts a new one before that while it's open.
    private var startedAt: Date?
    private static let startedKey = "liveActivity.startedAt"
    /// After a failed start, the next try with an unchanged state waits.
    private var retryStartAt = Date.distantPast
    /// The line start the karaoke dates were last made for.
    private var sentLineStart: Double?

    init() {
        // A card left over from before Musa was closed. The first one still
        // showing is kept, because a new one can't be started while Musa is
        // in the background, as when iOS opens it for a play command.
        var kept = false
        for old in Activity<LyricsActivityAttributes>.activities {
            if !kept, Self.isLive(old) {
                kept = true
                activity = old
                startedAt = UserDefaults.standard.object(forKey: Self.startedKey) as? Date ?? Date()
            } else {
                Task { await old.end(nil, dismissalPolicy: .immediate) }
            }
        }
    }

    /// A stale card is past its stale date, but it still shows and takes updates.
    nonisolated private static func isLive(_ activity: Activity<LyricsActivityAttributes>) -> Bool {
        activity.activityState == .active || activity.activityState == .stale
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

    private func isAllowed() -> Bool {
        let now = Date()
        // A clock set back asks again too.
        if abs(now.timeIntervalSince(allowed.askedAt)) >= 1 {
            allowed = (ActivityAuthorizationInfo().areActivitiesEnabled, now)
        }
        return allowed.value
    }

    func update(
        enabled: Bool, track: Track?, line: String?, next: String?, isPlaying: Bool,
        transition: LyricTransition = .fade, timing: Timing? = nil
    ) {
        guard enabled, let track, isAllowed() else {
            end()
            return
        }
        if coverTrackID != track.id {
            coverTrackID = track.id
            covers = []
            // Another track with the same title and artist has its own cover.
            lastInput = nil
            // A smaller cover was needed for another track's state.
            smallestFirst = 0
            loadCover(for: track)
        }
        var newState = LyricsActivityAttributes.ContentState(
            title: track.displayTitle, artist: track.artistNames,
            line: line, next: next, isPlaying: isPlaying, cover: nil, transition: transition
        )
        if let timing, isPlaying {
            let now = Date()
            newState.karaoke = timing.karaoke
            if timing.karaoke != .off, line != nil, let start = timing.lineStart, let end = timing.lineEnd, end > start {
                // Dates of the line before are no base for a new line's.
                let sameLine = sentLineStart == start
                sentLineStart = start
                newState.lineStart = Self.steady(now.addingTimeInterval(start - timing.elapsed), sameLine ? state?.lineStart : nil)
                newState.lineEnd = Self.steady(now.addingTimeInterval(end - timing.elapsed), sameLine ? state?.lineEnd : nil)
            }
            if timing.showsProgress, timing.duration > 0 {
                newState.songStart = Self.steady(now.addingTimeInterval(-timing.elapsed), state?.songStart)
                newState.songEnd = Self.steady(now.addingTimeInterval(timing.duration - timing.elapsed), state?.songEnd)
            }
        }
        let isOpen = UIApplication.shared.applicationState == .active
        let isOld = startedAt.map { Date().timeIntervalSince($0) > 7 * 3600 } ?? false
        let isShowing = activity.map(Self.isLive) ?? false
        // A card that ended, was swiped away or is close to 8 hours old is
        // replaced while Musa is open, also when nothing else changed.
        let needsCard = isOpen && Date() >= retryStartAt && (!isShowing || isOld)
        if newState == lastInput, !needsCard { return }
        lastInput = newState
        newState = Self.fitted(newState, covers: Array(covers.dropFirst(smallestFirst)))
        guard newState != state || needsCard else { return }
        state = newState
        if loggedSizeFor != track.id, !covers.isEmpty {
            loggedSizeFor = track.id
            let size = Self.size(of: newState)
            let cover = newState.cover.map { "\($0.count * 3 / 4) B cover" } ?? "no cover"
            LockArtLog.note("Live Activity state: \(size) B with \(cover)")
        }
        // If Musa stops updating, as when it is closed, the card shows as
        // stopped once the song should have ended.
        var staleDate: Date?
        if let timing, isPlaying, timing.duration > 0 {
            staleDate = Date().addingTimeInterval(timing.duration - timing.elapsed + 30)
        }
        let content = ActivityContent(state: newState, staleDate: staleDate)
        if let activity, isShowing, !(isOpen && isOld) {
            send(content, to: activity)
        } else if isPlaying || isOpen, !starting {
            // iOS only lets Musa start a card while it's open, so one is
            // started then even when paused, ready for play on the lock screen.
            starting = true
            do {
                // An ended or dismissed card stays on the lock screen for
                // hours with its last line unless it's removed.
                if let old = activity {
                    Task { await old.end(nil, dismissalPolicy: .immediate) }
                }
                activity = nil
                waiting = nil
                activity = try Activity.request(attributes: LyricsActivityAttributes(), content: content, pushType: nil)
                startedAt = Date()
                UserDefaults.standard.set(startedAt, forKey: Self.startedKey)
                lastStartError = nil
                LockArtLog.note("Live Activity started")
            } catch {
                retryStartAt = Date().addingTimeInterval(5)
                let text = "\(error)"
                if text != lastStartError {
                    lastStartError = text
                    LockArtLog.note("Live Activity didn't start: \(text)")
                }
                // Too big by iOS's count: use a smaller cover from now on,
                // and drop it when none is left.
                if text.contains("ActivityPayloadError"), newState.cover != nil {
                    smallestFirst += 1
                    state = nil
                }
            }
            starting = false
        }
    }

    /// Sends states in order, one at a time, and always the newest last.
    /// Updates sent side by side could finish in any order, so after
    /// scrubbing an older position could win and the bar ran out of step.
    private func send(_ content: ActivityContent<LyricsActivityAttributes.ContentState>, to activity: Activity<LyricsActivityAttributes>) {
        // The card goes with the state, so a state never reaches a card
        // that was replaced while the loop slept.
        waiting = (content, activity)
        guard sending == nil else { return }
        sending = Task { [weak self] in
            while let self, let next = self.waiting {
                self.waiting = nil
                await next.activity.update(next.content)
                // Updates close together may be dropped by iOS.
                try? await Task.sleep(for: .milliseconds(250))
            }
            self?.sending = nil
        }
    }

    /// The time already sent when it's within a third of a second of the
    /// new one, so small wobbles in the playback clock don't cause updates.
    nonisolated static func steady(_ new: Date, _ old: Date?) -> Date {
        guard let old, abs(old.timeIntervalSince(new)) < 0.35 else { return new }
        return old
    }

    /// The largest state for the cover sizes that fits in the budget.
    /// Updates over iOS's 4 KB limit are dropped without an error, so the
    /// activity stayed on an old line while its bars kept moving.
    nonisolated static let budget = 3600

    nonisolated static func fitted(_ state: LyricsActivityAttributes.ContentState, covers: [String]) -> LyricsActivityAttributes.ContentState {
        var state = state
        for cover in covers {
            state.cover = cover
            if size(of: state) <= budget { return state }
        }
        state.cover = nil
        // Very long lines: shorten them rather than lose the update.
        for limit in [300, 150, 80] where size(of: state) > budget {
            state.line = state.line.map { String($0.prefix(limit)) }
            state.next = state.next.map { String($0.prefix(limit)) }
            state.title = String(state.title.prefix(limit))
            state.artist = String(state.artist.prefix(limit))
        }
        return state
    }

    nonisolated static func size(of state: LyricsActivityAttributes.ContentState) -> Int {
        (try? JSONEncoder().encode(state).count) ?? .max
    }

    private func end() {
        state = nil
        waiting = nil
        sentLineStart = nil
        guard let activity else { return }
        self.activity = nil
        startedAt = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// The cover as JPEGs from 66 down to 30 pixels, largest first. The
    /// activity shows it at most 44 points wide.
    private func loadCover(for track: Track) {
        guard let url = track.coverURL(width: 160) else { return }
        let id = track.id
        Task { [weak self] in
            guard let image = await ImageStore.shared.image(for: url) else {
                // Tried again in a while, such as after a moment offline.
                try? await Task.sleep(for: .seconds(20))
                if let self, self.coverTrackID == id { self.coverTrackID = nil }
                return
            }
            let covers = await Task.detached(priority: .utility) { Self.covers(of: image) }.value
            guard let self, self.coverTrackID == id else { return }
            self.covers = covers
            // The next update carries it.
            self.state = nil
        }
    }

    nonisolated static func covers(of image: UIImage) -> [String] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // Standard range: an extended range image can carry a gain map
        // and a wide colour profile, both too big for the state.
        format.preferredRange = .standard
        format.opaque = true
        return [(66, 0.6), (54, 0.5), (44, 0.45), (30, 0.4)].compactMap { side, quality in
            let size = CGSize(width: side, height: side)
            let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            return small.jpegData(compressionQuality: quality)?.base64EncodedString()
        }
    }
}
