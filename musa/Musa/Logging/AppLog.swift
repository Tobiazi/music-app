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

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: [Entry] = loadFile()
    nonisolated(unsafe) private static var nextID = (stored.last?.id ?? 0) + 1
    nonisolated(unsafe) private static var written = 0
    private static let queue = DispatchQueue(label: "io.github.tobiazi.musa.app-log")
    private static let keep = 2000

    static let fileURL: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "Musa", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "log.jsonl")
    }()

    static func note(_ category: Category, _ text: String) { add(category, text, isError: false) }

    static func error(_ category: Category, _ text: String) { add(category, text, isError: true) }

    private static func add(_ category: Category, _ text: String, isError: Bool) {
        lock.lock()
        let entry = Entry(id: nextID, date: Date(), category: category, text: text, isError: isError)
        nextID += 1
        stored.append(entry)
        if stored.count > keep + 500 { stored.removeFirst(stored.count - keep) }
        written += 1
        let rewrite = written > keep
        if rewrite { written = 0 }
        let snapshot = rewrite ? stored : []
        // Queued while still locked, so writes reach the file in the order
        // the entries were added.
        defer { lock.unlock() }
        queue.async {
            if rewrite {
                // Now and then the file starts over with only what's kept.
                let lines = snapshot.compactMap { try? JSONEncoder().encode($0) }
                var data = Data()
                for line in lines { data.append(line); data.append(0x0A) }
                try? data.write(to: fileURL, options: .atomic)
            } else if var line = try? JSONEncoder().encode(entry) {
                line.append(0x0A)
                if let handle = try? FileHandle(forWritingTo: fileURL) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: line)
                    try? handle.close()
                } else {
                    try? line.write(to: fileURL)
                }
            }
        }
    }

    /// Oldest first.
    static var entries: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        stored.removeAll()
        queue.async { try? FileManager.default.removeItem(at: fileURL) }
    }

    /// The entries as text to paste, oldest first, under a line about the
    /// phone and Musa's version.
    @MainActor
    static func text(_ entries: [Entry]) -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let device = UIDevice.current
        let header = "Musa \(version) (\(build)), \(device.model), iOS \(device.systemVersion), \(entries.count) entries"
        return ([header] + entries.map(\.line)).joined(separator: "\n")
    }

    private static func loadFile() -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        let lines = data.split(separator: 0x0A)
        // Only the kept lines are read. A file that grew over several
        // launches, each too short to start it over, is cut back now.
        let kept = lines.suffix(keep)
        if lines.count > keep {
            var trimmed = Data()
            for line in kept { trimmed.append(contentsOf: line); trimmed.append(0x0A) }
            try? trimmed.write(to: fileURL, options: .atomic)
        }
        return kept.compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }
}
