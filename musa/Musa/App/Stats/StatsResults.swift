import Foundation
import Observation

/// One widget's numbers. Each widget has an object of its own, so an answer
/// redraws only the card it belongs to.
@MainActor
@Observable
final class StatsSlot {
    fileprivate(set) var entry: StatsResults.Entry?
}

/// The loaded result of each widget, kept while the page scrolls, so a
/// widget that comes back into view doesn't load again.
@MainActor
final class StatsResults {
    struct Entry {
        var result: StatResult?
        var error: String?
        /// The load this entry answers: refresh token, period and the widget's data key.
        var key: String
        /// Goes up when the numbers change, which replays the widget's animation.
        var version: Int
        /// True for numbers from an earlier answer to the same question. The
        /// card dims them until the server answers again.
        var isKept = false
    }

    let answers = StatsAnswers()
    private var slots: [UUID: StatsSlot] = [:]
    /// The load each widget waits for. A second one with the same key joins
    /// it, and one with another key takes its place.
    private var running: [UUID: (key: String, task: Task<Error?, Never>)] = [:]

    var entries: [UUID: Entry] { slots.compactMapValues(\.entry) }

    func slot(for id: UUID) -> StatsSlot {
        if let slot = slots[id] { return slot }
        let slot = StatsSlot()
        slots[id] = slot
        return slot
    }

    func store(_ result: StatResult, key: String, for id: UUID) {
        let slot = slot(for: id)
        let old = slot.entry
        let changed = old?.result != result
        slot.entry = Entry(result: result, error: nil, key: key, version: (old?.version ?? 0) + (changed ? 1 : 0))
    }

    /// Shows kept numbers in place of none, or of another period's.
    private func showKept(_ result: StatResult, key: String, for id: UUID) {
        store(result, key: "kept" + Self.numbers(key), for: id)
        slot(for: id).entry?.isKept = true
    }

    func fail(_ message: String, key: String, for id: UUID) {
        let slot = slot(for: id)
        var entry = slot.entry ?? Entry(result: nil, error: nil, key: key, version: 0)
        entry.error = message
        // Numbers for another period or setting would show under this one.
        if Self.numbers(entry.key) != Self.numbers(key) { entry.result = nil }
        entry.key = key
        slot.entry = entry
    }

    /// The key without the refresh token: the period and the widget's data key.
    private static func numbers(_ key: String) -> Substring { key.drop { $0 != "|" } }

    static func key(_ widget: StatsWidget, period: StatsPeriod, token: Int) -> String {
        "\(token)|\((widget.period ?? period).rawValue)|\(widget.dataKey)"
    }

    /// Loads a widget's numbers unless they are there. Returns the error when
    /// that failed.
    @discardableResult
    func load(_ widget: StatsWidget, period: StatsPeriod, token: Int, from connection: StatsConnection) async -> Error? {
        // Token 0 means the page hasn't reached musa-stats yet.
        guard token > 0 else { return nil }
        let id = widget.id
        let key = Self.key(widget, period: period, token: token)
        let known = slot(for: id).entry
        guard known?.key != key || known?.error != nil else { return nil }
        if let run = running[id], run.key == key { return await run.task.value }
        running[id]?.task.cancel()
        let shown = widget.period ?? period
        let hasNumbers = known?.result != nil && known.map { Self.numbers($0.key) == Self.numbers(key) } == true
        // In a task of its own: a card that scrolls away takes its task with
        // it, and the answer is wanted when it comes back.
        let task = Task { [weak self, answers] () -> Error? in
            async let answer = StatsLoader(connection: connection, answers: answers).load(widget, period: shown)
            if !hasNumbers,
               let kept = try? await StatsLoader(connection: connection, answers: answers, readsKept: true).load(widget, period: shown),
               !Task.isCancelled {
                self?.showKept(kept, key: key, for: id)
            }
            var failure: Error?
            do {
                let result = try await answer
                // Another period was picked while this one was read.
                guard !Task.isCancelled else { return nil }
                self?.store(result, key: key, for: id)
            } catch {
                guard !Task.isCancelled else { return nil }
                if !(error is CancellationError || (error as? URLError)?.code == .cancelled) {
                    self?.fail(error.localizedDescription, key: key, for: id)
                    failure = error
                }
            }
            self?.running[id] = nil
            return failure
        }
        running[id] = (key, task)
        return await task.value
    }

    /// Fills the widgets that have no numbers yet with kept ones, while
    /// musa-stats hasn't answered.
    func showKept(_ widgets: [StatsWidget], period: StatsPeriod, from connection: StatsConnection) async {
        await answers.restore(server: connection.addresses)
        let loader = StatsLoader(connection: connection, answers: answers, readsKept: true)
        for widget in widgets {
            let key = Self.key(widget, period: period, token: 0)
            func isMissing() -> Bool {
                guard let entry = slot(for: widget.id).entry, entry.result != nil else { return true }
                return Self.numbers(entry.key) != Self.numbers(key) && entry.isKept
            }
            guard isMissing(), let kept = try? await loader.load(widget, period: widget.period ?? period) else { continue }
            guard !Task.isCancelled else { return }
            // The server may have answered meanwhile.
            if isMissing(), running[widget.id] == nil { showKept(kept, key: key, for: widget.id) }
        }
    }
}

/// The last answers of musa-stats, kept on the phone with the saved pages, so
/// the page has numbers before the server answers, or when it can't be
/// reached. They show dimmed, since the numbers may have changed.
@MainActor
final class StatsAnswers {
    struct Answer: Codable, Sendable {
        let data: Data
        let date: Date
    }

    private struct File: Codable, Sendable {
        let server: String
        let answers: [String: Answer]
    }

    /// Which server a request went to, and before or after which reset.
    struct Origin: Equatable, Sendable {
        let server: String
        let epoch: Int
    }

    private static let key = "stats-answers"
    private static let limit = 200
    /// Goes up when the kept answers must be forgotten.
    private static var epoch = 0

    private var origin = Origin(server: "", epoch: 0)
    private var answers: [String: Answer] = [:]
    private var isRestored = false
    private var saving: Task<Void, Never>?
    private let account = DiskCache.account

    /// Forgets every answer, in memory and on disk, such as after a reset of
    /// the stats or a logout.
    static func forget() {
        epoch += 1
        DiskCache.remove(key: key)
    }

    func currentOrigin(server: String) -> Origin {
        let current = Origin(server: server, epoch: Self.epoch)
        // Another server has other numbers.
        if current != origin {
            answers = [:]
            origin = current
        }
        return current
    }

    func answer(_ id: String, server: String) -> Data? {
        _ = currentOrigin(server: server)
        return answers[id]?.data
    }

    /// Keeps an answer to a request made at `asked`, unless the server was
    /// changed or the stats were reset since.
    func keep(_ data: Data, for id: String, asked: Origin) {
        guard asked == currentOrigin(server: origin.server) else { return }
        let isNew = answers[id]?.data != data
        answers[id] = Answer(data: data, date: .now)
        if answers.count > Self.limit, let oldest = answers.min(by: { $0.value.date < $1.value.date })?.key {
            answers[oldest] = nil
        }
        if isNew { save() }
    }

    /// Reads the answers of earlier launches, once.
    func restore(server: String) async {
        guard !isRestored, !TestMode.isOn else { return }
        isRestored = true
        let asked = currentOrigin(server: server)
        guard let file = await DiskCache.loadLater(File.self, key: Self.key), file.server == server,
              asked == currentOrigin(server: origin.server)
        else { return }
        answers.merge(file.answers) { new, _ in new }
    }

    /// Writes the file once the page has loaded, not after each answer.
    private func save() {
        guard !TestMode.isOn else { return }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.origin.epoch == Self.epoch else { return }
            DiskCache.saveLater(File(server: self.origin.server, answers: self.answers), key: Self.key, account: self.account)
        }
    }
}
