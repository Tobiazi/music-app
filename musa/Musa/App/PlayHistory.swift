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
    private static let limit = 500

    private static var file: URL {
        URL.applicationSupportDirectory
            .appending(path: "Musa", directoryHint: .isDirectory)
            .appending(path: "play-history.json")
    }

    init(events: PlaybackEventHub) {
        if let data = try? Data(contentsOf: Self.file),
           let stored = try? JSONDecoder().decode([PlayedTrack].self, from: data) {
            items = stored
        }
        let stream = events.stream()
        listenTask = Task { [weak self] in
            for await event in stream {
                guard case let .started(start) = event, start.stream != nil else { continue }
                self?.record(start)
            }
        }
    }

    private func record(_ start: PlaybackStart) {
        // Repeat once and replays of the same track a moment later count once.
        if let last = items.first, last.track.id == start.track.id,
           start.startedAt.timeIntervalSince(last.playedAt) < 30 {
            return
        }
        items.insert(PlayedTrack(id: start.playID, track: start.track, context: start.context, playedAt: start.startedAt), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        scheduleSave()
    }

    func clear() {
        items = []
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, let data = try? JSONEncoder().encode(self.items) else { return }
            let file = Self.file
            await Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }.value
        }
    }
}
