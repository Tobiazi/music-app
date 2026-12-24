import Foundation
import Observation
import UIKit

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

    var isActive: Bool {
        switch self {
        case .queued, .downloading: true
        default: false
        }
    }

    var isFailed: Bool { if case .failed = self { true } else { false } }
}

/// One track's place in the queue, for the views that show it. Each has its
/// own, so a step in one download redraws that track's mark and nothing else.
@MainActor
@Observable
private final class DownloadMarkState {
    fileprivate(set) var status: DownloadStatus
    /// Kept apart from `status`, which changes with every step of the ring.
    fileprivate(set) var isActive: Bool

    init(_ status: DownloadStatus) {
        self.status = status
        isActive = status.isActive
    }
}

/// Saves tracks, albums and playlists for listening without a connection.
/// Two tracks download at a time. The files are in Application Support, so
/// iOS doesn't delete them to free space, and they're left out of backups.
@MainActor
@Observable
final class DownloadStore {
    private(set) var tracks: [String: DownloadedTrack] = [:] {
        didSet {
            newestFirst = nil
            bytesOfTracks = nil
        }
    }
    private(set) var collections: [DownloadedCollection] = []
    /// How many tracks wait or download, and how many failed.
    private(set) var activeCount = 0
    private(set) var failedCount = 0
    /// Tracks waiting or downloading, and tracks whose download failed. Not
    /// observed: views read the counts, or ask about one track. Change it only
    /// through `setActive`, which keeps those up to date.
    @ObservationIgnored private var active: [String: DownloadStatus] = [:]
    /// The states views asked for. Held for good: a view keeps only the
    /// observation, which ends when its object goes.
    @ObservationIgnored private var marks: [String: DownloadMarkState] = [:]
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

    nonisolated private static var indexURL: URL { folder.appending(path: "index.json") }

    fileprivate struct Index: Codable {
        var tracks: [String: DownloadedTrack]
        var collections: [DownloadedCollection]
        /// Tracks still to download, so the queue goes on after the app quits.
        /// Optional, since indexes from 0.6.3 and earlier don't have it.
        var pending: [PendingDownload]?
    }

    fileprivate struct PendingDownload: Codable {
        let track: Track
        let isSingle: Bool
    }

    /// Every track queued, running or failed, by its ID, with its place in
    /// the order they were asked for.
    @ObservationIgnored private var pending: [String: (place: Int, download: PendingDownload)] = [:]
    @ObservationIgnored private var nextPlace = 0

    init(auth: TidalAuth, settings: AppSettings, network: NetworkMonitor) {
        self.auth = auth
        self.settings = settings
        self.network = network
        let found = Self.early?.wait() ?? Self.readFolder()
        Self.early = nil
        apply(found.index)
        if waitsForUnlock {
            LockedFile.whenUnlocked { [weak self] in
                guard let self, self.waitsForUnlock else { return }
                self.apply(Self.readIndex(names: nil))
                self.pump()
            }
        }
        // Parts of downloads that stopped when the app quit. With the index
        // read, also tracks it doesn't have: their file was in place when the
        // app quit, but the index wasn't saved yet, or was saved before the
        // file was deleted. Each download gets a new name, so none of these is
        // in use, and they can go in the background.
        // An index kept aside may still name tracks, so then every track stays.
        let names = found.names ?? []
        let known = Set(tracks.values.map(\.fileName))
        let knowsAll = found.index.isRead && !names.contains { $0.hasPrefix("index.bad-") }
        let leftovers = names.filter {
            $0.hasSuffix(".part") || $0.hasPrefix(ImageStore.removedCoversPrefix) || (knowsAll && $0.hasSuffix(".mp4") && !known.contains($0))
        }
        Self.deleteInBackground(leftovers)
        // What waits to be saved is saved before iOS may stop the app.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveWaiting() }
        }
        if !queue.isEmpty {
            Task { [weak self] in self?.pump() }
        }
    }

    /// True while the index can't be read yet.
    @ObservationIgnored private var waitsForUnlock = false

    /// The index file as it was found.
    fileprivate enum StoredIndex {
        case missing, locked, unreadable
        /// Without the tracks whose file is gone.
        case read(Index)

        var isRead: Bool { if case .read = self { true } else { false } }
    }

    /// What the launch needs from the disk. `names` is what the folder holds,
    /// or nil when it couldn't be listed.
    struct FoundFolder {
        fileprivate let index: StoredIndex
        fileprivate let names: Set<String>?
    }

    /// The folder and the index, read while the rest of the launch goes on.
    private static var early: EarlyLoad<FoundFolder>?

    /// Starts reading the index. MusaApp calls it before it makes the store,
    /// which waits for the result.
    static func startLoading() {
        early = EarlyLoad { readFolder() }
    }

    nonisolated private static func readFolder() -> FoundFolder {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)).map(Set.init)
        return FoundFolder(index: readIndex(names: names), names: names)
    }

    nonisolated private static func readIndex(names: Set<String>?) -> StoredIndex {
        guard !LockedFile.isLocked(indexURL) else { return .locked }
        guard let data = try? Data(contentsOf: indexURL) else { return .missing }
        guard var index = try? JSONDecoder().decode(Index.self, from: data) else { return .unreadable }
        // A file deleted outside Musa drops out of the index. Without a list
        // of the folder each is asked about, or all of them would drop out.
        index.tracks = index.tracks.filter { entry in
            names.map { $0.contains(entry.value.fileName) }
                ?? FileManager.default.fileExists(atPath: folder.appending(path: entry.value.fileName).path)
        }
        return .read(index)
    }

    /// Takes in the saved index. What was asked for since the launch stays.
    private func apply(_ stored: StoredIndex) {
        waitsForUnlock = false
        switch stored {
        case .missing:
            break
        case .locked:
            waitsForUnlock = true
        case .unreadable:
            // Kept aside, or the next save would forget every download.
            PlayRecorder.setAside(Self.indexURL)
        case .read(let index):
            tracks = index.tracks.merging(tracks) { _, new in new }
            updateMarks()
            let known = Set(collections.map(\.id))
            collections += index.collections.filter { !known.contains($0.id) }
            for item in index.pending ?? [] where tracks[item.track.id] == nil {
                enqueue(item.track, isSingle: item.isSingle)
            }
        }
    }

    // MARK: - States

    /// The only place that changes `active`.
    private func setActive(_ trackID: String, _ status: DownloadStatus?) {
        let old = active[trackID]
        active[trackID] = status
        let wasActive = old?.isActive ?? false, isActive = status?.isActive ?? false
        if wasActive != isActive { activeCount += isActive ? 1 : -1 }
        let hadFailed = old?.isFailed ?? false, hasFailed = status?.isFailed ?? false
        if hadFailed != hasFailed { failedCount += hasFailed ? 1 : -1 }
        updateMark(trackID)
    }

    private func currentStatus(of trackID: String) -> DownloadStatus {
        // Past the observation, or the first view to ask about a track would
        // redraw with the next change to any track.
        if _tracks[trackID] != nil { return .downloaded }
        return active[trackID] ?? .none
    }

    private func mark(of trackID: String) -> DownloadMarkState {
        if let mark = marks[trackID] { return mark }
        let mark = DownloadMarkState(currentStatus(of: trackID))
        marks[trackID] = mark
        return mark
    }

    /// Call after a change to `tracks` or `active`. Only a new value is set,
    /// since setting any redraws the views that read it.
    private func updateMark(_ trackID: String) {
        guard let mark = marks[trackID] else { return }
        let status = currentStatus(of: trackID)
        if mark.status != status { mark.status = status }
        if mark.isActive != status.isActive { mark.isActive = status.isActive }
    }

    private func updateMarks() {
        for id in marks.keys { updateMark(id) }
    }

    // MARK: - Reading

    /// The file of a downloaded track, for the player.
    func fileURL(for trackID: String) -> URL? {
        guard let downloaded = tracks[trackID] else { return nil }
        let url = Self.folder.appending(path: downloaded.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func status(of trackID: String) -> DownloadStatus {
        mark(of: trackID).status
    }

    /// Queued or downloading. A view that reads only this doesn't redraw with
    /// every step of the download.
    func isActive(_ trackID: String) -> Bool {
        mark(of: trackID).isActive
    }

    /// Whether any of these tracks is queued or downloading. It follows the
    /// count, which changes whenever a track starts or stops being active, so
    /// a long playlist doesn't need a mark for each of its tracks.
    func isAnyActive(_ trackIDs: [String]) -> Bool {
        activeCount > 0 && trackIDs.contains { active[$0]?.isActive == true }
    }

    func collection(_ kind: DownloadedCollection.Kind, id: String) -> DownloadedCollection? {
        collections.first { $0.kind == kind && $0.itemID == id }
    }

    /// How many of a collection's tracks are on the phone.
    func progress(of collection: DownloadedCollection) -> (done: Int, total: Int) {
        (collection.trackIDs.filter { tracks[$0] != nil }.count, collection.trackIDs.count)
    }

    /// Worked out once after each change of `tracks`, which clears them.
    @ObservationIgnored private var newestFirst: [DownloadedTrack]?
    @ObservationIgnored private var bytesOfTracks: Int64?

    var totalBytes: Int64 {
        // Read also when the sum is kept, or its readers would miss the next change.
        let tracks = tracks
        if let bytesOfTracks { return bytesOfTracks }
        let sum = tracks.values.reduce(0) { $0 + $1.bytes }
        bytesOfTracks = sum
        return sum
    }

    /// Downloaded tracks, newest first.
    var downloadedTracks: [DownloadedTrack] {
        let tracks = tracks
        if let newestFirst { return newestFirst }
        let sorted = tracks.values.sorted { $0.downloadedAt > $1.downloadedAt }
        newestFirst = sorted
        return sorted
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
            let unwanted = dropped.filter { !stillWanted.contains($0) && !isWantedAlone($0) }
            cancel(unwanted)
            deleteFiles(of: unwanted)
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
            setActive(id, nil)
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
        if let waiting = pending[track.id] {
            if isSingle { pending[track.id] = (waiting.place, PendingDownload(track: track, isSingle: true)) }
        } else {
            pending[track.id] = (nextPlace, PendingDownload(track: track, isSingle: isSingle))
            nextPlace += 1
        }
        switch active[track.id] {
        case .queued?, .downloading?: return
        default: break
        }
        failedTracks[track.id] = nil
        setActive(track.id, .queued)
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
            setActive(next.track.id, .downloading(0))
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
            // A name of its own, so a file that is still to be deleted in the
            // background can't take a newer download of the track with it.
            let fileName = "\(track.id)-\(runID.uuidString).mp4"
            let partial = Self.folder.appending(path: "\(track.id)-\(runID.uuidString).part")
            let bytes = try await Self.saveSegments(
                of: stream.url, to: partial, onMobileData: settings.downloadsOnMobileData
            ) { [weak self] fraction in
                guard let self, self.tasks[track.id]?.runID == runID, self.active[track.id] != nil else { return }
                // In steps of 2 %, and never back: the steps aren't waited for.
                if case .downloading(let shown) = self.active[track.id], fraction - shown < 0.02 { return }
                self.setActive(track.id, .downloading(fraction))
            }
            await Self.saveCovers([track.coverURL(width: 160), track.coverURL(width: 640), track.coverURL(width: 1080)])
            guard isCurrent() else {
                // Cancelled or removed while it downloaded.
                try? FileManager.default.removeItem(at: partial)
                return
            }
            let destination = Self.folder.appending(path: fileName)
            do {
                try FileManager.default.moveItem(at: partial, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            tracks[track.id] = DownloadedTrack(
                track: track, fileName: fileName, bytes: bytes, formats: stream.formats,
                downloadedAt: Date(), isSingle: isSingle || singleRequests.contains(track.id),
                loudness: stream.loudness
            )
            setActive(track.id, nil)
            singleRequests.remove(track.id)
            pending[track.id] = nil
            // Every download is in the index, so a long queue writes it now
            // and then. Killed before that, Musa downloads the track again.
            save(within: activeCount == 0 ? .milliseconds(300) : .seconds(2))
            AppLog.note(.downloads, "Downloaded \(track.displayTitle), \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
            onTrackSaved?(track.id)
        } catch {
            guard isCurrent() else { return }
            if let code = (error as? URLError)?.code, Self.connectionErrors.contains(code) {
                // Waits with the rest of the queue and is tried again.
                setActive(track.id, .queued)
                queue.append((track, isSingle))
                waitsForConnection = true
                return
            }
            AppLog.error(.downloads, "\(track.displayTitle) didn't download: \(error.localizedDescription)")
            setActive(track.id, .failed(error.localizedDescription))
            failedTracks[track.id] = track
            // Tidal won't send this track in a form Musa can save, so it
            // isn't tried again at every launch. Try again still works.
            if case let DownloadError.message(text) = error, text.contains("DRM") || text.contains("preview") {
                pending[track.id] = nil
                save()
            }
        }
    }

    private static let connectionErrors: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
    ]

    /// How many segments of a track load at a time on a fast connection.
    nonisolated private static let segmentsAhead = 4

    /// Reads the HLS playlists and writes the header and the segments, in
    /// order, into one file at `partial`. Returns the file's size. Off the
    /// main thread, since a track is tens of megabytes.
    nonisolated private static func saveSegments(
        of master: URL, to partial: URL, onMobileData: Bool, progress: @escaping @MainActor @Sendable (Double) -> Void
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
            let urls = parts
            try await Self.inOrder(count: urls.count, window: Self.segmentsAhead) { index in
                try await Self.data(at: urls[index], onMobileData: onMobileData)
            } use: { index, data in
                try handle.write(contentsOf: data)
                written += Int64(data.count)
                let fraction = Double(index + 1) / Double(urls.count)
                // Not waited for, so a busy main thread doesn't hold the download.
                Task { @MainActor in progress(fraction) }
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        return written
    }

    /// Fetches `count` parts, at most `window` at a time, and hands them to
    /// `use` one by one in their order. At most `window` parts are in memory.
    /// The first error stops the others and is thrown once they have ended.
    ///
    /// Several at a time only save the wait for each answer. When a part takes
    /// longer than `quick`, the connection is what holds the download, and
    /// more requests would only take it from the track that plays. Then one
    /// loads at a time.
    nonisolated static func inOrder(
        count: Int, window: Int, quick: Duration = .milliseconds(500),
        fetch: @escaping @Sendable (Int) async throws -> Data, use: (Int, Data) throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: (index: Int, data: Data, took: Duration).self) { group in
            // Parts that came before the one in front of them.
            var early: [Int: Data] = [:]
            var started = 0, next = 0, limit = 1
            while next < count {
                while started < count, started - next < limit {
                    let index = started
                    group.addTask {
                        let start = ContinuousClock.now
                        let data = try await fetch(index)
                        return (index, data, ContinuousClock.now - start)
                    }
                    started += 1
                }
                guard let part = try await group.next() else { return }
                limit = part.took < quick ? window : 1
                early[part.index] = part.data
                while let ready = early.removeValue(forKey: next) {
                    try Task.checkCancellation()
                    try use(next, ready)
                    next += 1
                }
            }
        }
    }

    /// The covers that rows, Now Playing and the lock screen ask for.
    nonisolated private static func saveCovers(_ urls: [URL?]) async {
        await withTaskGroup(of: Void.self) { group in
            for url in Set(urls.compactMap { $0 }) {
                group.addTask { await ImageStore.save(url) }
            }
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
        cancel([trackID])
        deleteFiles(of: [trackID])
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
        let unwanted = Set(collection.trackIDs.filter { !stillWanted.contains($0) && !isWantedAlone($0) })
        cancel(unwanted)
        deleteFiles(of: unwanted)
        save()
        sweepCovers()
    }

    /// Deletes saved covers that no download uses anymore.
    private func sweepCovers() {
        // Downloads still under way have saved their covers already.
        let tracks = tracks.values.map(\.track) + pending.values.map(\.download.track)
        let covers = collections.compactMap(\.cover)
        // A second early, since a file's date may lag the clock a little.
        let started = Date().addingTimeInterval(-1)
        Self.files.async {
            var urls = Set<URL>()
            for track in tracks {
                for width in [160, 640, 1080] {
                    if let url = track.coverURL(width: width) { urls.insert(url) }
                }
            }
            for cover in covers {
                for width in [160, 320, 1080] {
                    if let url = cover.url(width: width) { urls.insert(url) }
                }
            }
            let wanted = Set(urls.map { ImageStore.localFile(for: $0).lastPathComponent })
            let files = (try? FileManager.default.contentsOfDirectory(
                at: ImageStore.coversFolder, includingPropertiesForKeys: [.contentModificationDateKey]
            )) ?? []
            for file in files where !wanted.contains(file.lastPathComponent) {
                // One saved since then belongs to a download asked for since
                // then. `ImageStore.save` also dates a file it finds in place.
                let saved = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let saved, saved >= started { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func removeAll() {
        stopQueue()
        deleteFiles(of: Set(tracks.keys))
        collections.removeAll()
        if let old = ImageStore.takeAwaySavedCovers() { Self.deleteInBackground([old]) }
        save()
    }

    /// Stops the queued and running downloads. Finished files stay.
    func cancelAll() {
        stopQueue()
        pausedReason = nil
        save()
    }

    /// Cancels every download and forgets what was asked for, in one go.
    private func stopQueue() {
        for running in tasks.values { running.task.cancel() }
        queue.removeAll()
        active.removeAll()
        activeCount = 0
        failedCount = 0
        failedTracks.removeAll()
        pending.removeAll()
        singleRequests.removeAll()
        updateMarks()
    }

    /// Downloaded or queued on its own, not only with an album or playlist.
    private func isWantedAlone(_ trackID: String) -> Bool {
        tracks[trackID]?.isSingle == true || singleRequests.contains(trackID)
    }

    private func cancel(_ trackIDs: Set<String>) {
        guard !trackIDs.isEmpty else { return }
        queue.removeAll { trackIDs.contains($0.track.id) }
        for id in trackIDs {
            tasks[id]?.task.cancel()
            setActive(id, nil)
            pending[id] = nil
            singleRequests.remove(id)
            // Or "Try again" would bring it back.
            failedTracks[id] = nil
        }
    }

    /// Takes the tracks out of the index now and deletes their files in the
    /// background.
    private func deleteFiles(of trackIDs: Set<String>) {
        var left = tracks
        let gone = trackIDs.compactMap { left.removeValue(forKey: $0) }
        guard !gone.isEmpty else { return }
        tracks = left
        for downloaded in gone { updateMark(downloaded.id) }
        Self.files.async {
            // Saved lyrics would otherwise outlive the track, and a track
            // saved without lyrics would never be asked about again.
            for downloaded in gone { LyricsDisk.remove(downloaded.id) }
        }
        Self.deleteInBackground(gone.map(\.fileName))
    }

    /// Deletes run one after another, off the main thread. A file's name is
    /// never used twice, so it doesn't matter when they run.
    nonisolated private static let files = DispatchQueue(label: "io.github.tobiazi.musa.download-files", qos: .utility)

    private static func deleteInBackground(_ names: some Collection<String>) {
        guard !names.isEmpty else { return }
        let urls = names.map { folder.appending(path: $0) }
        files.async {
            let left = urls.filter { (try? FileManager.default.removeItem(at: $0)) == nil }
            guard !left.isEmpty else { return }
            // A cover that is being saved can stop the delete of its folder.
            // What still stays goes at the next launch.
            files.asyncAfter(deadline: .now() + 0.2) {
                for url in left { try? FileManager.default.removeItem(at: url) }
            }
        }
    }

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// When the waiting save runs.
    @ObservationIgnored private var saveDue: ContinuousClock.Instant?

    /// Saves the index a moment after a change, so an album's worth of changes
    /// is written once, and off the main thread. A save that waits already
    /// takes later changes along, and isn't put off by them.
    private func save(within wait: Duration = .milliseconds(300)) {
        if waitsForUnlock { apply(Self.readIndex(names: nil)) }
        guard !waitsForUnlock else { return }
        let due = ContinuousClock.now + wait
        if let saveDue, saveDue <= due { return }
        saveTask?.cancel()
        saveDue = due
        saveTask = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.saveWaiting()
        }
    }

    /// Writes the index if a save waits.
    private func saveWaiting() {
        guard saveDue != nil else { return }
        saveTask?.cancel()
        saveDue = nil
        let tracks = tracks, collections = collections, pending = pending
        let url = Self.indexURL
        Self.writes.async {
            let waiting = pending.values.sorted { $0.place < $1.place }.map(\.download)
            let index = Index(tracks: tracks, collections: collections, pending: waiting)
            if let data = try? JSONEncoder().encode(index) { try? data.write(to: url, options: .atomic) }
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
