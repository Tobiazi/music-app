import Foundation
import Observation

/// Lyrics of the playing track and its current line. Also puts the current
/// line on the lock screen when that setting is on.
@MainActor
@Observable
final class LyricsController {
    enum State: Equatable {
        case idle, loading, none, loaded
    }

    private(set) var state: State = .idle
    private(set) var lyrics: Lyrics?
    private(set) var trackID: String?
    private(set) var currentIndex: Int?
    /// Seconds added to the playback position before finding the line. A
    /// positive offset shows each line earlier.
    private(set) var offset: Double = 0

    @ObservationIgnored private let player: MusaPlayer
    @ObservationIgnored private let catalog: TidalCatalog
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let lockArt: LockScreenArt
    @ObservationIgnored private let liveActivity: LyricsLiveActivity
    @ObservationIgnored private var cache: [String: Lyrics] = [:]
    @ObservationIgnored private var missing: Set<String> = []
    @ObservationIgnored private var offsets: [String: Double]
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    private static let offsetsKey = "lyrics.offsets"

    init(player: MusaPlayer, catalog: TidalCatalog, settings: AppSettings, lockArt: LockScreenArt, liveActivity: LyricsLiveActivity) {
        self.player = player
        self.catalog = catalog
        self.settings = settings
        self.lockArt = lockArt
        self.liveActivity = liveActivity
        offsets = (UserDefaults.standard.dictionary(forKey: Self.offsetsKey) as? [String: Double]) ?? [:]
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Shows a test clip on the lock screen for a minute. See `LockScreenArt.runAnimationTest`.
    func runLockScreenTest() async -> String {
        await lockArt.runAnimationTest()
    }

    // MARK: - Offset

    func adjustOffset(by delta: Double) {
        setOffset((offset + delta).rounded(toPlaces: 1))
    }

    func resetOffset() { setOffset(0) }

    private func setOffset(_ value: Double) {
        offset = value
        guard let trackID else { return }
        offsets[trackID] = value == 0 ? nil : value
        UserDefaults.standard.set(offsets, forKey: Self.offsetsKey)
    }

    /// The playback position for a line, taking the offset into account.
    func position(of line: Lyrics.Line) -> Double {
        max(line.time - offset, 0)
    }

    // MARK: - Following playback

    private func tick() {
        let current = player.current?.track.id
        if current != trackID { trackChanged(to: current) }

        guard let lyrics, lyrics.isSynced else {
            if currentIndex != nil { currentIndex = nil }
            clearLockScreen()
            updateLiveActivity(line: nil, next: nil)
            return
        }
        let index = lyrics.lineIndex(at: player.elapsed + offset)
        if index != currentIndex { currentIndex = index }

        // The song timeline covers the time before the first line too.
        if settings.lockScreenLyrics == .artwork, settings.lockScreenEngine == .timeline, LockScreenArt.isSupported {
            player.setLockScreenLine(nil)
            lockArt.showTimeline(timeline(for: lyrics), elapsed: player.elapsed, isPlaying: player.isPlaying)
        }

        guard let index else {
            if !(settings.lockScreenLyrics == .artwork && settings.lockScreenEngine == .timeline && LockScreenArt.isSupported) {
                clearLockScreen()
            }
            updateLiveActivity(line: nil, next: lyrics.lines.first.map { Self.shown($0.text) }, until: lyrics.lines.first.map(position(of:)))
            return
        }
        let text = Self.shown(lyrics.lines[index].text)
        let next = lyrics.lines.indices.contains(index + 1) ? Self.shown(lyrics.lines[index + 1].text) : nil
        updateLiveActivity(
            line: text, next: next, from: position(of: lyrics.lines[index]),
            until: lyrics.lines.indices.contains(index + 1) ? position(of: lyrics.lines[index + 1]) : nil
        )
        switch settings.lockScreenLyrics {
        case .off:
            clearLockScreen()
        case .line:
            lockArt.showLyrics(nil, upcoming: nil)
            player.setLockScreenLine(text)
        case .artwork where settings.lockScreenEngine == .timeline && LockScreenArt.isSupported:
            break
        case .artwork:
            player.setLockScreenLine(nil)
            // With a transition, the artwork changes a little early, so the
            // new line is halfway in as it's sung.
            let lead = settings.lyricTransition == .cut ? 0 : settings.lyricTransitionSeconds / 2
            let shown = lyrics.lineIndex(at: player.elapsed + offset + lead) ?? index
            lockArt.showLyrics(artworkContent(lyrics, shown), upcoming: artworkContent(lyrics, shown + 1))
        }
    }

    /// The lines around `index` for the lock screen's lyric artwork.
    private func artworkContent(_ lyrics: Lyrics, _ index: Int) -> LyricArtwork.Content? {
        guard lyrics.lines.indices.contains(index) else { return nil }
        let line = lyrics.lines[index]
        return LyricArtwork.Content(
            previous: index > 0 ? Self.shown(lyrics.lines[index - 1].text) : nil,
            current: Self.shown(line.text),
            next: lyrics.lines.indices.contains(index + 1) ? Self.shown(lyrics.lines[index + 1].text) : nil,
            style: settings.lyricArtworkStyle,
            lineStart: position(of: line),
            textScale: settings.lyricTextScale,
            transition: settings.lyricTransition,
            transitionSeconds: settings.lyricTransitionSeconds,
            lineEnd: lyrics.lines.indices.contains(index + 1) ? position(of: lyrics.lines[index + 1]) : nil
        )
    }

    /// `from` and `until` are where the line starts and the next one
    /// starts, in seconds into the track, for what moves on its own.
    private func updateLiveActivity(line: String?, next: String?, from start: Double? = nil, until end: Double? = nil) {
        liveActivity.update(
            enabled: settings.lyricsLiveActivity,
            track: player.current?.track,
            line: line,
            next: next,
            isPlaying: player.isPlaying,
            transition: settings.lyricTransition,
            timing: LyricsLiveActivity.Timing(
                elapsed: player.elapsed, duration: player.duration, lineStart: start, lineEnd: end,
                karaoke: settings.liveActivityKaraoke, showsProgress: settings.liveActivityProgress
            )
        )
    }

    /// The lyrics as one timeline for the lock screen.
    private func timeline(for lyrics: Lyrics) -> LyricTimeline {
        LyricTimeline(
            trackID: trackID ?? "",
            lines: lyrics.lines.map { LyricTimeline.Line(start: position(of: $0), text: Self.shown($0.text)) },
            style: settings.lyricArtworkStyle, textScale: settings.lyricTextScale,
            transition: settings.lyricTransition, transitionSeconds: settings.lyricTransitionSeconds,
            duration: player.duration
        )
    }

    /// An empty line is a pause in the singing.
    private static func shown(_ text: String) -> String {
        text.isEmpty ? "♪" : text
    }

    private func clearLockScreen() {
        player.setLockScreenLine(nil)
        lockArt.showLyrics(nil, upcoming: nil)
    }

    private func trackChanged(to id: String?) {
        trackID = id
        currentIndex = nil
        lyrics = nil
        offset = id.flatMap { offsets[$0] } ?? 0
        clearLockScreen()
        loadTask?.cancel()
        guard let id else {
            state = .idle
            return
        }
        if let cached = cache[id] {
            lyrics = cached
            state = .loaded
            return
        }
        if missing.contains(id) {
            state = .none
            return
        }
        state = .loading
        loadTask = Task { [weak self] in
            guard let self else { return }
            let found: Lyrics?
            do {
                found = try await self.catalog.lyrics(trackID: id)
            } catch {
                // Offline or a failed request: try again when the track plays next,
                // instead of remembering it as a track without lyrics.
                guard !Task.isCancelled, self.trackID == id else { return }
                self.state = .none
                return
            }
            guard !Task.isCancelled, self.trackID == id else { return }
            if let found, found.isSynced || found.text?.isEmpty == false {
                self.cache[id] = found
                self.lyrics = found
                self.state = .loaded
            } else {
                self.missing.insert(id)
                self.state = .none
            }
        }
    }
}

extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (self * factor).rounded() / factor
    }
}
