import Foundation
import os

/// Sees the requests that go through URLSession.shared and
/// URLSession.uncached. While a session is
/// recorded, it writes Tidal's answers into it. In test mode it sends Tidal
/// requests to the fake Tidal server instead. It never records auth.tidal.com,
/// whose answers hold the login tokens, nor the request headers, which hold
/// the token too. Images from resources.tidal.com and images.tidal.com pass by untouched.
final class NetworkTap: URLProtocol {
    private static let handledKey = "io.github.tobiazi.musa.networkTap"

    /// Runs the requests this class takes over. It must not be
    /// URLSession.shared, or the requests would come back here.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private var forwardedTask: URLSessionDataTask?
    /// The URL loading system wants its client called on the thread that
    /// started loading, and not at all after stopLoading.
    private var clientThread: Thread?
    private var clientModes: [String] = [RunLoop.Mode.default.rawValue]
    private var stopped = false

    private final class Delivery: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    @objc private func deliver(_ delivery: Delivery) {
        guard !stopped else { return }
        delivery.run()
    }

    /// The hosts of the musa-stats addresses, whose answers a session keeps
    /// too, so the replay shows the same stats. StatsConnection sets them.
    private static let statsHosts = OSAllocatedUnfairLock(initialState: Set<String>())

    static func setStatsAddresses(_ addresses: [String]) {
        let hosts = Set(addresses.compactMap { URL(string: $0)?.host() })
        statsHosts.withLock { $0 = hosts }
    }

    /// A musa-stats request worth keeping. Sending the session itself isn't.
    static func isStats(_ url: URL) -> Bool {
        guard let host = url.host() else { return false }
        return statsHosts.withLock { $0.contains(host) } && !url.path.hasPrefix("/api/debug")
    }

    static func install() {
        URLProtocol.registerClass(NetworkTap.self)
    }

    /// The API hosts whose answers a session keeps.
    static func isRecorded(_ host: String) -> Bool {
        host == "openapi.tidal.com" || host == "api.tidal.com"
    }

    /// The hosts that test mode sends to the fake Tidal server.
    static func isRedirected(_ host: String) -> Bool {
        (host == "tidal.com" || host.hasSuffix(".tidal.com")) && host != "resources.tidal.com" && host != "images.tidal.com"
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard URLProtocol.property(forKey: handledKey, in: request) == nil,
              let host = request.url?.host()
        else { return false }
        if TestMode.isOn { return isRedirected(host) }
        guard SessionLog.shared.isRecording else { return false }
        // The sessions answer holds Tidal's session id, which a recording
        // must not keep.
        if request.url?.path() == "/v1/sessions" { return false }
        return isRecorded(host) || (request.url.map(isStats) ?? false)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let forwarded = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        URLProtocol.setProperty(true, forKey: Self.handledKey, in: forwarded)
        // Inside a URLProtocol the body arrives as a stream. Read it once, so
        // it can be both sent and recorded.
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
        forwarded.httpBodyStream = nil
        forwarded.httpBody = body
        if let server = TestMode.tidalServer, let url = request.url, let redirected = TestMode.redirect(url, to: server) {
            forwarded.url = redirected
        }
        let original = request
        let started = Date()
        clientThread = Thread.current
        clientModes = [RunLoop.current.currentMode?.rawValue ?? RunLoop.Mode.default.rawValue]
        forwardedTask = Self.session.dataTask(with: forwarded as URLRequest) { [weak self] data, response, error in
            guard let self else { return }
            let delivery = Delivery { [weak self] in
                guard let self else { return }
                if let error {
                    self.client?.urlProtocol(self, didFailWithError: error)
                } else {
                    if let response {
                        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    }
                    if let data, !data.isEmpty {
                        self.client?.urlProtocol(self, didLoad: data)
                    }
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            }
            if let thread = self.clientThread {
                self.perform(#selector(self.deliver(_:)), on: thread, with: delivery, waitUntilDone: false, modes: self.clientModes)
            } else {
                delivery.run()
            }
            Self.logOutcome(original, response: response as? HTTPURLResponse, error: error, started: started)
            if !TestMode.isOn {
                // Plays sent to musa-stats aren't needed to replay a session.
                let isStats = original.url.map(Self.isStats) ?? false
                SessionLog.shared.recordHTTP(
                    request: original,
                    requestBody: isStats ? nil : body,
                    response: response as? HTTPURLResponse,
                    data: data,
                    error: error,
                    started: started
                )
            }
        }
        forwardedTask?.resume()
    }

    /// Failed requests and error answers go into the app log, without the
    /// query, which can hold tokens.
    private static func logOutcome(_ request: URLRequest, response: HTTPURLResponse?, error: Error?, started: Date) {
        guard let url = request.url else { return }
        if let error = error as? URLError, error.code == .cancelled { return }
        let status = response?.statusCode ?? 0
        guard error != nil || !(200..<400).contains(status) else { return }
        let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        let what = "\(request.httpMethod ?? "GET") \(url.host() ?? "")\(url.path())"
        let outcome = error.map { "failed: \($0.localizedDescription)" } ?? "answered \(status)"
        AppLog.error(.network, "\(what) \(outcome) in \(milliseconds) ms")
    }

    override func stopLoading() {
        stopped = true
        forwardedTask?.cancel()
    }

    private static func read(_ stream: InputStream) -> Data {
        var data = Data()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
