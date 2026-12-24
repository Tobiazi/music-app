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
                let pause = self?.tick() ?? LyricsPause.longest
                try? await Task.sleep(for: .seconds(pause))
            }
        }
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

    /// Brings the line and the lock screen up to date. Returns the seconds
    /// until that is needed again.
    private func tick() -> Double {
        let current = player.current?.track.id
        if current != trackID {
            failedLookups = 0
            retryAt = nil
            trackChanged(to: current)
        } else if let retryAt, Date() >= retryAt {
            // The lookup failed, such as on a moment without a connection.
            self.retryAt = nil
            trackChanged(to: current)
        }
        // Not while paused, or every launch would make a request.
        if player.isPlaying, Date() >= nextLookupAt {
            nextLookupAt = Date().addingTimeInterval(Self.upcomingInterval)
            lookUpUpcoming()
        }

        guard let lyrics, lyrics.isSynced else {
            if currentIndex != nil { currentIndex = nil }
            clearLockScreen()
            updateLiveActivity(line: nil, next: nil)
            return LyricsPause.longest
        }
        let now = player.livePosition
        noteIfStuck(now)
        // Loading, buffering and a seek hold the position in one place.
        let pause = LyricsPause.seconds(
            lyrics: lyrics, position: now + offset, lead: settings.lockScreenLyrics == .artwork ? artworkLead : 0,
            isMoving: player.isPlaying && now != lastTickPosition
        )
        lastTickPosition = now
        let index = lyrics.lineIndex(at: now + offset)
        if index != currentIndex { currentIndex = index }

        // The song timeline covers the time before the first line too.
        if settings.lockScreenLyrics == .artwork, LockScreenArt.isSupported {
            player.setLockScreenLine(nil)
            lockArt.showTimeline(timeline(for: lyrics), elapsed: now, isPlaying: player.isPlaying)
            if Date() >= nextUpcomingAt {
                nextUpcomingAt = Date().addingTimeInterval(Self.upcomingInterval)
                prepareUpcoming()
            }
        }

        guard let index else {
            if settings.lockScreenLyrics == .artwork, !LockScreenArt.isSupported,
               let shown = lyrics.lineIndex(at: now + offset + artworkLead) {
                // The first line comes in early too, like every other line.
                player.setLockScreenLine(nil)
                lockArt.showLyrics(artworkContent(lyrics, shown), upcoming: artworkContent(lyrics, shown + 1))
            } else if !(settings.lockScreenLyrics == .artwork && LockScreenArt.isSupported) {
                clearLockScreen()
            }
            updateLiveActivity(line: nil, next: lyrics.lines.first.map { Self.shown($0.text) }, until: lyrics.lines.first.map(position(of:)))
            return pause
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
        case .artwork where LockScreenArt.isSupported:
            break
        case .artwork:
            player.setLockScreenLine(nil)
            let shown = lyrics.lineIndex(at: now + offset + artworkLead) ?? index
            lockArt.showLyrics(artworkContent(lyrics, shown), upcoming: artworkContent(lyrics, shown + 1))
        }
        return pause
    }

    @ObservationIgnored private var lastTickPosition = -1.0

    @ObservationIgnored private var stuckCheck = StuckCheck()

    /// Logs when the position stays put for a while as music plays, which
    /// would hold the lyrics on one line.
    private func noteIfStuck(_ position: Double) {
        switch stuckCheck.note(position: position, isPlaying: player.isPlaying, at: Date()) {
        case .stuck:
            AppLog.error(.playback, "Position stuck at \(String(format: "%.1f", position)) s for 3 s while playing")
        case .movesAgain:
            AppLog.note(.playback, "Position moves again at \(String(format: "%.1f", position)) s")
        case nil:
            break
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
            // While the stream loads or stalls the song stands still, so
            // bars moved on by iOS would run ahead of it.
            timing: player.isLoading || player.isBuffering ? nil : LyricsLiveActivity.Timing(
                elapsed: player.livePosition, duration: player.duration, lineStart: start, lineEnd: end,
                karaoke: settings.liveActivityKaraoke, showsProgress: settings.liveActivityProgress
            )
        )
    }

    /// The lyrics as one timeline for the lock screen.
    private func timeline(for lyrics: Lyrics) -> LyricTimeline {
        timeline(for: lyrics, trackID: trackID ?? "", offset: offset, duration: player.duration)
    }

    private func timeline(for lyrics: Lyrics, trackID: String, offset: Double, duration: Double) -> LyricTimeline {
        Self.timeline(for: lyrics, trackID: trackID, offset: offset, duration: duration, style: settings.lyricArtworkStyle, settings: settings)
    }

    /// The lyrics as one timeline in `style`, as the lock screen shows
    /// them. Downloaded tracks' clips are made ahead from this too.
    static func timeline(for lyrics: Lyrics, trackID: String, offset: Double, duration: Double,
                         style: LyricArtworkStyle, settings: AppSettings) -> LyricTimeline {
        LyricTimeline(
            trackID: trackID,
            lines: lyrics.lines.map { LyricTimeline.Line(start: max($0.time - offset, 0), text: Self.shown($0.text)) },
            style: style, textScale: settings.lyricTextScale,
            transition: settings.lyricTransition, transitionSeconds: settings.lyricTransitionSeconds,
            duration: duration
        )
    }

    /// With a transition, the artwork changes a little early, so the new
    /// line is halfway in as it's sung.
    private var artworkLead: Double {
        settings.lyricTransition == .cut ? 0 : settings.lyricTransitionSeconds / 2
    }

    /// The offset set for a track, in seconds.
    static func savedOffset(for trackID: String) -> Double {
        (UserDefaults.standard.dictionary(forKey: offsetsKey) as? [String: Double])?[trackID] ?? 0
    }

    /// Lookups of the playing track's lyrics that failed in a row, and
    /// when to try again: after 10 s, then 20, 40, 80 and every 2 minutes.
    @ObservationIgnored private var failedLookups = 0
    @ObservationIgnored private var retryAt: Date?

    /// Seconds between looks at the next song in the queue.
    private static let upcomingInterval = 5.0
    /// When the next song is given to the lock screen, and when its lyrics
    /// are looked up. The lookup runs in every mode, so the lyrics are there
    /// when the song starts.
    @ObservationIgnored private var nextUpcomingAt = Date.distantPast
    @ObservationIgnored private var nextLookupAt = Date.distantPast
    @ObservationIgnored private var upcomingLookup: String?

    /// Gives the lock screen the next song's lyrics, so their clips can be
    /// made while Musa is open. Looks them up first if needed.
    private func prepareUpcoming() {
        guard let next = player.queue.nextEntry?.track else {
            lockArt.prepareUpcoming(nil, track: nil)
            return
        }
        if let lyrics = cache[next.id] {
            lockArt.prepareUpcoming(
                lyrics.isSynced ? timeline(for: lyrics, trackID: next.id, offset: offsets[next.id] ?? 0, duration: next.duration) : nil,
                track: next
            )
            return
        }
        lookUpUpcoming()
    }

    /// Finds the next song's lyrics, once per song.
    private func lookUpUpcoming() {
        guard let next = player.queue.nextEntry?.track, cache[next.id] == nil,
              !missing.contains(next.id), upcomingLookup != next.id else { return }
        // A downloaded track's lyrics are on the phone, also offline.
        // One without synced lyrics is asked about again.
        let saved = LyricsDisk.load(next.id)
        if let saved, saved.isSynced {
            cache[next.id] = saved
            return
        }
        upcomingLookup = next.id
        Task { [weak self] in
            guard let self else { return }
            do {
                let found = try await self.catalog.lyrics(trackID: next.id)
                if let found, found.isSynced || found.text?.isEmpty == false {
                    self.cache[next.id] = found
                    // Only downloaded tracks have a file.
                    if saved != nil { LyricsDisk.save(found, for: next.id) }
                } else if saved?.text?.isEmpty != false {
                    self.missing.insert(next.id)
                }
            } catch {
                // Tried again in a while. The playing song's own lookup is separate.
                try? await Task.sleep(for: .seconds(60))
                if self.upcomingLookup == next.id { self.upcomingLookup = nil }
            }
        }
    }

    private static func describe(_ lyrics: Lyrics) -> String {
        lyrics.isSynced ? "Synced, \(lyrics.lines.count) lines" : "Not synced: only the Lyrics page shows them"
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
            LockArtStatus.shared.lyrics = "No track"
            return
        }
        if let cached = cache[id] {
            lyrics = cached
            state = .loaded
            LockArtStatus.shared.lyrics = Self.describe(cached)
            return
        }
        if missing.contains(id) {
            state = .none
            LockArtStatus.shared.lyrics = "No lyrics"
            return
        }
        // Downloaded tracks' lyrics are on the phone. A track saved without
        // synced lyrics is asked about again, as Tidal may have them now.
        let saved = LyricsDisk.load(id)
        if let saved, saved.isSynced {
            cache[id] = saved
            lyrics = saved
            state = .loaded
            LockArtStatus.shared.lyrics = Self.describe(saved)
            return
        }
        state = .loading
        LockArtStatus.shared.lyrics = "Looking for lyrics"
        if let saved, saved.text?.isEmpty == false {
            // Shown until the lookup answers, and kept if it fails.
            lyrics = saved
            state = .loaded
            LockArtStatus.shared.lyrics = Self.describe(saved)
        }
        loadTask = Task { [weak self] in
            guard let self else { return }
            let found: Lyrics?
            do {
                found = try await self.catalog.lyrics(trackID: id)
            } catch {
                // Offline or a failed request: tried again in a moment, instead
                // of remembering it as a track without lyrics.
                guard !Task.isCancelled, self.trackID == id else { return }
                // Offline with lyrics saved on the phone: those are enough.
                if saved != nil {
                    if self.lyrics == nil {
                        self.state = .none
                        LockArtStatus.shared.lyrics = "No lyrics"
                    }
                    return
                }
                self.state = .none
                self.failedLookups += 1
                self.retryAt = Date().addingTimeInterval(min(10 * pow(2, Double(self.failedLookups - 1)), 120))
                LockArtStatus.shared.lyrics = "Couldn't get lyrics: \(error.localizedDescription)"
                AppLog.note(.lyrics, "Lyrics of \(id) failed: \(error.localizedDescription)")
                return
            }
            guard !Task.isCancelled, self.trackID == id else { return }
            if let found, found.isSynced || found.text?.isEmpty == false {
                self.cache[id] = found
                // Only downloaded tracks have a file.
                if saved != nil { LyricsDisk.save(found, for: id) }
                self.lyrics = found
                self.state = .loaded
                LockArtStatus.shared.lyrics = Self.describe(found)
            } else if self.lyrics == nil {
                self.missing.insert(id)
                self.state = .none
                LockArtStatus.shared.lyrics = "No lyrics"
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
