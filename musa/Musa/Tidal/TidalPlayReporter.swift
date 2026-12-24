import Foundation
import Observation
import UIKit

/// Reports finished plays to Tidal, in the play_log format of Tidal's iOS SDK
/// (Sources/Player, PlayLogEvent and PlayerEventSender).
///
/// The SDK's player writes each play as a "playback_session" event in group
/// "play_log", version 2. By default it posts them in JSON batches to
/// et.tidal.com/api/events with the user's bearer token. With a feature flag it
/// sends them through the EventProducer module instead, as form-encoded batches
/// to ec.tidal.com/api/event-batch. Settings can pick either endpoint.
@MainActor
@Observable
final class TidalPlayReporter {
    /// One line in the report log in Settings.
    struct LogEntry: Codable, Identifiable {
        let id: UUID
        let date: Date
        let trackTitle: String
        let artistName: String
        var outcome: String
        var endpoint: String?
        var httpStatus: Int?
        var response: String?
        /// The sent JSON with the token removed.
        var payload: String?
    }

    private(set) var log: [LogEntry] = []
    private(set) var pendingCount = 0
    private(set) var isSending = false

    @ObservationIgnored private let auth: TidalAuth
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var builders: [UUID: PlayLogBuilder] = [:]
    @ObservationIgnored private var pending: [PendingReport] = [] {
        didSet { pendingCount = pending.count }
    }
    @ObservationIgnored private var listenTask: Task<Void, Never>?

    @ObservationIgnored private let logFile: URL
    @ObservationIgnored private var logTask: Task<Void, Never>?
    /// False while the entries of earlier launches are being read.
    @ObservationIgnored private var isLogLoaded = false
    /// Set when the log is cleared before the saved entries are in.
    @ObservationIgnored private var dropsSavedLog = false
    /// Set when there was something to save before the saved entries were in.
    @ObservationIgnored private var savesLogOnceLoaded = false

    /// Where 0.14.3 and earlier kept the log.
    nonisolated private static let oldLogKey = "report.log"
    private static let pendingKey = "report.pending"
    private static let maxLogEntries = 60
    private static let legacyURL = URL(string: "https://et.tidal.com/api/events")!
    private static let eventProducerURL = URL(string: "https://ec.tidal.com/api/event-batch")!

    /// The log isn't in the settings' file, which iOS writes whole at each
    /// change. The waiting reports are: what is written there survives Musa
    /// being closed right after.
    nonisolated static var savedLogFile: URL {
        URL.applicationSupportDirectory
            .appending(path: "Musa", directoryHint: .isDirectory)
            .appending(path: "report-log.json")
    }

    init(auth: TidalAuth, settings: AppSettings, events: PlaybackEventHub, logFile: URL = TidalPlayReporter.savedLogFile) {
        self.auth = auth
        self.settings = settings
        self.logFile = logFile
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.pendingKey) {
            if let stored = try? JSONDecoder().decode([PendingReport].self, from: data) {
                pending = stored
                pendingCount = stored.count
                foundSaved = true
            } else {
                // Kept aside rather than overwritten by the next save.
                defaults.set(data, forKey: Self.pendingKey + ".unreadable")
                AppLog.error(.tidal, "The waiting play reports couldn't be read and were set aside")
            }
        }
        logTask = Task { [weak self] in await self?.loadLog() }
        let stream = events.stream()
        listenTask = Task { [weak self] in
            for await event in stream {
                self?.handle(event)
            }
        }
    }

    func clearLog() {
        log = []
        if !isLogLoaded { dropsSavedLog = true }
        saveLog()
    }

    /// Puts the entries of earlier launches under the ones of this launch.
    private func loadLog() async {
        guard !isLogLoaded else { return }
        let file = logFile
        let saved = await Task.detached(priority: .utility) { Self.readLog(file, old: .standard) }.value
        guard !isLogLoaded else { return }
        guard let saved else {
            LockedFile.whenUnlocked { [weak self] in
                Task { await self?.loadLog() }
            }
            return
        }
        if !dropsSavedLog, !saved.isEmpty { log = Array((log + saved).prefix(Self.maxLogEntries)) }
        isLogLoaded = true
        if savesLogOnceLoaded { saveLog() }
    }

    /// The saved log. The first time, it's moved from the defaults to its
    /// file. Nil when the file can't be opened before the first unlock.
    nonisolated static func readLog(_ file: URL, old: UserDefaults) -> [LogEntry]? {
        if LockedFile.isLocked(file) { return nil }
        if let data = try? Data(contentsOf: file) {
            old.removeObject(forKey: oldLogKey)
            return (try? JSONDecoder().decode([LogEntry].self, from: data)) ?? []
        }
        guard let data = old.data(forKey: oldLogKey) else { return [] }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: file, options: .atomic)) != nil { old.removeObject(forKey: oldLogKey) }
        return (try? JSONDecoder().decode([LogEntry].self, from: data)) ?? []
    }

    // MARK: - Building play logs from player events

    private func handle(_ event: PlaybackEvent) {
        switch event {
        case let .started(start):
            builders[start.playID] = PlayLogBuilder(start: start, userID: auth.session?.userId)
        case let .paused(id, position, date):
            builders[id]?.add(.stop, position: position, at: date)
        case let .resumed(id, position, date):
            builders[id]?.add(.start, position: position, at: date)
        case let .seeked(id, from, to, wasPlaying, date):
            builders[id]?.add(.stop, position: from, at: date)
            if wasPlaying { builders[id]?.add(.start, position: to, at: date) }
        case let .bufferingStarted(id, position, date):
            builders[id]?.add(.stop, position: position, at: date)
        case let .bufferingEnded(id, position, date):
            builders[id]?.add(.start, position: position, at: date)
        case let .ended(end):
            guard let builder = builders.removeValue(forKey: end.playID) else { return }
            finish(builder, end: end)
        case .checkpoint:
            break
        }
    }

    private func finish(_ builder: PlayLogBuilder, end: PlaybackEnd) {
        // Only plays where audio actually played count as streams.
        guard let stream = builder.start.stream, let firstAudioAt = end.firstAudioAt else { return }
        let track = end.track
        let artistName = track.artists.first?.name ?? "Unknown artist"

        guard settings.shouldReport(track) else {
            let reason = settings.reportSetting(for: track.artists.first?.id ?? "") == .never
                ? "Not reported: \(artistName) is set to never report."
                : "Not reported: the overall switch is off."
            appendLog(LogEntry(id: UUID(), date: Date(), trackTitle: track.displayTitle, artistName: artistName, outcome: reason))
            return
        }

        let payload = PlayLogPayload(
            playbackSessionId: end.playID.uuidString,
            startTimestamp: Self.milliseconds(firstAudioAt),
            startAssetPosition: builder.start.startPosition,
            isPostPaywall: true,
            productType: "TRACK",
            requestedProductId: track.id,
            actualProductId: track.id,
            actualAssetPresentation: stream.presentation,
            actualAudioMode: "STEREO",
            actualQuality: stream.tidalQuality,
            sourceType: nil,
            sourceId: nil,
            actions: builder.actions,
            endTimestamp: Self.milliseconds(end.endedAt),
            endAssetPosition: end.endPosition
        )
        let report = PendingReport(
            id: UUID(),
            eventUUID: UUID().uuidString,
            createdAt: Date(),
            trackTitle: track.displayTitle,
            artistName: artistName,
            payload: payload,
            userID: builder.userID ?? auth.session?.userId
        )
        pending.append(report)
        if pending.count > 500 { pending.removeFirst(pending.count - 500) }
        savePending()
        appendLog(LogEntry(id: report.id, date: report.createdAt, trackTitle: report.trackTitle, artistName: artistName, outcome: "Waiting to send"))
        flush()
    }

    // MARK: - Sending

    /// Sends the waiting reports in batches, until all are sent or one
    /// batch fails. Called after each play and when the app becomes active.
    func flush() {
        guard !isSending, !pending.isEmpty else { return }
        isSending = true
        Task {
            defer { isSending = false }
            while await sendBatch() {}
        }
    }

    /// Sends the next reports. True when they left the queue and more wait.
    private func sendBatch() async -> Bool {
        // The results go into entries that may still be loading.
        await logTask?.value
        // Plays from before logging in to another account can't be sent
        // with this account's login.
        if let user = auth.session?.userId {
            let other = pending.filter { $0.userID != nil && $0.userID != user }
            if !other.isEmpty {
                let ids = Set(other.map(\.id))
                pending.removeAll { ids.contains($0.id) }
                savePending()
                for report in other {
                    updateLog(report.id, save: false) { $0.outcome = "Not sent: played on another Tidal account" }
                }
                saveLog()
            }
        }
        guard !pending.isEmpty else { return false }
        let endpoint = settings.reportEndpoint
        // The event-batch endpoint takes Amazon SQS batches, at most 10 each.
        let batch = Array(pending.prefix(endpoint == .eventProducer ? 10 : 50))
        do {
            let token = try await auth.validAccessToken()
            guard let userID = auth.session?.userId else { throw TidalError.notLoggedIn }
            let request = try makeRequest(batch, endpoint: endpoint, token: token, userID: userID)
            let preview = try previewPayload(batch, endpoint: endpoint, userID: userID, token: token)
            let (data, response) = try await URLSession.uncached.loggedData(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { TidalAPI.tokenRefused?(token) }
            let body = String(decoding: data.prefix(2000), as: UTF8.self)
            let sent = (200..<300).contains(status)
            // Retrying can't fix a rejected request, except an expired token or rate limiting.
            let rejected = (400..<500).contains(status) && status != 401 && status != 429
            for (index, report) in batch.enumerated() {
                updateLog(report.id, save: false) { entry in
                    entry.outcome = sent ? "Sent, Tidal accepted it" : (rejected ? "Sent, Tidal rejected it" : "Sending failed, will retry")
                    entry.endpoint = endpoint.title
                    entry.httpStatus = status
                    entry.response = body.isEmpty ? "(empty response)" : body
                    // The batch's body once, not a copy in every entry.
                    entry.payload = index == 0 ? preview : "(sent in the batch of \(batch.first?.trackTitle ?? "the first play"))"
                }
            }
            saveLog()
            guard sent || rejected else { return false }
            let ids = Set(batch.map(\.id))
            pending.removeAll { ids.contains($0.id) }
            savePending()
            return !pending.isEmpty
        } catch {
            for report in batch {
                updateLog(report.id, save: false) { entry in
                    entry.outcome = "Sending failed, will retry: \(error.localizedDescription)"
                    entry.httpStatus = nil
                    entry.response = nil
                    entry.endpoint = endpoint.title
                }
            }
            saveLog()
            return false
        }
    }

    private func makeRequest(_ batch: [PendingReport], endpoint: ReportEndpoint, token: String, userID: Int) throws -> URLRequest {
        switch endpoint {
        case .legacy:
            var request = URLRequest(url: Self.legacyURL)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try legacyBody(batch, token: token, userID: userID)
            return request
        case .eventProducer:
            var request = URLRequest(url: Self.eventProducerURL)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = try eventProducerBody(batch, token: token, userID: userID)
            return request
        }
    }

    /// The request body as the log shows it, with the token replaced.
    private func previewPayload(_ batch: [PendingReport], endpoint: ReportEndpoint, userID: Int, token: String) throws -> String {
        let data: Data
        switch endpoint {
        case .legacy:
            data = try legacyBody(batch, token: "<token>", userID: userID, clientToken: clientID(token))
        case .eventProducer:
            data = try eventProducerBody(batch, token: "<token>", userID: userID, clientToken: clientID(token))
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// `{"batchId": ..., "events": [...]}`, as PlayerEventSender.serializeEvents builds it.
    private func legacyBody(_ batch: [PendingReport], token: String, userID: Int, clientToken: String? = nil) throws -> Data {
        let client = ClientInfo(token: clientToken ?? clientID(token), version: Self.appVersion)
        let events = batch.map { report in
            LegacyEvent(
                group: "play_log",
                name: "playback_session",
                version: 2,
                ts: Self.milliseconds(report.createdAt),
                uuid: report.eventUUID,
                user: UserInfo(id: userID, accessToken: "Bearer \(token)"),
                client: client,
                payload: report.payload
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(LegacyBatch(batchId: UUID().uuidString, events: events))
    }

    /// The SQS-style form body that the EventProducer's EventScheduler builds.
    private func eventProducerBody(_ batch: [PendingReport], token: String, userID: Int, clientToken: String? = nil) throws -> Data {
        let client = ClientInfo(token: clientToken ?? clientID(token), version: Self.appVersion)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var fields: [(String, String)] = []
        for (offset, report) in batch.enumerated() {
            let event = ProducerEvent(
                group: "play_log",
                version: 2,
                ts: Self.milliseconds(report.createdAt),
                uuid: report.eventUUID,
                user: UserInfo(id: userID, accessToken: "Bearer \(token)"),
                client: client,
                payload: report.payload
            )
            let body = String(decoding: try encoder.encode(event), as: UTF8.self)
            let headers: [String: String] = [
                "consent-category": "NECESSARY",
                "client-id": TidalClient.id,
                "requested-sent-timestamp": "\(Self.milliseconds(Date()))",
                "device-vendor": "Apple",
                "device-model": UIDevice.current.localizedModel,
                "os-name": UIDevice.current.systemName,
                "os-version": UIDevice.current.systemVersion,
                "app-name": "Musa",
                "app-version": Self.appVersion,
                "authorization": token,
            ]
            let headersJSON = String(decoding: try encoder.encode(headers), as: UTF8.self)
            let prefix = "SendMessageBatchRequestEntry.\(offset + 1)"
            fields += [
                ("\(prefix).Id", report.eventUUID),
                ("\(prefix).MessageBody", body),
                ("\(prefix).MessageAttribute.1.Name", "Name"),
                ("\(prefix).MessageAttribute.1.Value.StringValue", "playback_session"),
                ("\(prefix).MessageAttribute.1.Value.DataType", "String"),
                ("\(prefix).MessageAttribute.2.Name", "Headers"),
                ("\(prefix).MessageAttribute.2.Value.StringValue", headersJSON),
                ("\(prefix).MessageAttribute.2.Value.DataType", "String"),
            ]
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: ":#[]@!$&'()*+,;=")
        let text = fields
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
        return Data(text.utf8)
    }

    // MARK: - Helpers

    /// The numeric client id in the access token's "cid" claim, which the SDK sends as `client.token`.
    private func clientID(_ token: String) -> String {
        let parts = token.split(separator: ".")
        guard parts.count > 2 else { return "" }
        var base64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cid = claims["cid"]
        else { return "" }
        return "\(cid)"
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version).\(build)"
    }

    private static func milliseconds(_ date: Date) -> UInt64 {
        UInt64(max(date.timeIntervalSince1970, 0) * 1000)
    }

    private func appendLog(_ entry: LogEntry) {
        log.insert(entry, at: 0)
        if log.count > Self.maxLogEntries { log.removeLast(log.count - Self.maxLogEntries) }
        saveLog()
    }

    private func updateLog(_ id: UUID, save: Bool = true, _ change: (inout LogEntry) -> Void) {
        guard let index = log.firstIndex(where: { $0.id == id }) else { return }
        change(&log[index])
        let entry = log[index]
        let text = "\(entry.trackTitle) by \(entry.artistName): \(entry.outcome)\(entry.httpStatus.map { " (HTTP \($0))" } ?? "")"
        let failed = entry.outcome.localizedCaseInsensitiveContains("fail") || (entry.httpStatus.map { !(200..<300).contains($0) } ?? false)
        failed ? AppLog.error(.tidal, text) : AppLog.note(.tidal, text)
        if save { saveLog() }
    }

    /// Writes run one after another, off the main thread.
    private static let logWrites = DispatchQueue(label: "io.github.tobiazi.musa.report-log", qos: .utility)

    private func saveLog() {
        // A write now would replace entries that haven't been read.
        guard isLogLoaded else {
            savesLogOnceLoaded = true
            return
        }
        let snapshot = log
        let file = logFile
        Self.logWrites.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// False while the saved reports haven't been read.
    @ObservationIgnored private var foundSaved = false

    private func savePending() {
        // When Musa started before the phone's first unlock, the saved
        // reports couldn't be read. They are now, before they're overwritten.
        if !foundSaved, let data = UserDefaults.standard.data(forKey: Self.pendingKey),
           let stored = try? JSONDecoder().decode([PendingReport].self, from: data) {
            let known = Set(pending.map(\.id))
            pending = stored.filter { !known.contains($0.id) } + pending
        }
        foundSaved = true
        if let data = try? JSONEncoder().encode(pending) {
            UserDefaults.standard.set(data, forKey: Self.pendingKey)
        }
    }
}

// MARK: - Event format

/// Collects the start and stop actions of one play, like the SDK's Metrics class.
private struct PlayLogBuilder {
    let start: PlaybackStart
    private(set) var actions: [PlayLogAction] = []

    /// The account the play started on. Logging out can end the play.
    let userID: Int?

    init(start: PlaybackStart, userID: Int?) {
        self.start = start
        self.userID = userID
    }

    /// Adds an action unless it repeats the last one. Playback starts
    /// implicitly, so a leading start action is never added.
    mutating func add(_ type: PlayLogAction.Kind, position: Double, at date: Date) {
        if let last = actions.last, last.actionType == type.rawValue { return }
        if actions.isEmpty, type == .start { return }
        actions.append(PlayLogAction(
            actionType: type.rawValue,
            assetPosition: position,
            timestamp: UInt64(max(date.timeIntervalSince1970, 0) * 1000)
        ))
    }
}

struct PlayLogAction: Codable {
    enum Kind: String {
        case start = "PLAYBACK_START"
        case stop = "PLAYBACK_STOP"
    }

    let actionType: String
    let assetPosition: Double
    let timestamp: UInt64
}

/// The SDK's PlayLogEvent. Positions are in seconds, timestamps in milliseconds.
struct PlayLogPayload: Codable {
    let playbackSessionId: String
    let startTimestamp: UInt64
    let startAssetPosition: Double
    let isPostPaywall: Bool
    let productType: String
    let requestedProductId: String
    let actualProductId: String
    let actualAssetPresentation: String
    let actualAudioMode: String?
    let actualQuality: String
    let sourceType: String?
    let sourceId: String?
    let actions: [PlayLogAction]
    let endTimestamp: UInt64
    let endAssetPosition: Double
}

private struct PendingReport: Codable {
    let id: UUID
    let eventUUID: String
    let createdAt: Date
    let trackTitle: String
    let artistName: String
    let payload: PlayLogPayload
    /// The Tidal account the play was made on. Nil for older reports.
    var userID: Int?
}

private struct UserInfo: Encodable {
    let id: Int
    let accessToken: String
}

private struct ClientInfo: Encodable {
    let token: String
    let version: String
    let platform = "iOS"
    let deviceType = "mobile"
}

private struct LegacyEvent: Encodable {
    let group: String
    let name: String
    let version: Int
    let ts: UInt64
    let uuid: String
    let user: UserInfo
    let client: ClientInfo
    let payload: PlayLogPayload
}

private struct ProducerEvent: Encodable {
    let group: String
    let version: Int
    let ts: UInt64
    let uuid: String
    let user: UserInfo
    let client: ClientInfo
    let payload: PlayLogPayload
}

private struct LegacyBatch: Encodable {
    let batchId: String
    let events: [LegacyEvent]
}
