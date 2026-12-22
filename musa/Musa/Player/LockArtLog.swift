import Foundation

/// The last things the lock screen artwork did, for Settings and for a
/// recorded session. The lock screen can't be watched from the app, so
/// this is how a clip that never showed can be traced.
enum LockArtLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [String] = []

    static func note(_ text: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        lock.lock()
        entries.append("\(stamp) \(text)")
        if entries.count > 400 { entries.removeFirst(entries.count - 400) }
        lock.unlock()
        SessionLog.shared.write("lockart", ["text": text])
        // Musa's own words for failures. Single words also match song titles.
        let failed = ["Couldn't make", " failed (", " s late, trying again", "No music video for", "didn't start", "H.264 refused"]
            .contains { text.contains($0) }
        failed ? AppLog.error(.lockScreen, text) : AppLog.note(.lockScreen, text)
    }

    /// Newest first.
    static var recent: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.reversed()
    }
}
