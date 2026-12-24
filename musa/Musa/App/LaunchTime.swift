import Foundation

/// Measures how long a launch takes, for a line in the log: from the start
/// of `MusaApp.init` until the main page appears.
@MainActor
enum LaunchTime {
    private static var began: ContinuousClock.Instant?
    /// How long the process had run by then. Nil when iOS had started it
    /// ahead of time, since the wait before the launch would count too.
    private static var beforeInit: Duration?

    /// The first line of the launch.
    static func begin() {
        // iOS sets it only when it prepares the app before anyone opens it.
        if ProcessInfo.processInfo.environment["ActivePrewarm"] == nil { beforeInit = processAge() }
        began = ContinuousClock.now
    }

    /// Notes the time once. Later calls, such as after a new login, do nothing.
    static func firstPageAppeared() {
        guard let start = began else { return }
        began = nil
        let sinceInit = ContinuousClock.now - start
        if let text = Self.line(sinceInit: sinceInit, beforeInit: beforeInit) { AppLog.note(.app, text) }
    }

    /// Nil for a time that no launch takes: Musa was started in the
    /// background, as for a play command, and opened later.
    nonisolated static func line(sinceInit: Duration, beforeInit: Duration?) -> String? {
        guard sinceInit < .seconds(20) else { return nil }
        var text = "First page after \(milliseconds(sinceInit)) ms"
        if let beforeInit { text += ", \(milliseconds(beforeInit + sinceInit)) ms after the process started" }
        return text
    }

    nonisolated private static func milliseconds(_ time: Duration) -> Int { Int((time / .milliseconds(1)).rounded()) }

    private static func processAge() -> Duration? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        let age = Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1_000_000
        return age > 0 ? .seconds(age) : nil
    }
}
