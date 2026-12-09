import Foundation
import Observation

/// Sends the app log to musa-stats now and then, so a problem can be looked
/// into without copying the log by hand. The entries go in batches; each
/// batch is one file on the server, sent again as it grows, which replaces
/// the copy there. The server keeps them in its debug-sessions folder as
/// applog-….jsonl.gz, though they hold plain lines.
@MainActor
@Observable
final class LogUploader {
    var isOn: Bool {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Keys.on)
            if isOn { send(force: true) }
        }
    }

    private(set) var isSending = false
    private(set) var lastResult: String?
    private(set) var lastSent: Date?

    @ObservationIgnored private let connection: StatsConnection
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var failedAt: Date?
    /// The first entry of the batch being sent, and its file's name.
    @ObservationIgnored private var batchStart: Int
    @ObservationIgnored private var batchName: String
    /// The last entry the server has.
    @ObservationIgnored private var sentThrough: Int

    /// Entries in one file at most. Less than the log keeps, so a batch is
    /// whole each time it's sent again.
    static let batchSize = 1500

    private enum Keys {
        static let on = "appLog.upload"
        static let batchStart = "appLog.batchStart"
        static let batchName = "appLog.batchName"
        static let sentThrough = "appLog.sentThrough"
    }

    init(connection: StatsConnection) {
        self.connection = connection
        let defaults = UserDefaults.standard
        isOn = TestMode.isOn ? false : (defaults.object(forKey: Keys.on) as? Bool ?? true)
        batchStart = defaults.integer(forKey: Keys.batchStart)
        batchName = defaults.string(forKey: Keys.batchName) ?? ""
        sentThrough = defaults.integer(forKey: Keys.sentThrough)
        // Every ten minutes while there's something new, also in the
        // background while music plays.
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                self?.send()
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }

    /// What the next send holds: the batch's name and entries, starting a
    /// new batch when the last one is full, from another day, or partly
    /// gone from the log. Nil when the server has everything.
    static func nextBatch(
        _ entries: [AppLog.Entry], batchStart: Int, batchName: String, sentThrough: Int, size: Int = batchSize
    ) -> (start: Int, name: String, entries: [AppLog.Entry])? {
        guard let last = entries.last else { return nil }
        // After the log was cleared its numbers start over, in a new batch.
        let cleared = last.id < sentThrough
        let sentThrough = cleared ? 0 : sentThrough
        guard let firstUnsent = entries.first(where: { $0.id > sentThrough }) else { return nil }
        let batch = entries.filter { $0.id >= batchStart }
        let startsNew = cleared || batchName.isEmpty
            || batchStart > firstUnsent.id
            // Full, or begun on another day.
            || batch.count > size
            || batch.first.map { !Calendar.current.isDate($0.date, inSameDayAs: firstUnsent.date) } ?? true
            // Its first entries are gone from the log, so sending it again would cut the copy short.
            || (entries.first?.id ?? 0) > batchStart
        let start = startsNew ? firstUnsent.id : batchStart
        let shown = entries.filter { $0.id >= start }
        guard let first = shown.first else { return nil }
        let name = startsNew ? Self.name(for: first.date) : batchName
        return (start, name, Array(shown.prefix(size)))
    }

    private static func name(for date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd_HHmmss"
        return "applog-\(format.string(from: date))"
    }

    /// Sends what's new. Waits five minutes after a failure, such as away
    /// from home, unless `force` is set.
    func send(force: Bool = false) {
        guard isOn, !isSending, !connection.token.isEmpty else { return }
        if !force, let failedAt, Date().timeIntervalSince(failedAt) < 300 { return }
        guard let batch = Self.nextBatch(AppLog.entries, batchStart: batchStart, batchName: batchName, sentThrough: sentThrough),
              let last = batch.entries.last
        else { return }
        let body = Data(AppLog.text(batch.entries).utf8)
        isSending = true
        Task {
            defer { isSending = false }
            do {
                let packed = try (body as NSData).compressed(using: .zlib) as Data
                _ = try await connection.data(
                    "api/debug/sessions/\(batch.name)",
                    method: "POST",
                    body: packed,
                    contentType: "application/octet-stream",
                    headers: ["X-Musa-Compression": "deflate"],
                    timeout: 60
                )
                batchStart = batch.start
                batchName = batch.name
                sentThrough = last.id
                let defaults = UserDefaults.standard
                defaults.set(batchStart, forKey: Keys.batchStart)
                defaults.set(batchName, forKey: Keys.batchName)
                defaults.set(sentThrough, forKey: Keys.sentThrough)
                failedAt = nil
                lastSent = Date()
                lastResult = "Sent \(batch.entries.count) entries as \(batch.name)."
            } catch {
                failedAt = Date()
                lastResult = "Not sent: \(error.localizedDescription)"
            }
        }
    }
}
