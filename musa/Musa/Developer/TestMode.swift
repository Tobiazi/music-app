import Foundation

/// Settings for running Musa in the iOS Simulator against a recorded session,
/// read from the launch environment. The UI replay test in CI sets them. On
/// the phone none are set, and Musa runs as usual.
enum TestMode {
    private static let environment = ProcessInfo.processInfo.environment

    /// The fake Tidal server, such as http://127.0.0.1:8765. Requests to
    /// Tidal's API hosts go there, with the host as the first part of the path.
    static let tidalServer: URL? = environment["MUSA_FAKE_TIDAL"].flatMap { URL(string: $0) }

    static var isOn: Bool { tidalServer != nil }

    /// A login for the recorded user that never expires, so the simulator
    /// needs neither the Keychain nor a real token.
    static var session: TidalSession? {
        guard isOn else { return nil }
        return TidalSession(
            accessToken: "replay",
            refreshToken: "replay",
            expiresAt: .distantFuture,
            userId: Int(environment["MUSA_USER_ID"] ?? "") ?? 0,
            countryCode: environment["MUSA_COUNTRY"] ?? "FI"
        )
    }

    /// The musa-stats address and token on the CI machine.
    static var statsAddress: String? { isOn ? environment["MUSA_STATS_ADDRESS"] : nil }
    static var statsToken: String? { isOn ? environment["MUSA_STATS_TOKEN"] : nil }

    /// "https://openapi.tidal.com/v2/tracks?x=1" becomes
    /// "http://127.0.0.1:8765/openapi.tidal.com/v2/tracks?x=1".
    static func redirect(_ url: URL, to server: URL) -> URL? {
        guard let host = url.host(),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = URLComponents(url: server, resolvingAgainstBaseURL: false)
        else { return nil }
        components.scheme = target.scheme
        components.host = target.host
        components.port = target.port
        components.percentEncodedPath = "/" + host + components.percentEncodedPath
        return components.url
    }
}
