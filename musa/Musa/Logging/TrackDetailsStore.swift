import Foundation
import Observation

/// Genres, moods, tempo, key and the like of tracks, looked up on Tidal when
/// a track starts playing or is downloaded. A play takes its track's details
/// from here. They're kept only while something needs them: a play not yet
/// sent to musa-stats, the track playing now, or a download, so offline
/// plays of downloads have them too. After an upload the rest are deleted,
/// so this isn't part of the cache that Settings clears.
@MainActor
@Observable
final class TrackDetailsStore {
    private(set) var details: [String: TrackDetails] = [:]

    @ObservationIgnored private let catalog: TidalCatalog
    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// True while the saved details can't be read yet.
    @ObservationIgnored private var waitsForUnlock = false

    nonisolated static let fileURL: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "Musa", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "track-details.json")
    }()

    /// The details file as it was found.
    enum Saved {
        case missing, locked, unreadable
        case read([String: TrackDetails])
    }

    /// Reads the saved details on another thread while the rest of the launch goes on.
    static func startLoading() -> EarlyLoad<Saved> { EarlyLoad { TrackDetailsStore.readSaved() } }

    nonisolated private static func readSaved() -> Saved {
        guard !LockedFile.isLocked(fileURL) else { return .locked }
        guard let data = try? Data(contentsOf: fileURL) else { return .missing }
        guard let stored = try? JSONDecoder().decode([String: TrackDetails].self, from: data) else { return .unreadable }
        return .read(stored)
    }

    init(catalog: TidalCatalog, downloads: DownloadStore, early: EarlyLoad<Saved>? = nil) {
        self.catalog = catalog
        self.downloads = downloads
        apply(early?.wait() ?? Self.readSaved())
        if waitsForUnlock { LockedFile.whenUnlocked { [weak self] in self?.load() } }
    }

    private func load() { apply(Self.readSaved()) }

    /// Takes in what was saved. Details looked up since the launch stay.
    private func apply(_ saved: Saved) {
        waitsForUnlock = false
        switch saved {
        case .missing: break
        case .locked: waitsForUnlock = true
        case .unreadable: PlayRecorder.setAside(Self.fileURL)
        case let .read(stored): details = stored.merging(details) { _, new in new }
        }
    }

    func cached(_ trackID: String) -> TrackDetails? { details[trackID] }

    /// Starts looking up tracks that have no details yet, without waiting.
    func prefetch(_ trackIDs: [String]) {
        let missing = trackIDs.filter { details[$0] == nil && !inFlight.contains($0) }
        guard !missing.isEmpty else { return }
        Task { _ = try? await self.lookUp(missing) }
    }

    /// The details of the tracks, looking up the ones not known yet, 20 per
    /// Tidal request. Throws when Tidal can't be reached; tracks already
    /// known still come back from the next call.
    func lookUp(_ trackIDs: [String]) async throws -> [TrackDetails] {
        var missing: [String] = []
        for id in trackIDs where details[id] == nil && !inFlight.contains(id) && !missing.contains(id) {
            missing.append(id)
        }
        inFlight.formUnion(missing)
        defer { inFlight.subtract(missing) }
        for start in stride(from: 0, to: missing.count, by: 20) {
            let chunk = Array(missing[start..<min(start + 20, missing.count)])
            for found in try await catalog.trackDetails(ids: chunk) {
                details[found.id] = found
            }
            scheduleSave()
        }
        return trackIDs.compactMap { details[$0] }
    }

    /// Deletes the details that nothing needs any more: those of tracks not in
    /// `trackIDs` and not downloaded. The recorder calls it after an upload,
    /// since the plays it sent carried their details to musa-stats.
    func prune(keeping trackIDs: Set<String>) {
        let keep = trackIDs.union(downloads.tracks.keys)
        let kept = details.filter { keep.contains($0.key) }
        guard kept.count != details.count else { return }
        details = kept
        scheduleSave()
    }

    /// Writes the file a moment after the last change, so a long lookup
    /// doesn't write it 20 tracks at a time.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            if waitsForUnlock { load() }
            guard !waitsForUnlock else { return }
            let snapshot = details
            // Off the main thread: every download's details are in the file.
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snapshot) {
                    try? data.write(to: Self.fileURL, options: .atomic)
                }
            }.value
        }
    }
}
