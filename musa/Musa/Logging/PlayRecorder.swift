import Foundation
import Observation

/// One play in the upload format of musa-stats (see musa-stats/API.md).
struct PlayUpload: Codable, Identifiable {
    struct Context: Codable {
        let type: String
        let id: String?
        let name: String?
    }

    struct Event: Codable {
        let t: Double
        let type: String
        var to: Double?
    }

    struct AlbumSnapshot: Codable {
        let id: String
        let title: String
        let image: String?
        var releaseDate: String? = nil
    }

    struct ArtistSnapshot: Codable {
        let id: String
        let name: String
    }

    /// Track metadata with Tidal's v2 attribute names.
    struct TrackSnapshot: Codable {
        let id: String
        let title: String
        let version: String?
        let isrc: String?
        let durationMs: Int
        let explicit: Bool
        let trackNumber: Int?
        let volumeNumber: Int?
        let mediaTags: [String]
        var album: AlbumSnapshot?
        let artists: [ArtistSnapshot]
        // Looked up on Tidal just before the upload. Nil when the lookup
        // didn't happen, so musa-stats keeps what it has.
        var genres: [String]? = nil
        var toneTags: [String]? = nil
        var bpm: Double? = nil
        var key: String? = nil
        var keyScale: String? = nil
        var popularity: Double? = nil
        /// complete, no_genres or not_found, from `TrackDetails.Status`.
        var detailsStatus: String? = nil

        enum CodingKeys: String, CodingKey {
            case id, title, version, isrc, explicit, trackNumber, volumeNumber, mediaTags, album, artists
            case genres, toneTags, bpm, key, keyScale, popularity, detailsStatus
            case durationMs = "duration_ms"
        }

        /// Takes the details looked up on Tidal. Sent genres, even an empty
        /// list, tell musa-stats that the track was looked up.
        mutating func apply(_ details: TrackDetails) {
            genres = details.genres
            toneTags = details.toneTags
            bpm = details.bpm
            key = details.key
            keyScale = details.keyScale
            popularity = details.popularity
            detailsStatus = details.status.rawValue
            if let releaseDate = details.album?.releaseDate {
                album?.releaseDate = releaseDate
            }
        }
    }

    let id: String
    let startedAt: Double
    let endedAt: Double
    let msPlayed: Int
    let durationMs: Int
    let trackID: String
    let isrc: String?
    let endReason: String
    let source: String
    let device: String
    let quality: String?
    let startPositionMs: Int
    let pausedMs: Int
    let shuffle: Bool
    let repeatMode: String
    let outputRoute: String
    let network: String
    var reportedToTidal: Bool
    let context: Context
    let events: [Event]
    var track: TrackSnapshot

    enum CodingKeys: String, CodingKey {
        case id, source, device, quality, shuffle, network, context, events, track, isrc
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case msPlayed = "ms_played"
        case durationMs = "duration_ms"
        case trackID = "track_id"
        case endReason = "end_reason"
        case startPositionMs = "start_position_ms"
        case pausedMs = "paused_ms"
        case repeatMode = "repeat_mode"
        case outputRoute = "output_route"
        case reportedToTidal = "reported_to_tidal"
    }
}

/// Turns the player's events into plays, keeps them in a file on the phone
/// and uploads them to musa-stats in batches. Playback never waits for it.
@MainActor
@Observable
final class PlayRecorder {
    private(set) var pendingCount = 0
    private(set) var isUploading = false
    private(set) var lastResult: String? {
        didSet { if let lastResult, lastResult != oldValue { AppLog.note(.stats, lastResult) } }
    }
    private(set) var lastUpload: Date?
    /// When the stats were last reset, so Stats doesn't keep the old numbers.
    private(set) var lastReset: Date?
    /// What the last run of `sendTrackDetails` did, for Settings.
    private(set) var detailsResult: String? {
        didSet { if let detailsResult, detailsResult != oldValue { AppLog.note(.stats, detailsResult) } }
    }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let connection: StatsConnection
    @ObservationIgnored private let details: TrackDetailsStore
    @ObservationIgnored private var isSendingDetails = false
    /// When the server at these addresses last said that no track misses its
    /// details. Nil once more plays were sent.
    @ObservationIgnored private var nothingMissing: (at: Date, addresses: String)?
    /// When sending last failed, such as away from home. Plays ending soon
    /// after don't try again; the five-minute retry does.
    @ObservationIgnored private var failedAt: Date?
    @ObservationIgnored private var pending: [PlayUpload] = []
    @ObservationIgnored private var open: [UUID: OpenPlay] = [:]
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var timerTask: Task<Void, Never>?

    private struct OpenPlay {
        let start: PlaybackStart
        var events: [PlayUpload.Event] = []
    }

    static let fileURL: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "Musa", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "pending-plays.json")
    }()

    /// Open plays as of their last checkpoint, by id.
    static var openFileURL: URL { fileURL.deletingLastPathComponent().appending(path: "open-plays.json") }
    @ObservationIgnored private var checkpoints: [String: PlayUpload] = [:]

    /// Renames a file that couldn't be read, so the next save doesn't
    /// overwrite what is in it.
    static func setAside(_ url: URL) {
        let stamp = Int(Date().timeIntervalSince1970)
        let aside = url.deletingPathExtension().appendingPathExtension("bad-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        AppLog.error(.stats, "\(url.lastPathComponent) couldn't be read and was kept as \(aside.lastPathComponent)")
    }

    /// On the same queue as `save`, so a play that ended is in the waiting
    /// file before it leaves this one.
    private func saveCheckpoints() {
        guard !waitsForUnlock else { return }
        let snapshot = checkpoints
        Self.writes.async {
            if snapshot.isEmpty {
                try? FileManager.default.removeItem(at: Self.openFileURL)
            } else if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: Self.openFileURL, options: .atomic)
            }
        }
    }

    /// True while the files with waiting plays can't be read yet.
    @ObservationIgnored private var waitsForUnlock = false

    /// Reads the plays of earlier launches and puts them before the ones of
    /// this launch.
    private func loadStored() {
        waitsForUnlock = LockedFile.isLocked(Self.fileURL) || LockedFile.isLocked(Self.openFileURL)
        guard !waitsForUnlock else { return }
        var stored: [PlayUpload] = []
        if let data = try? Data(contentsOf: Self.fileURL) {
            if let decoded = try? JSONDecoder().decode([PlayUpload].self, from: data) {
                stored = decoded
            } else {
                Self.setAside(Self.fileURL)
            }
        }
        // Plays still open when Musa was last closed count up to their last
        // checkpoint. The server keeps one copy per id.
        if let data = try? Data(contentsOf: Self.openFileURL),
           let unfinished = try? JSONDecoder().decode([String: PlayUpload].self, from: data) {
            let known = Set(stored.map(\.id))
            stored += unfinished.values.filter { !known.contains($0.id) }.sorted { $0.startedAt < $1.startedAt }
        }
        pending = stored + pending
        pendingCount = pending.count
        if !pending.isEmpty { save() }
        // After the write above. Removes the file when nothing is open.
        saveCheckpoints()
    }

    init(events: PlaybackEventHub, settings: AppSettings, connection: StatsConnection, details: TrackDetailsStore) {
        self.settings = settings
        self.connection = connection
        self.details = details
        loadStored()
        if waitsForUnlock {
            LockedFile.whenUnlocked { [weak self] in
                if self?.waitsForUnlock == true { self?.loadStored() }
            }
        }
        let stream = events.stream()
        listenTask = Task { [weak self] in
            for await event in stream {
                self?.handle(event)
            }
        }
        // Retries every 5 minutes while plays wait, for example after a trip away from home.
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                if let self, self.pendingCount > 0 { await self.upload() }
            }
        }
    }

    private func handle(_ event: PlaybackEvent) {
        switch event {
        case let .started(start):
            open[start.playID] = OpenPlay(start: start)
            // Ready by the time the play ends, so the play carries them.
            details.prefetch([start.track.id])
        case let .paused(id, position, _):
            open[id]?.events.append(.init(t: position, type: "pause"))
        case let .resumed(id, position, _):
            open[id]?.events.append(.init(t: position, type: "play"))
        case let .seeked(id, from, to, _, _):
            open[id]?.events.append(.init(t: from, type: "seek", to: to))
        case .bufferingStarted, .bufferingEnded:
            break
        case let .checkpoint(end):
            guard let play = open[end.playID], end.firstAudioAt != nil else { return }
            var upload = makeUpload(play, end)
            if let found = details.cached(upload.trackID) { upload.track.apply(found) }
            // Tidal hears of a play only when it ends.
            upload.reportedToTidal = false
            checkpoints[upload.id] = upload
            saveCheckpoints()
        case let .ended(end):
            // After the play is in the waiting file, so a crash leaves it in
            // one of the two.
            defer { if checkpoints.removeValue(forKey: end.playID.uuidString) != nil { saveCheckpoints() } }
            guard let play = open.removeValue(forKey: end.playID) else { return }
            // A track that never made a sound, such as one skipped while loading, isn't a play.
            guard end.firstAudioAt != nil else { return }
            var upload = makeUpload(play, end)
            if let found = details.cached(upload.trackID) { upload.track.apply(found) }
            pending.append(upload)
            save()
            scheduleFlush()
        }
    }

    private func makeUpload(_ play: OpenPlay, _ end: PlaybackEnd) -> PlayUpload {
        let start = play.start
        let track = start.track
        return PlayUpload(
            id: start.playID.uuidString,
            // When sound first came, not when the track loaded: a track
            // loaded paused at night and played in the morning counts then.
            startedAt: (end.firstAudioAt ?? start.startedAt).timeIntervalSince1970,
            endedAt: end.endedAt.timeIntervalSince1970,
            msPlayed: max(0, Int((end.listenedSeconds * 1000).rounded())),
            durationMs: Int((track.duration * 1000).rounded()),
            trackID: track.id,
            isrc: track.isrc,
            endReason: end.reason.rawValue,
            source: "ios",
            device: Self.deviceName,
            quality: start.stream.map { Self.quality(for: $0.formats) },
            startPositionMs: Int((start.startPosition * 1000).rounded()),
            pausedMs: max(0, Int((end.pausedSeconds * 1000).rounded())),
            shuffle: start.shuffle,
            repeatMode: start.repeatMode.rawValue,
            outputRoute: start.outputRoute.name,
            network: start.network == .wifi || start.network == .cellular ? start.network.rawValue : (start.network == .offline ? "offline" : "other"),
            // The same test TidalPlayReporter makes when the play ends.
            reportedToTidal: start.stream != nil && end.firstAudioAt != nil && settings.shouldReport(end.track),
            context: .init(type: start.context.kind.rawValue, id: start.context.id, name: start.context.name),
            events: play.events,
            track: .init(
                id: track.id,
                title: track.title,
                version: track.version,
                isrc: track.isrc,
                durationMs: Int((track.duration * 1000).rounded()),
                explicit: track.explicit,
                trackNumber: track.trackNumber,
                volumeNumber: track.volumeNumber,
                mediaTags: track.mediaTags,
                album: track.album.map { .init(id: $0.id, title: $0.title, image: $0.cover?.url(width: 640)?.absoluteString) },
                artists: track.artists.map { .init(id: $0.id, name: $0.name) }
            )
        )
    }

    // MARK: - Uploading

    func flush() {
        flushTask?.cancel()
        flushTask = Task { [weak self] in await self?.uploadUncancelled() }
    }

    private func scheduleFlush() {
        if let failedAt, Date().timeIntervalSince(failedAt) < 300 { return }
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await self?.uploadUncancelled()
        }
    }

    /// Runs the upload in its own task, so a newer flush cancels only the
    /// wait before it and not a request on its way to the server.
    private func uploadUncancelled() async {
        await Task {
            await self.upload()
            if self.pending.isEmpty, !self.knowsNothingIsMissing { await self.sendTrackDetails() }
            // Sent plays took their details along. Keep those of plays still
            // waiting and of the tracks playing now.
            let keep = Set(self.pending.map(\.trackID)).union(self.open.values.map(\.start.track.id))
            self.details.prune(keeping: keep)
        }.value
    }

    /// Each refresh of Stats comes by here, and only new plays can bring
    /// tracks without details. Ten minutes, for plays that another client sent.
    private var knowsNothingIsMissing: Bool {
        guard let nothingMissing else { return false }
        return nothingMissing.addresses == connection.addresses && (0..<600).contains(Date().timeIntervalSince(nothingMissing.at))
    }

    private func upload() async {
        guard !isUploading, !pending.isEmpty else { return }
        isUploading = true
        defer { isUploading = false }
        await addTrackDetails()
        var dropped = 0
        do {
            while !pending.isEmpty {
                let batch = Array(pending.prefix(500))
                // Off the main thread: days away from home make a big batch.
                let body = try await Task.detached(priority: .utility) { try JSONEncoder().encode(["plays": batch]) }.value
                // A reset of the stats may have thrown the plays away meanwhile.
                guard pending.first?.id == batch.first?.id else { continue }
                let data: Data
                do {
                    data = try await connection.data("api/plays", method: "POST", body: body)
                } catch StatsError.http(400, let message) {
                    // One invalid play makes the server store none of the batch.
                    // It names that play, so leave it out and send the rest.
                    guard let bad = batch.first(where: { message.contains($0.id) }) else { throw StatsError.http(400, message) }
                    pending.removeAll { $0.id == bad.id }
                    keepRejected(bad, message: message)
                    dropped += 1
                    save()
                    continue
                }
                let stored = Set((try? JSONDecoder().decode([String: [String]].self, from: data))?["stored"] ?? [])
                guard !stored.isEmpty else { break }
                pending.removeAll { stored.contains($0.id) }
                save()
                lastUpload = Date()
                nothingMissing = nil
            }
            var result = pending.isEmpty ? "Sent. Nothing is waiting." : "musa-stats stored only part of the plays. \(pending.count) wait."
            if dropped > 0 { result += " Left out \(dropped) play\(dropped == 1 ? "" : "s") that musa-stats refused." }
            lastResult = result
            failedAt = nil
        } catch {
            lastResult = error.localizedDescription
            failedAt = Date()
        }
    }

    // MARK: - Track details

    /// Adds details to waiting plays that ended before their lookup did, such
    /// as a track skipped at once. Plays that still don't get them go
    /// without; `sendTrackDetails` fills those in later.
    private func addTrackDetails() async {
        let ids = pending.filter { $0.track.detailsStatus == nil }.map(\.trackID)
        guard !ids.isEmpty else { return }
        _ = try? await details.lookUp(ids)
        var changed = false
        for index in pending.indices where pending[index].track.detailsStatus == nil {
            if let found = details.cached(pending[index].trackID) {
                pending[index].track.apply(found)
                changed = true
            }
        }
        if changed { save() }
    }

    /// Catches up on tracks whose plays reached musa-stats without details:
    /// plays from before Musa sent them, and plays sent while Tidal couldn't
    /// be reached. Asks musa-stats which tracks those are, looks them up and
    /// sends them. At most 200 tracks per run, so a long history fills in
    /// over a few runs.
    func sendTrackDetails() async {
        guard !isSendingDetails else { return }
        isSendingDetails = true
        defer { isSendingDetails = false }
        var sent = 0
        let addresses = connection.addresses
        nothingMissing = nil
        do {
            for _ in 0..<10 {
                let data = try await connection.data("api/tracks/missing-details", query: [URLQueryItem(name: "limit", value: "20")])
                let missing = (try? JSONDecoder().decode([String: [String]].self, from: data))?["ids"]
                guard let ids = missing, !ids.isEmpty else {
                    if missing != nil { nothingMissing = (Date(), addresses) }
                    break
                }
                let found = try await details.lookUp(ids)
                // Tracks whose lookup another task is running come next time.
                guard !found.isEmpty else { break }
                let body = try JSONEncoder().encode(["tracks": found])
                _ = try await connection.data("api/tracks", method: "POST", body: body)
                sent += found.count
            }
            if sent > 0 || detailsResult == nil {
                detailsResult = sent > 0 ? "Sent genres and details of \(sent) tracks." : "Every played track has been looked up on Tidal."
            }
        } catch {
            detailsResult = "Track details: \(error.localizedDescription)"
        }
    }

    /// Drops the plays waiting to be sent, after a stats reset.
    func discardPending() {
        pending.removeAll()
        save()
        lastResult = nil
        lastReset = Date()
    }

    /// Writes run one after another, off the main thread: months of plays
    /// waiting for an unreachable server make a big file.
    private static let writes = DispatchQueue(label: "io.github.tobiazi.musa.plays", qos: .utility)

    private func save() {
        if waitsForUnlock {
            // Reads the files and saves, when they can be read by now.
            loadStored()
            pendingCount = pending.count
            return
        }
        pendingCount = pending.count
        let snapshot = pending
        Self.writes.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: Self.fileURL, options: .atomic)
            }
        }
    }

    /// A play musa-stats refused goes to rejected-plays.json with the
    /// server's reason, so it can be sent again after a server fix.
    private func keepRejected(_ play: PlayUpload, message: String) {
        struct Rejected: Codable {
            let play: PlayUpload
            let message: String
        }
        let url = Self.fileURL.deletingLastPathComponent().appending(path: "rejected-plays.json")
        Self.writes.async {
            var kept = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Rejected].self, from: $0) } ?? []
            kept.append(Rejected(play: play, message: String(message.prefix(500))))
            if let data = try? JSONEncoder().encode(kept.suffix(500)) {
                try? data.write(to: url, options: .atomic)
            }
        }
        AppLog.error(.stats, "musa-stats refused a play of \(play.track.title), kept in rejected-plays.json: \(message.prefix(200))")
    }

    private static func quality(for formats: [String]) -> String {
        if formats.contains("FLAC_HIRES") { return "HI_RES_LOSSLESS" }
        if formats.contains("FLAC") { return "LOSSLESS" }
        if formats.contains("AACLC") { return "HIGH" }
        return "LOW"
    }

    /// The model identifier, such as "iPhone14,5", since iOS hides the device's name.
    private static let deviceName: String = {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? "iPhone" : machine
    }()
}
