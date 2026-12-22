import Foundation
import Observation

/// One track that started playing.
struct PlayedTrack: Codable, Identifiable, Hashable {
    let id: UUID
    let track: Track
    let context: PlayContext
    let playedAt: Date
}

/// The tracks played on this phone, newest first, for the Recently played
/// page. Kept in Application Support, so it works offline and survives
/// clearing the cache. Older plays are in Stats.
@MainActor
@Observable
final class PlayHistory {
    private(set) var items: [PlayedTrack] = []

    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// True while the saved plays can't be read yet.
    @ObservationIgnored private var waitsForUnlock = false
    private static let limit = 500

    private static var file: URL {
        URL.applicationSupportDirectory
            .appending(path: "Musa", directoryHint: .isDirectory)
            .appending(path: "play-history.json")
    }

    init(events: PlaybackEventHub) {
        load()
        if waitsForUnlock {
            LockedFile.whenUnlocked { [weak self] in
                if self?.waitsForUnlock == true { self?.load() }
            }
        }
        let stream = events.stream()
        listenTask = Task { [weak self] in
            for await event in stream {
                guard case let .started(start) = event, start.stream != nil else { continue }
                self?.record(start)
            }
        }
    }

    /// Puts the saved plays under the ones of this launch.
    private func load() {
        waitsForUnlock = LockedFile.isLocked(Self.file)
        guard !waitsForUnlock, let data = try? Data(contentsOf: Self.file),
              let stored = try? JSONDecoder().decode([PlayedTrack].self, from: data) else { return }
        items = Array((items + stored).prefix(Self.limit))
    }

    private func record(_ start: PlaybackStart) {
        // Repeat once and replays of the same track a moment later count
        // once. The replay starts when the first play ends.
        if let last = items.first, last.track.id == start.track.id,
           start.startedAt.timeIntervalSince(last.playedAt) < last.track.duration + 30 {
            return
        }
        items.insert(PlayedTrack(id: start.playID, track: start.track, context: start.context, playedAt: start.startedAt), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        scheduleSave()
    }

    func clear() {
        items = []
        // At once: closing Musa a moment later would bring the history back.
        scheduleSave(after: 0)
    }

    private func scheduleSave(after seconds: Double = 2) {
        if waitsForUnlock { load() }
        guard !waitsForUnlock else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard let self, !Task.isCancelled, let data = try? JSONEncoder().encode(self.items) else { return }
            let file = Self.file
            await Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }.value
        }
    }
}
