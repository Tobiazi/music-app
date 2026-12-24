import Foundation
import os

/// The file of a recorded session: one JSON object per line, each with a
/// `kind` and `t`, the seconds since the recording started. The first line is
/// the `start` entry with the phone's screen and Musa's settings. Safe to use
/// from any thread; the file is written on its own queue.
///
/// The format is in musa/uitest/README.md.
final class SessionLog: @unchecked Sendable {
    static let shared = SessionLog()

    struct Status: Equatable {
        var isRecording = false
        var id: String?
        var started: Date?
        var lines = 0
        var bytes = 0
        /// Why the recording stopped by itself, such as reaching the size limit.
        var stopReason: String?
    }

    /// A recording stops by itself at this size.
    static let maxBytes = 150 * 1024 * 1024

    static let folder: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "Musa/Session", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    static var fileURL: URL { folder.appending(path: "session.jsonl") }

    private let state = OSAllocatedUnfairLock(initialState: Status())
    private let queue = DispatchQueue(label: "io.github.tobiazi.musa.session-log")
    /// Only used on `queue`.
    private var handle: FileHandle?

    private enum Keys {
        static let id = "developer.session.id"
        static let started = "developer.session.started"
        /// False once the recording stopped. The id stays, so a stopped
        /// recording can still be sent after Musa was closed.
        static let isRecording = "developer.session.isRecording"
        /// The number of lines in the file of a stopped recording, so a launch
        /// doesn't read the file to count them.
        static let lines = "developer.session.lines"
    }

    private init() {
        // A recording that was on when Musa quit goes on in the same file,
        // and a stopped one can still be sent.
        let defaults = UserDefaults.standard
        guard let id = defaults.string(forKey: Keys.id),
              let started = defaults.object(forKey: Keys.started) as? Date,
              let handle = try? FileHandle(forWritingTo: Self.fileURL)
        else { return }
        let bytes = (try? handle.seekToEnd()).map { Int($0) } ?? 0
        let isRecording = defaults.object(forKey: Keys.isRecording) as? Bool ?? true
        if isRecording {
            self.handle = handle
        } else {
            try? handle.close()
        }
        // A recording that was on is always counted: Musa may have been stopped
        // before it could save the number.
        let known = isRecording ? nil : defaults.object(forKey: Keys.lines) as? Int
        state.withLock { $0 = Status(isRecording: isRecording, id: id, started: started, lines: known ?? 0, bytes: bytes) }
        guard known == nil else { return }
        queue.async { [self] in
            // Counted a megabyte at a time: the file can be 150 MB.
            var lines = 0
            if let reader = try? FileHandle(forReadingFrom: Self.fileURL) {
                while let chunk = try? reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                    lines += chunk.count(of: 0x0A)
                }
                try? reader.close()
            }
            let isRecording = state.withLock {
                $0.lines += lines
                return $0.isRecording
            }
            if !isRecording { saveLines() }
        }
    }

    /// Called on `queue`, after the last line of a recording. Not for one that
    /// was discarded or replaced meanwhile.
    private func saveLines() {
        let status = state.withLock { $0 }
        guard !status.isRecording, status.id != nil else { return }
        UserDefaults.standard.set(status.lines, forKey: Keys.lines)
    }

    static let stoppedBySizeNotification = Notification.Name("io.github.tobiazi.musa.sessionLogFull")

    var status: Status { state.withLock { $0 } }
    var isRecording: Bool { state.withLock { $0.isRecording } }

    /// Starts a new recording, replacing the last one.
    func start(header: [String: Any]) {
        let started = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let id = formatter.string(from: started)
        queue.sync {
            try? handle?.close()
            FileManager.default.createFile(atPath: Self.fileURL.path, contents: nil)
            handle = try? FileHandle(forWritingTo: Self.fileURL)
        }
        state.withLock { $0 = Status(isRecording: true, id: id, started: started) }
        UserDefaults.standard.set(id, forKey: Keys.id)
        UserDefaults.standard.set(started, forKey: Keys.started)
        UserDefaults.standard.set(true, forKey: Keys.isRecording)
        UserDefaults.standard.removeObject(forKey: Keys.lines)
        write("start", header.merging(["id": id], uniquingKeysWith: { $1 }))
    }

    /// Stops recording and keeps the file, so it can still be sent.
    func stop(reason: String? = nil) {
        queue.sync {
            try? handle?.close()
            handle = nil
        }
        state.withLock {
            $0.isRecording = false
            $0.stopReason = reason
        }
        UserDefaults.standard.set(false, forKey: Keys.isRecording)
        queue.sync { saveLines() }
    }

    /// Stops recording and deletes the file.
    func discard() {
        stop()
        queue.sync { try? FileManager.default.removeItem(at: Self.fileURL) }
        state.withLock { $0 = Status() }
        for key in [Keys.id, Keys.started, Keys.isRecording, Keys.lines] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// The file as it is now, whole lines only.
    func contents() -> Data? {
        queue.sync { try? Data(contentsOf: Self.fileURL) }
    }

    /// Adds an entry. Values must be JSON types.
    func write(_ kind: String, _ fields: [String: Any] = [:]) {
        guard let started = state.withLock({ $0.isRecording ? $0.started : nil }) else { return }
        var entry = fields
        entry["kind"] = kind
        entry["t"] = (Date().timeIntervalSince(started) * 1000).rounded() / 1000
        guard JSONSerialization.isValidJSONObject(entry),
              var line = try? JSONSerialization.data(withJSONObject: entry, options: [.withoutEscapingSlashes])
        else { return }
        line.append(0x0A)
        queue.async { [self] in
            guard let handle else { return }
            if state.withLock({ $0.bytes }) + line.count > Self.maxBytes {
                // Already on the queue, so this can't call stop().
                try? handle.close()
                self.handle = nil
                state.withLock {
                    $0.isRecording = false
                    $0.stopReason = "The recording reached 150 MB and stopped. Send it, then start a new one."
                }
                UserDefaults.standard.set(false, forKey: Keys.isRecording)
                saveLines()
                // So the red dot and Settings show it stopped.
                DispatchQueue.main.async { NotificationCenter.default.post(name: Self.stoppedBySizeNotification, object: nil) }
                return
            }
            do {
                try handle.write(contentsOf: line)
                state.withLock {
                    $0.lines += 1
                    $0.bytes += line.count
                }
            } catch {
                return
            }
        }
    }

    /// An answer from Tidal. Bodies that are text are kept as text, others in base64.
    func recordHTTP(request: URLRequest, requestBody: Data?, response: HTTPURLResponse?, data: Data?, error: Error?, started: Date) {
        guard isRecording, let url = request.url else { return }
        var fields: [String: Any] = [
            "method": request.httpMethod ?? "GET",
            "url": url.absoluteString,
            "ms": Int(Date().timeIntervalSince(started) * 1000),
        ]
        if let response {
            fields["status"] = response.statusCode
            if let type = response.value(forHTTPHeaderField: "Content-Type") { fields["contentType"] = type }
        }
        if let error { fields["error"] = error.localizedDescription }
        if let requestBody, !requestBody.isEmpty { fields.merge(Self.encode(requestBody, as: "requestBody")) { $1 } }
        if let data, !data.isEmpty { fields.merge(Self.encode(data, as: "body")) { $1 } }
        write("http", fields)
    }

    private static func encode(_ data: Data, as key: String) -> [String: Any] {
        if let text = String(data: data, encoding: .utf8) { return [key: text] }
        return [key + "Base64": data.base64EncodedString()]
    }
}

private extension Data {
    func count(of byte: UInt8) -> Int {
        // Several times quicker than going through the Data itself.
        withUnsafeBytes { $0.reduce(0) { $0 + ($1 == byte ? 1 : 0) } }
    }
}
