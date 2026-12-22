import Foundation
import Observation

/// A track saved on the phone. The file is the stream's fragmented MP4: the
/// HLS header followed by every audio segment, which AVPlayer plays as is.
struct DownloadedTrack: Codable, Identifiable {
    let track: Track
    let fileName: String
    let bytes: Int64
    let formats: [String]
    let downloadedAt: Date
    /// Downloaded on its own, not only as part of an album or playlist.
    var isSingle: Bool
    /// Nil for tracks downloaded before Musa 0.8, which play without levelling.
    var loudness: Loudness? = nil

    var id: String { track.id }
}

/// A downloaded album or playlist and the tracks it had when downloaded.
struct DownloadedCollection: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case album, playlist
        /// All liked tracks, kept up to date when Liked tracks opens.
        case liked
    }

    let kind: Kind
    let itemID: String
    var name: String
    var cover: Artwork?
    var trackIDs: [String]
    let addedAt: Date
    /// Tracks the user took off the phone, which don't download again by
    /// themselves. Nil in older indexes.
    var removedIDs: [String]? = nil

    var id: String { "\(kind.rawValue)-\(itemID)" }
}

/// Where a track is in the download queue.
enum DownloadStatus: Equatable {
    case none
    case queued
    case downloading(Double)
    case downloaded
    case failed(String)
}

/// Saves tracks, albums and playlists for listening without a connection.
/// Two tracks download at a time. The files are in Application Support, so
/// iOS doesn't delete them to free space, and they're left out of backups.
@MainActor
@Observable
final class DownloadStore {
    private(set) var tracks: [String: DownloadedTrack] = [:]
    private(set) var collections: [DownloadedCollection] = []
    /// Tracks waiting or downloading, and tracks whose download failed.
    private(set) var active: [String: DownloadStatus] = [:]
    /// Why the queue waits, such as mobile data being off for downloads.
    private(set) var pausedReason: String?

    @ObservationIgnored private let auth: TidalAuth
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let network: NetworkMonitor
    @ObservationIgnored private var queue: [(track: Track, isSingle: Bool)] = []
    @ObservationIgnored private var running = 0
    /// The running download of each track. The run ID tells a cancelled run
    /// apart from a newer run of the same track.
    @ObservationIgnored private var tasks: [String: (runID: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// Called with a track's ID when its file is saved.
    @ObservationIgnored var onTrackSaved: ((String) -> Void)?

    private static let maxRunning = 2

    nonisolated static let folder: URL = {
        var folder = URL.applicationSupportDirectory.appending(path: "Musa/Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }()

    private static var indexURL: URL { folder.appending(path: "index.json") }

    private struct Index: Codable {
        var tracks: [String: DownloadedTrack]
        var collections: [DownloadedCollection]
        /// Tracks still to download, so the queue goes on after the app quits.
        /// Optional, since indexes from 0.6.3 and earlier don't have it.
        var pending: [PendingDownload]?
    }

    private struct PendingDownload: Codable {
        let track: Track
        let isSingle: Bool
    }

    /// Every track queued, running or failed, in the order they were asked for.
    @ObservationIgnored private var pending: [PendingDownload] = []

    init(auth: TidalAuth, settings: AppSettings, network: NetworkMonitor) {
        self.auth = auth
        self.settings = settings
        self.network = network
        loadIndex()
        if waitsForUnlock {
            LockedFile.whenUnlocked { [weak self] in
                guard let self, self.waitsForUnlock else { return }
                self.loadIndex()
                self.pump()
            }
        }
        // Parts of downloads that stopped when the app quit.
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "part" {
            try? FileManager.default.removeItem(at: file)
        }
        if !queue.isEmpty {
            Task { [weak self] in self?.pump() }
        }
    }

    /// True while the index can't be read yet.
    @ObservationIgnored private var waitsForUnlock = false

    /// Reads the saved index. What was asked for since the launch stays.
    private func loadIndex() {
        waitsForUnlock = LockedFile.isLocked(Self.indexURL)
        guard !waitsForUnlock, let data = try? Data(contentsOf: Self.indexURL) else { return }
        guard let index = try? JSONDecoder().decode(Index.self, from: data) else {
            // Kept aside, or the next save would forget every download.
            PlayRecorder.setAside(Self.indexURL)
            return
        }
        // A file deleted outside Musa drops out of the index.
        let stored = index.tracks.filter { FileManager.default.fileExists(atPath: Self.folder.appending(path: $0.value.fileName).path) }
        tracks = stored.merging(tracks) { _, new in new }
        let known = Set(collections.map(\.id))
        collections += index.collections.filter { !known.contains($0.id) }
        for item in index.pending ?? [] where tracks[item.track.id] == nil {
            enqueue(item.track, isSingle: item.isSingle)
        }
    }

    // MARK: - Reading

    /// The file of a downloaded track, for the player.
    func fileURL(for trackID: String) -> URL? {
        guard let downloaded = tracks[trackID] else { return nil }
        let url = Self.folder.appending(path: downloaded.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func status(of trackID: String) -> DownloadStatus {
        if tracks[trackID] != nil { return .downloaded }
        return active[trackID] ?? .none
    }

    func collection(_ kind: DownloadedCollection.Kind, id: String) -> DownloadedCollection? {
        collections.first { $0.kind == kind && $0.itemID == id }
    }

    /// How many of a collection's tracks are on the phone.
    func progress(of collection: DownloadedCollection) -> (done: Int, total: Int) {
        (collection.trackIDs.filter { tracks[$0] != nil }.count, collection.trackIDs.count)
    }

    var totalBytes: Int64 { tracks.values.reduce(0) { $0 + $1.bytes } }

    var activeCount: Int {
        active.values.filter { if case .failed = $0 { false } else { true } }.count
    }

    /// Downloaded tracks, newest first.
    var downloadedTracks: [DownloadedTrack] {
        tracks.values.sorted { $0.downloadedAt > $1.downloadedAt }
    }

    // MARK: - Downloading

    func download(_ tracks: [Track]) {
        for track in tracks {
            if self.tracks[track.id] != nil {
                self.tracks[track.id]?.isSingle = true
            } else {
                enqueue(track, isSingle: true)
            }
        }
        save()
        pump()
    }

    /// Downloads an album or a playlist. Downloading it again adds tracks
    /// that were added to it since. `keepsRemoved` is for updates that nobody
    /// asked for: tracks the user took off the phone stay off it.
    func download(
        _ kind: DownloadedCollection.Kind, id: String, name: String, cover: Artwork?, tracks: [Track],
        keepsRemoved: Bool = false
    ) {
        let playable = tracks.filter(\.isStreamable)
        // A track Tidal no longer streams stays while it's on the phone:
        // its file still plays.
        let ids = tracks.filter { $0.isStreamable || self.tracks[$0.id] != nil }.map(\.id)
        if let index = collections.firstIndex(where: { $0.kind == kind && $0.itemID == id }) {
            let dropped = Set(collections[index].trackIDs).subtracting(ids)
            collections[index].trackIDs = ids
            collections[index].name = name
            if let cover { collections[index].cover = cover }
            if !keepsRemoved { collections[index].removedIDs = nil }
            // Tracks taken out of a playlist leave the phone too, unless
            // something else still wants them.
            let stillWanted = Set(collections.flatMap(\.trackIDs))
            for trackID in dropped where !stillWanted.contains(trackID) && !isWantedAlone(trackID) {
                cancel(trackID)
                deleteFile(of: trackID)
            }
            if !dropped.isEmpty { sweepCovers() }
        } else {
            collections.insert(DownloadedCollection(kind: kind, itemID: id, name: name, cover: cover, trackIDs: ids, addedAt: Date()), at: 0)
        }
        Task { await Self.saveCovers([cover?.url(width: 160), cover?.url(width: 320), cover?.url(width: 1080)]) }
        for track in playable where self.tracks[track.id] == nil {
            enqueue(track, isSingle: false)
        }
        save()
        pump()
    }

    /// Tries the failed downloads again.
    func retryFailed() {
        let failed = failedTracks
        failedTracks.removeAll()
        for (id, track) in failed {
            active[id] = nil
            enqueue(track, isSingle: singleRequests.contains(id))
        }
        save()
        pump()
    }

    @ObservationIgnored private var failedTracks: [String: Track] = [:]
    /// Tracks asked for on their own while queued with an album or playlist.
    @ObservationIgnored private var singleRequests: Set<String> = []

    private func enqueue(_ track: Track, isSingle: Bool) {
        if isSingle { singleRequests.insert(track.id) }
        // Also for one already on its way with an album, so it stays wanted
        // on its own after a restart.
        if let index = pending.firstIndex(where: { $0.track.id == track.id }) {
            if isSingle { pending[index] = PendingDownload(track: track, isSingle: true) }
        } else {
            pending.append(PendingDownload(track: track, isSingle: isSingle))
        }
        switch active[track.id] {
        case .queued?, .downloading?: return
        default: break
        }
        failedTracks[track.id] = nil
        active[track.id] = .queued
        queue.append((track, isSingle))
    }

    /// Starts queued downloads while fewer than two run.
    private func pump() {
        // The first network update hasn't come yet, so this could be mobile data.
        if network.pathChanges == 0 {
            scheduleRetry(after: 1)
            return
        }
        if !settings.downloadsOnMobileData, network.usesCellularQuality, network.kind != .offline {
            pausedReason = queue.isEmpty ? nil : "Waiting for Wi-Fi. Downloads on mobile data are off in Settings, Playback."
            scheduleRetry()
            return
        }
        if network.kind == .offline {
            pausedReason = queue.isEmpty ? nil : "Waiting for a connection."
            scheduleRetry()
            return
        }
        if waitsForConnection {
            pausedReason = queue.isEmpty ? nil : "Waiting for a connection."
            scheduleRetry()
            return
        }
        pausedReason = nil
        while running < Self.maxRunning, !queue.isEmpty {
            let next = queue.removeFirst()
            guard active[next.track.id] == .queued else { continue }
            running += 1
            active[next.track.id] = .downloading(0)
            let runID = UUID()
            tasks[next.track.id] = (runID, Task { [weak self] in
                await self?.run(next.track, isSingle: next.isSingle, runID: runID)
            })
        }
    }

    /// Set when a download lost its connection while iOS still reports one.
    /// The queue waits, or every track in it would fail one after another.
    @ObservationIgnored private var waitsForConnection = false

    private func scheduleRetry(after seconds: Double = 15) {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self else { return }
            self.retryTask = nil
            self.waitsForConnection = false
            if !self.queue.isEmpty { self.pump() }
        }
    }

    private func run(_ track: Track, isSingle: Bool, runID: UUID) async {
        defer {
            running -= 1
            if tasks[track.id]?.runID == runID { tasks[track.id] = nil }
            pump()
        }
        /// False once this run was cancelled, also when a newer run of the track started.
        func isCurrent() -> Bool {
            !Task.isCancelled && tasks[track.id]?.runID == runID && active[track.id] != nil
        }
        do {
            let token = try await auth.validAccessToken()
            let stream = try await TidalAPI.stream(id: track.id, quality: settings.downloadQuality, token: token, usage: "DOWNLOAD")
            guard !stream.hasDRM else { throw DownloadError.message("Tidal sent this track with DRM, which Musa can't save.") }
            guard stream.presentation == "FULL" else { throw DownloadError.message("Tidal sent only a preview of this track.") }
            let fileName = "\(track.id).mp4"
            let partial = Self.folder.appending(path: "\(track.id)-\(runID.uuidString).part")
            let bytes = try await Self.saveSegments(
                of: stream.url, to: partial, onMobileData: settings.downloadsOnMobileData
            ) { [weak self] fraction in
                guard let self, self.tasks[track.id]?.runID == runID, self.active[track.id] != nil else { return }
                // In steps of 2 %: each change redraws every view that shows downloads.
                if case .downloading(let shown) = self.active[track.id], fraction - shown < 0.02 { return }
                self.active[track.id] = .downloading(fraction)
            }
            await Self.saveCovers([track.coverURL(width: 160), track.coverURL(width: 640), track.coverURL(width: 1080)])
            guard isCurrent() else {
                // Cancelled or removed while it downloaded.
                try? FileManager.default.removeItem(at: partial)
                return
            }
            let destination = Self.folder.appending(path: fileName)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: partial, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            active[track.id] = nil
            tracks[track.id] = DownloadedTrack(
                track: track, fileName: fileName, bytes: bytes, formats: stream.formats,
                downloadedAt: Date(), isSingle: isSingle || singleRequests.contains(track.id),
                loudness: stream.loudness
            )
            singleRequests.remove(track.id)
            pending.removeAll { $0.track.id == track.id }
            save()
            AppLog.note(.downloads, "Downloaded \(track.displayTitle), \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
            onTrackSaved?(track.id)
        } catch {
            guard isCurrent() else { return }
            if let code = (error as? URLError)?.code, Self.connectionErrors.contains(code) {
                // Waits with the rest of the queue and is tried again.
                active[track.id] = .queued
                queue.append((track, isSingle))
                waitsForConnection = true
                return
            }
            AppLog.error(.downloads, "\(track.displayTitle) didn't download: \(error.localizedDescription)")
            active[track.id] = .failed(error.localizedDescription)
            failedTracks[track.id] = track
            // Tidal won't send this track in a form Musa can save, so it
            // isn't tried again at every launch. Try again still works.
            if case let DownloadError.message(text) = error, text.contains("DRM") || text.contains("preview") {
                pending.removeAll { $0.track.id == track.id }
                save()
            }
        }
    }

    private static let connectionErrors: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
    ]

    /// Reads the HLS playlists and writes the header and the segments, in
    /// order, into one file at `partial`. Returns the file's size. Off the
    /// main thread, since a track is tens of megabytes.
    nonisolated private static func saveSegments(
        of master: URL, to partial: URL, onMobileData: Bool, progress: @escaping @MainActor (Double) -> Void
    ) async throws -> Int64 {
        let masterText = try await Self.text(at: master, onMobileData: onMobileData)
        guard let mediaURL = Self.uris(in: masterText, relativeTo: master).first else {
            throw DownloadError.message("The stream has no media playlist.")
        }
        let mediaText = try await Self.text(at: mediaURL, onMobileData: onMobileData)
        var parts: [URL] = []
        if let range = mediaText.range(of: #"#EXT-X-MAP:URI="([^"]+)""#, options: .regularExpression) {
            let tag = String(mediaText[range])
            if let start = tag.firstIndex(of: "\""), let end = tag.lastIndex(of: "\""), start < end,
               let url = URL(string: String(tag[tag.index(after: start)..<end]), relativeTo: mediaURL)?.absoluteURL {
                parts.append(url)
            }
        }
        parts += Self.uris(in: mediaText, relativeTo: mediaURL)
        guard parts.count > 1 else { throw DownloadError.message("The stream has no segments.") }

        try? FileManager.default.removeItem(at: partial)
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partial)
        var written: Int64 = 0
        do {
            for (index, part) in parts.enumerated() {
                try Task.checkCancellation()
                let data = try await Self.data(at: part, onMobileData: onMobileData)
                try handle.write(contentsOf: data)
                written += Int64(data.count)
                await progress(Double(index + 1) / Double(parts.count))
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        return written
    }

    /// The covers that rows, Now Playing and the lock screen ask for.
    nonisolated private static func saveCovers(_ urls: [URL?]) async {
        for url in Set(urls.compactMap { $0 }) {
            await ImageStore.save(url)
        }
    }

    nonisolated private static func uris(in playlist: String, relativeTo base: URL) -> [URL] {
        playlist.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .compactMap { URL(string: $0, relativeTo: base)?.absoluteURL }
    }

    nonisolated private static func text(at url: URL, onMobileData: Bool) async throws -> String {
        String(decoding: try await data(at: url, onMobileData: onMobileData), as: UTF8.self)
    }

    /// Fetches with up to three tries, since a long download meets the odd network hiccup.
    /// A download that started on Wi-Fi doesn't go on over mobile data when
    /// that is off.
    nonisolated private static func data(at url: URL, onMobileData: Bool) async throws -> Data {
        var attempt = 0
        while true {
            attempt += 1
            do {
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                request.httpMethod = "GET"
                request.allowsCellularAccess = onMobileData
                request.allowsExpensiveNetworkAccess = onMobileData
                let (data, response) = try await URLSession.uncached.loggedData(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else { throw DownloadError.message("The server answered \(status).") }
                return data
            } catch {
                if attempt >= 3 || error is CancellationError { throw error }
                try await Task.sleep(for: .seconds(Double(attempt)))
            }
        }
    }

    // MARK: - Removing

    /// Removes a track's download, also from the albums and playlists it came with.
    func remove(trackID: String) {
        cancel(trackID)
        deleteFile(of: trackID)
        for index in collections.indices {
            guard collections[index].trackIDs.contains(trackID) else { continue }
            collections[index].trackIDs.removeAll { $0 == trackID }
            collections[index].removedIDs = (collections[index].removedIDs ?? []) + [trackID]
        }
        collections.removeAll { $0.trackIDs.isEmpty }
        save()
        sweepCovers()
    }

    /// Removes an album or playlist. Its tracks stay when they were also
    /// downloaded on their own or with another collection.
    func remove(collectionID: String) {
        guard let collection = collections.first(where: { $0.id == collectionID }) else { return }
        collections.removeAll { $0.id == collectionID }
        let stillWanted = Set(collections.flatMap(\.trackIDs))
        for id in collection.trackIDs where !stillWanted.contains(id) && !isWantedAlone(id) {
            cancel(id)
            deleteFile(of: id)
        }
        save()
        sweepCovers()
    }

    /// Deletes saved covers that no download uses anymore.
    private func sweepCovers() {
        var wanted = Set<String>()
        // Downloads still under way have saved their covers already.
        for track in tracks.values.map(\.track) + pending.map(\.track) {
            for width in [160, 640, 1080] {
                if let url = track.coverURL(width: width) { wanted.insert(ImageStore.localFile(for: url).lastPathComponent) }
            }
        }
        for collection in collections {
            for width in [160, 320, 1080] {
                if let url = collection.cover?.url(width: width) { wanted.insert(ImageStore.localFile(for: url).lastPathComponent) }
            }
        }
        Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: ImageStore.coversFolder, includingPropertiesForKeys: nil)) ?? []
            for file in files where !wanted.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func removeAll() {
        for id in Array(tasks.keys) { cancel(id) }
        queue.removeAll()
        active.removeAll()
        failedTracks.removeAll()
        pending.removeAll()
        singleRequests.removeAll()
        for id in Array(tracks.keys) { deleteFile(of: id) }
        collections.removeAll()
        ImageStore.removeSavedCovers()
        save()
    }

    /// Stops the queued and running downloads. Finished files stay.
    func cancelAll() {
        for id in Array(active.keys) { cancel(id) }
        queue.removeAll()
        failedTracks.removeAll()
        pending.removeAll()
        singleRequests.removeAll()
        pausedReason = nil
        save()
    }

    /// Downloaded or queued on its own, not only with an album or playlist.
    private func isWantedAlone(_ trackID: String) -> Bool {
        tracks[trackID]?.isSingle == true || singleRequests.contains(trackID)
    }

    private func cancel(_ trackID: String) {
        tasks[trackID]?.task.cancel()
        active[trackID] = nil
        queue.removeAll { $0.track.id == trackID }
        pending.removeAll { $0.track.id == trackID }
        singleRequests.remove(trackID)
        // Or "Try again" would bring it back.
        failedTracks[trackID] = nil
    }

    private func deleteFile(of trackID: String) {
        if let downloaded = tracks.removeValue(forKey: trackID) {
            try? FileManager.default.removeItem(at: Self.folder.appending(path: downloaded.fileName))
            // Saved lyrics would otherwise outlive the track, and a track
            // saved without lyrics would never be asked about again.
            LyricsDisk.remove(trackID)
        }
    }

    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// Saves the index a moment after the last change, so an album's worth
    /// of changes is written once, and off the main thread.
    private func save() {
        if waitsForUnlock { loadIndex() }
        guard !waitsForUnlock else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            let index = Index(tracks: self.tracks, collections: self.collections, pending: self.pending)
            let url = Self.indexURL
            Self.writes.async {
                if let data = try? JSONEncoder().encode(index) { try? data.write(to: url, options: .atomic) }
            }
        }
    }

    /// Writes run one after another, so an older index can't land last.
    private static let writes = DispatchQueue(label: "io.github.tobiazi.musa.downloads", qos: .utility)
}

enum DownloadError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case let .message(text): text
        }
    }
}
