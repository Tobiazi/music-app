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
    @ObservationIgnored private var cache: [String: Lyrics] = [:]
    @ObservationIgnored private var missing: Set<String> = []
    @ObservationIgnored private var offsets: [String: Double]
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    private static let offsetsKey = "lyrics.offsets"

    init(player: MusaPlayer, catalog: TidalCatalog, settings: AppSettings) {
        self.player = player
        self.catalog = catalog
        self.settings = settings
        offsets = (UserDefaults.standard.dictionary(forKey: Self.offsetsKey) as? [String: Double]) ?? [:]
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(200))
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

    private func tick() {
        let current = player.current?.track.id
        if current != trackID { trackChanged(to: current) }

        guard let lyrics, lyrics.isSynced else {
            if currentIndex != nil { currentIndex = nil }
            clearLockScreen()
            return
        }
        let index = lyrics.lineIndex(at: player.elapsed + offset)
        if index != currentIndex { currentIndex = index }

        guard let index else {
            clearLockScreen()
            return
        }
        let text = Self.shown(lyrics.lines[index].text)
        switch settings.lockScreenLyrics {
        case .off:
            clearLockScreen()
        case .line:
            player.setLockScreenLyrics(nil)
            player.setLockScreenLine(text)
        case .artwork:
            player.setLockScreenLine(nil)
            let previous = index > 0 ? Self.shown(lyrics.lines[index - 1].text) : nil
            let next = lyrics.lines.indices.contains(index + 1) ? Self.shown(lyrics.lines[index + 1].text) : nil
            player.setLockScreenLyrics(LyricArtwork.Content(
                previous: previous, current: text, next: next, style: settings.lyricArtworkStyle
            ))
        }
    }

    /// An empty line is a pause in the singing.
    private static func shown(_ text: String) -> String {
        text.isEmpty ? "♪" : text
    }

    private func clearLockScreen() {
        player.setLockScreenLine(nil)
        player.setLockScreenLyrics(nil)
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
