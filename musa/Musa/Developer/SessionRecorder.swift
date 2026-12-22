import Foundation
import Observation
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Developer options: records a session of Musa (Tidal's answers, taps,
/// swipes, typed text and screens) and sends it to musa-stats, where a
/// replay test in the iOS Simulator can play it back with screenshots.
@MainActor
@Observable
final class SessionRecorder {
    private(set) var isRecording: Bool
    private(set) var isSending = false
    private(set) var lastResult: String?

    /// The current screen, such as "home > album 123", set by ContentView.
    /// Text typed in Settings isn't recorded, since the stats token is typed there.
    @ObservationIgnored var screen = ""

    @ObservationIgnored private let connection: StatsConnection
    @ObservationIgnored private let auth: TidalAuth
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var sizeObserver: NSObjectProtocol?
    @ObservationIgnored private var lastTextAt: [ObjectIdentifier: String] = [:]

    init(connection: StatsConnection, auth: TidalAuth) {
        self.connection = connection
        self.auth = auth
        isRecording = SessionLog.shared.isRecording
        sizeObserver = NotificationCenter.default.addObserver(
            forName: SessionLog.stoppedBySizeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshStatus() }
        }
        if isRecording {
            observeText()
            // After launch, once the window and its size exist.
            Task { @MainActor [weak self] in
                guard let self else { return }
                SessionLog.shared.write("launch", self.header())
            }
        }
    }

    func start() {
        SessionLog.shared.start(header: header())
        if !screen.isEmpty { SessionLog.shared.write("screen", ["screen": screen]) }
        isRecording = true
        lastResult = nil
        observeText()
    }

    /// Stops recording and sends the session.
    func stopAndSend() async {
        SessionLog.shared.stop()
        isRecording = false
        stopObservingText()
        await send()
    }

    /// Picks up a recording that stopped by itself at the size limit.
    func refreshStatus() {
        let status = SessionLog.shared.status
        if isRecording, !status.isRecording {
            isRecording = false
            stopObservingText()
            lastResult = status.stopReason
        }
    }

    func discard() {
        SessionLog.shared.discard()
        isRecording = false
        stopObservingText()
        lastResult = nil
    }

    /// Sends the session as it is now. A recording keeps going, and sending
    /// it again later replaces the copy on the server.
    func send() async {
        guard !isSending else { return }
        let status = SessionLog.shared.status
        isSending = true
        defer { isSending = false }
        // Read and packed off the main thread: a session can be 150 MB.
        let read = await Task.detached(priority: .userInitiated) { () -> (size: Int, packed: Data?)? in
            guard let data = SessionLog.shared.contents(), !data.isEmpty else { return nil }
            return (data.count, try? (data as NSData).compressed(using: .zlib) as Data)
        }.value
        guard let id = status.id, let read else {
            lastResult = "There is no recording to send."
            return
        }
        do {
            // A short request first, so the long upload goes to the address that answers.
            _ = try await connection.data("health")
            guard let packed = read.packed else { throw StatsError.notConfigured }
            _ = try await connection.data(
                "api/debug/sessions/\(id)",
                method: "POST",
                body: packed,
                contentType: "application/octet-stream",
                headers: ["X-Musa-Compression": "deflate"],
                timeout: 300
            )
            let size = ByteCountFormatter.string(fromByteCount: Int64(read.size), countStyle: .file)
            lastResult = "Sent \(id), \(size), \(status.lines) entries."
        } catch {
            lastResult = "Not sent: \(error.localizedDescription)"
        }
    }

    /// Records the screen when it changes.
    func screenChanged(to screen: String) {
        self.screen = screen
        SessionLog.shared.write("screen", ["screen": screen])
    }

    /// Records the app going to the background and back.
    func phaseChanged(to phase: ScenePhase) {
        let name = switch phase {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
        SessionLog.shared.write("phase", ["phase": name])
    }

    // MARK: - Text

    /// Typed text comes from the fields' notifications, since the keyboard is
    /// a window of its own that the touch recorder doesn't see.
    private func observeText() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [UITextField.textDidChangeNotification, UITextView.textDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let text = (note.object as? UITextField)?.text ?? (note.object as? UITextView)?.text
                let isSecure = (note.object as? UITextField)?.isSecureTextEntry ?? false
                MainActor.assumeIsolated { self?.textChanged(text, isSecure: isSecure) }
            })
        }
        observers.append(center.addObserver(forName: UITextField.textDidEndEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.textEnded() }
        })
    }

    private func stopObservingText() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }

    private func textChanged(_ text: String?, isSecure: Bool) {
        guard !isSecure, !screen.hasPrefix("settings") else { return }
        SessionLog.shared.write("text", ["text": text ?? ""])
    }

    private func textEnded() {
        guard !screen.hasPrefix("settings") else { return }
        SessionLog.shared.write("textEnd")
    }

    // MARK: - Header

    /// The phone's screen and Musa's settings, so the replay can start from
    /// the same state.
    private func header() -> [String: Any] {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        let bounds = window?.bounds ?? scene?.screen.bounds ?? .zero
        let insets = window?.safeAreaInsets ?? .zero
        let info = Bundle.main.infoDictionary ?? [:]
        var header: [String: Any] = [
            "app": info["CFBundleShortVersionString"] as? String ?? "",
            "build": info["CFBundleVersion"] as? String ?? "",
            "system": UIDevice.current.systemVersion,
            "model": Self.modelIdentifier(),
            "width": Double(bounds.width),
            "height": Double(bounds.height),
            "scale": Double(scene?.screen.scale ?? 3),
            "safeArea": [Double(insets.top), Double(insets.left), Double(insets.bottom), Double(insets.right)],
            "timeZone": TimeZone.current.identifier,
            "locale": Locale.current.identifier,
            "date": ISO8601DateFormatter().string(from: Date()),
            "screen": screen,
        ]
        if let session = auth.session {
            header["userId"] = session.userId
            header["countryCode"] = session.countryCode
        }
        if let id = Bundle.main.bundleIdentifier,
           let domain = UserDefaults.standard.persistentDomain(forName: id),
           let data = try? PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0) {
            header["defaults"] = data.base64EncodedString()
        }
        return header
    }

    /// Such as "iPhone14,5" for an iPhone 13.
    private static func modelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

// MARK: - Touches

/// Puts a touch watcher on Musa's window. It records taps, long presses and
/// drags while a session is recorded, and never takes part in them.
struct TouchRecording: UIViewRepresentable {
    func makeUIView(context: Context) -> InstallerView { InstallerView() }
    func updateUIView(_ uiView: InstallerView, context: Context) {}

    final class InstallerView: UIView {
        private let watcher: TouchWatcher = {
            let watcher = TouchWatcher(target: nil, action: nil)
            watcher.cancelsTouchesInView = false
            watcher.delaysTouchesBegan = false
            watcher.delaysTouchesEnded = false
            watcher.delegate = watcher
            return watcher
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watcher.view?.removeGestureRecognizer(watcher)
            window?.addGestureRecognizer(watcher)
        }
    }
}

/// A gesture recognizer that never recognizes: it only watches the touches
/// of the window it's on and writes them into the session.
final class TouchWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var startTime: TimeInterval = 0
    private var points: [[Double]] = []
    private var label: String?

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // One finger only. A second finger ends the watch for this gesture.
        guard SessionLog.shared.isRecording, points.isEmpty, touches.count == 1, let touch = touches.first else {
            points = []
            state = .failed
            return
        }
        startTime = touch.timestamp
        points = [sample(touch)]
        label = Self.label(of: touch.view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, !points.isEmpty else { return }
        // About 30 samples a second is enough to replay a scroll or a swipe.
        if let last = points.last, touch.timestamp - startTime - last[2] < 0.033 { return }
        if points.count < 400 { points.append(sample(touch)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, !points.isEmpty {
            points.append(sample(touch))
            write(cancelled: false)
        }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, !points.isEmpty {
            // A cancelled touch keeps the timestamp of its last move, so the
            // time comes from the clock. A long press that opens a menu ends this way.
            var last = sample(touch)
            last[2] = max(last[2], ProcessInfo.processInfo.systemUptime - startTime)
            points.append(last)
            write(cancelled: true)
        }
        state = .failed
    }

    override func reset() {
        super.reset()
        points = []
        label = nil
    }

    private func sample(_ touch: UITouch) -> [Double] {
        let point = touch.location(in: nil)
        let round = { (value: Double) in (value * 10).rounded() / 10 }
        return [round(point.x), round(point.y), touch.timestamp - startTime]
    }

    private func write(cancelled: Bool) {
        guard let first = points.first, let last = points.last else { return }
        let distance = points.map { hypot($0[0] - first[0], $0[1] - first[1]) }.max() ?? 0
        let duration = (last[2] * 1000).rounded() / 1000
        var fields: [String: Any] = ["x": first[0], "y": first[1], "duration": duration]
        if let label { fields["label"] = label }
        if cancelled { fields["cancelled"] = true }
        if distance < 10 {
            SessionLog.shared.write(duration < 0.5 ? "tap" : "longPress", fields)
        } else {
            fields["points"] = points.map { [$0[0], $0[1], ($0[2] * 1000).rounded() / 1000] }
            SessionLog.shared.write("drag", fields)
        }
    }

    /// The accessibility label of the touched view or the nearest view above
    /// it that has one. SwiftUI views often have none here.
    private static func label(of view: UIView?) -> String? {
        // A field's label can be what's typed in it, such as a token.
        if view is UITextField || view is UITextView { return nil }
        var current = view
        while let view = current {
            if let label = view.accessibilityLabel, !label.isEmpty { return label }
            if let id = view.accessibilityIdentifier, !id.isEmpty { return id }
            current = view.superview
        }
        return nil
    }
}
