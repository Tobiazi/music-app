import Foundation
import UIKit

/// Everything Musa notes about what it does and what went wrong, for the
/// Logs page in Settings, from which it can be copied and sent. Kept in a
/// file too, so the last entries before Musa closed or crashed are there
/// on the next launch. Safe to use from any thread.
enum AppLog {
    enum Category: String, CaseIterable, Codable, Identifiable, Sendable {
        case app, playback, lockScreen, lyrics, downloads, network, tidal, stats

        var id: String { rawValue }

        var title: String {
            switch self {
            case .app: "App"
            case .playback: "Playback"
            case .lockScreen: "Lock screen"
            case .lyrics: "Lyrics"
            case .downloads: "Downloads"
            case .network: "Network"
            case .tidal: "Tidal reports"
            case .stats: "Stats server"
            }
        }
    }

    struct Entry: Codable, Identifiable, Hashable, Sendable {
        var id: Int
        var date: Date
        var category: Category
        var text: String
        /// An error, as opposed to a note of what happened.
        var isError: Bool

        var line: String {
            "\(date.formatted(date: .numeric, time: .standard)) [\(category.title)]\(isError ? " ERROR" : "") \(text)"
        }
    }

    private static let file = LogFile(url: fileURL)

    static let fileURL: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "Musa", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "log.jsonl")
    }()

    static func note(_ category: Category, _ text: String) { file.add(category, text, isError: false) }

    static func error(_ category: Category, _ text: String) { file.add(category, text, isError: true) }

    /// Oldest first.
    static var entries: [Entry] { file.entries }

    /// The id of the newest entry, without waiting for the entries of the
    /// launches before this one.
    static var lastID: Int { file.lastID }

    static func clear() { file.clear() }

    /// Musa's version, the phone's model and its iOS version.
    @MainActor
    static var phone: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let device = UIDevice.current
        return "Musa \(version) (\(build)), \(device.model), iOS \(device.systemVersion)"
    }

    /// The entries as text to paste, oldest first, under a line about the
    /// phone and Musa's version.
    @MainActor
    static func text(_ entries: [Entry]) -> String { text(entries, phone: phone) }

    /// The same from any thread. A long log takes a while.
    static func text(_ entries: [Entry], phone: String) -> String {
        (["\(phone), \(entries.count) entries"] + entries.map(\.line)).joined(separator: "\n")
    }
}

/// The app log's entries, in memory and in a file with one JSON object per
/// line. The file of the launches before this one is read in the background,
/// so the first line of a launch doesn't wait for it.
final class LogFile: @unchecked Sendable {
    typealias Entry = AppLog.Entry

    private enum Reading { case notStarted, running, done }

    private let url: URL
    private let keep: Int
    /// Reads and writes run here one after another, the read of the old
    /// entries first.
    private let queue = DispatchQueue(label: "io.github.tobiazi.musa.app-log")

    /// Held for everything below.
    private let lock = NSLock()
    /// Without the old entries until they are read.
    private var stored: [Entry] = []
    private var nextID = 1
    private var reading = Reading.notStarted
    private var clearedWhileReading = false
    private var written = 0

    init(url: URL, keep: Int = 2000) {
        self.url = url
        self.keep = keep
    }

    func add(_ category: AppLog.Category, _ text: String, isError: Bool) {
        lock.lock()
        // Queued while still locked, so writes reach the file in the order
        // the entries were added.
        defer { lock.unlock() }
        startReading()
        let entry = Entry(id: nextID, date: Date(), category: category, text: text, isError: isError)
        nextID += 1
        stored.append(entry)
        if stored.count > keep + 500 { stored.removeFirst(stored.count - keep) }
        written += 1
        // Now and then the file starts over with only what's kept. Not before
        // the old entries are in, or they would be lost.
        let rewrite = written > keep && reading == .done
        if rewrite { written = 0 }
        let snapshot = rewrite ? stored : []
        queue.async { [self] in
            if rewrite {
                write(snapshot.compactMap { try? JSONEncoder().encode($0) })
            } else if var line = try? JSONEncoder().encode(entry) {
                line.append(0x0A)
                append(line)
            }
        }
    }

    /// Oldest first. Waits for the old entries when they aren't read yet.
    var entries: [Entry] {
        let isDone = lock.withLock {
            startReading()
            return reading == .done
        }
        // Without the lock, which the read takes at its end.
        if !isDone { queue.sync {} }
        return lock.withLock { stored }
    }

    /// The newest entry's id, or 0 when there has never been one.
    var lastID: Int {
        lock.withLock {
            startReading()
            return nextID - 1
        }
    }

    func clear() {
        lock.withLock {
            startReading()
            // The entries on their way from the file are dropped as well.
            clearedWhileReading = reading == .running
            stored.removeAll()
            queue.async { [self] in try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Finds the next id and starts reading the old entries, once. Called with
    /// the lock held.
    private func startReading() {
        guard reading == .notStarted else { return }
        reading = .running
        nextID = (lastIDInFile() ?? 0) + 1
        queue.async { [self] in
            let old = readFile()
            lock.withLock {
                if !clearedWhileReading { stored = Array((old + stored).suffix(keep + 500)) }
                reading = .done
            }
        }
    }

    /// From the end of the file, which takes a moment however long it is. The
    /// last line can be cut off, when Musa was stopped while it wrote.
    private func lastIDInFile() -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        for length in [min(size, 64 * 1024), size] {
            guard (try? handle.seek(toOffset: size - length)) != nil, let data = try? handle.readToEnd() else { return nil }
            for line in data.split(separator: 0x0A).reversed() {
                if let entry = try? JSONDecoder().decode(Entry.self, from: Data(line)) { return entry.id }
            }
        }
        return nil
    }

    private func readFile() -> [Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let lines = data.split(separator: 0x0A)
        // Only the kept lines are read. A file that grew over several
        // launches, each too short to start it over, is cut back now.
        let kept = lines.suffix(keep)
        if lines.count > keep {
            write(kept)
        } else if let last = data.last, last != 0x0A {
            // Cut off. The next entry gets a line of its own.
            append(Data([0x0A]))
        }
        let decoder = JSONDecoder()
        return kept.compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }

    private func write(_ lines: some Sequence<Data>) {
        var data = Data()
        for line in lines { data.append(line); data.append(0x0A) }
        try? data.write(to: url, options: .atomic)
    }

    private func append(_ data: Data) {
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
