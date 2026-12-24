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
    /// False while the saved plays are being read.
    private(set) var isLoaded = false

    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Set when the history is cleared before the saved plays are in, so
    /// they don't come back.
    @ObservationIgnored private var dropsSaved = false
    /// Set when there was something to save before the saved plays were in.
    @ObservationIgnored private var savesOnceLoaded = false
    @ObservationIgnored private let file: URL
    private static let limit = 500

    nonisolated static var savedFile: URL {
        URL.applicationSupportDirectory
            .appending(path: "Musa", directoryHint: .isDirectory)
            .appending(path: "play-history.json")
    }

    init(events: PlaybackEventHub, file: URL = PlayHistory.savedFile) {
        self.file = file
        // Made before the load starts, so it keeps the plays that start
        // meanwhile. They are handled after the load: a replay of the last
        // saved track must find it in the list.
        let stream = events.stream()
        listenTask = Task { [weak self] in
            await self?.load()
            for await event in stream {
                guard case let .started(start) = event, start.stream != nil else { continue }
                self?.record(start)
            }
        }
    }

    /// Puts the saved plays under the ones of this launch, once.
    private func load() async {
        guard !isLoaded else { return }
        if let loadTask { return await loadTask.value }
        let task = Task { await readSaved() }
        loadTask = task
        await task.value
        loadTask = nil
    }

    private func readSaved() async {
        let file = file
        // Nil when the file can't be opened yet.
        let saved = await Task.detached(priority: .userInitiated) { () -> [PlayedTrack]? in
            if LockedFile.isLocked(file) { return nil }
            guard let data = try? Data(contentsOf: file) else { return [] }
            return (try? JSONDecoder().decode([PlayedTrack].self, from: data)) ?? []
        }.value
        guard let saved else {
            LockedFile.whenUnlocked { [weak self] in
                Task { await self?.load() }
            }
            return
        }
        if !dropsSaved, !saved.isEmpty { items = Array((items + saved).prefix(Self.limit)) }
        isLoaded = true
        if savesOnceLoaded { scheduleSave() }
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
        if !isLoaded {
            dropsSaved = true
            savesOnceLoaded = true
        }
        // At once: closing Musa a moment later would bring the history back.
        saveTask?.cancel()
        write()
    }

    private func scheduleSave() {
        guard isLoaded else {
            // A write now would replace plays that haven't been read. The
            // phone may be unlocked by now, so they are read again.
            savesOnceLoaded = true
            Task { await load() }
            return
        }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.write()
        }
    }

    /// Writes run one after another, off the main thread.
    private static let writes = DispatchQueue(label: "io.github.tobiazi.musa.history", qos: .utility)

    private func write() {
        let snapshot = items
        let file = file
        Self.writes.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
}
