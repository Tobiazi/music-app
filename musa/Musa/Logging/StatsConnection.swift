import Foundation
import Observation

enum StatsError: LocalizedError {
    case notConfigured
    case noToken
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "No musa-stats address is set. Add one in Settings, Stats server."
        case .noToken: "No musa-stats token is set. Add it in Settings, Stats server."
        case .http(401, _): "musa-stats refused the token. It must match token.txt next to server.py on the server, which has 43 characters."
        case let .http(status, body): "musa-stats answered \(status): \(body.prefix(200))"
        }
    }
}

/// How Musa reaches musa-stats: the home address first, then the Tailscale
/// address. The address that answered last is tried first next time. While
/// that isn't known, and after a change of network, both are asked for a sign
/// of life first, so a request doesn't wait for one that is out of reach.
@MainActor
@Observable
final class StatsConnection {
    var homeAddress: String {
        didSet {
            UserDefaults.standard.set(homeAddress, forKey: Keys.home)
            NetworkTap.setStatsAddresses([homeAddress, remoteAddress])
            // A changed address is used now, even while the old one answers.
            if homeAddress != oldValue { activeBase = nil }
        }
    }

    var remoteAddress: String {
        didSet {
            UserDefaults.standard.set(remoteAddress, forKey: Keys.remote)
            NetworkTap.setStatsAddresses([homeAddress, remoteAddress])
            if remoteAddress != oldValue { activeBase = nil }
        }
    }

    /// The upload token from token.txt on the server. Stored in the Keychain.
    /// Spaces and line breaks are removed, since a pasted token often brings one along.
    var token: String {
        didSet {
            let clean = Self.clean(token)
            if clean != token { token = clean }
            Keychain.save(Data(token.utf8), account: Keys.token)
        }
    }

    private(set) var activeBase: URL?

    /// Sends the requests. Tests answer them themselves.
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    @ObservationIgnored private let transport: Transport

    private enum Keys {
        static let home = "stats.homeAddress"
        static let remote = "stats.remoteAddress"
        static let token = "stats-token"
    }

    init(transport: @escaping Transport = { try await URLSession.uncached.data(for: $0) }) {
        self.transport = transport
        let defaults = UserDefaults.standard
        homeAddress = TestMode.statsAddress ?? defaults.string(forKey: Keys.home) ?? ""
        remoteAddress = TestMode.isOn ? "" : defaults.string(forKey: Keys.remote) ?? ""
        // The simulator in CI has no Keychain entitlement, so the token comes
        // from the launch environment there.
        token = TestMode.statsToken ?? Self.clean(Keychain.load(account: Keys.token).map { String(decoding: $0, as: UTF8.self) } ?? "")
        NetworkTap.setStatsAddresses([homeAddress, remoteAddress])
        // A token that was read says that the Keychain is open.
        if !TestMode.isOn, token.isEmpty, Keychain.isLocked(account: Keys.token) {
            // Started before the first unlock: the token and the addresses
            // can be read only after it.
            LockedFile.whenUnlocked { [weak self] in self?.loadAfterUnlock() }
        }
    }

    private func loadAfterUnlock() {
        let defaults = UserDefaults.standard
        if homeAddress.isEmpty, let saved = defaults.string(forKey: Keys.home) { homeAddress = saved }
        if remoteAddress.isEmpty, let saved = defaults.string(forKey: Keys.remote) { remoteAddress = saved }
        if token.isEmpty, let saved = Keychain.load(account: Keys.token) { token = String(decoding: saved, as: UTF8.self) }
    }

    private static func clean(_ text: String) -> String {
        text.filter { !$0.isWhitespace }
    }

    /// The stats web page, at the address that answered last.
    var pageURL: URL? { activeBase ?? URL(string: homeAddress) }

    /// Both addresses as one text, to tell the answers of two servers apart.
    var addresses: String { homeAddress + " " + remoteAddress }

    private var candidates: [URL] {
        var list: [URL] = []
        for url in [activeBase, URL(string: homeAddress), URL(string: remoteAddress)].compactMap({ $0 }) where !list.contains(url) {
            list.append(url)
        }
        return list
    }

    // MARK: - Finding the address

    /// Goes up with every change of the network path.
    @ObservationIgnored private var networkVersion = 0
    /// The version on which `activeBase` was found.
    @ObservationIgnored private var probedVersion = -1

    /// The search that is running, which requests at the same time share.
    private struct Probe {
        let bases: [URL]
        let version: Int
        let task: Task<Error?, Never>
    }

    @ObservationIgnored private var probe: Probe?

    /// The next request looks again which address answers. Until then the
    /// Stats page keeps the address it has.
    func networkChanged() { networkVersion += 1 }

    /// Finds the address to send to when it isn't known. Gives an error when
    /// neither answered, and nil when one did or the usual order should be tried.
    private func findAddress() async -> Error? {
        let bases = candidates, version = networkVersion
        guard bases.count > 1, activeBase == nil || probedVersion != version else { return nil }
        if let probe, probe.bases == bases, probe.version == version { return await probe.task.value }
        let task = Task { await race(bases, version: version) }
        probe = Probe(bases: bases, version: version, task: task)
        let error = await task.value
        if probe?.task == task { probe = nil }
        return error
    }

    private enum Answer {
        case ok
        /// The server is there, but something is wrong with it.
        case refused
        case failed(Error)
    }

    /// Asks every address for `/health` and takes the first that answers. Only
    /// that small question goes to more than one address: it needs no token
    /// and changes nothing on the server.
    private func race(_ bases: [URL], version: Int) async -> Error? {
        let (answers, report) = AsyncStream.makeStream(of: (index: Int, answer: Answer).self)
        var winner: URL?
        for (index, base) in bases.enumerated() {
            Task {
                // The first address gets a head start.
                if index > 0 { try? await Task.sleep(for: .milliseconds(250)) }
                guard winner == nil else { return }
                let answer = await health(base)
                // Not after another change of network, or of the addresses.
                if case .ok = answer, version == networkVersion {
                    if winner == nil, candidates == bases {
                        winner = base
                        activeBase = base
                        probedVersion = version
                    } else if let winner, index == 0, base == URL(string: homeAddress), activeBase == winner {
                        // Home answered late, and it still goes first.
                        activeBase = base
                    }
                }
                report.yield((index: index, answer: answer))
            }
        }
        var left = bases.count
        var lastError: Error?
        var isReachable = false
        for await (index, answer) in answers {
            left -= 1
            switch answer {
            case .ok: return nil
            case .refused: isReachable = true
            case let .failed(error): if index == bases.count - 1 { lastError = error }
            }
            if left == 0 { break }
        }
        return isReachable ? nil : lastError
    }

    private func health(_ base: URL) async -> Answer {
        let request = URLRequest(url: base.appendingPathComponent("health"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        do {
            let (_, response) = try await transport(request)
            return (response as? HTTPURLResponse)?.statusCode == 200 ? .ok : .refused
        } catch {
            return .failed(error)
        }
    }

    // MARK: - Requests

    /// Sends a request to the first address that answers. An HTTP error from a
    /// reachable server is final; only unreachable addresses fall through,
    /// and reads that the server allows from the other address only.
    func data(
        _ path: String,
        query: [URLQueryItem] = [],
        method: String = "GET",
        body: Data? = nil,
        contentType: String = "application/json",
        headers: [String: String] = [:],
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        guard !candidates.isEmpty else { throw StatsError.notConfigured }
        if method != "GET", token.isEmpty { throw StatsError.noToken }
        if let error = await findAddress() { throw error }
        // Only now, since the search puts the address that answered first.
        let bases = candidates
        var lastError: Error = StatsError.notConfigured
        for base in bases {
            guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { continue }
            if !query.isEmpty { components.queryItems = query }
            guard let url = components.url else { continue }
            // A long wait only for the address that answered last: away from
            // home, the home address would otherwise hold every send for it.
            let wait = base == activeBase ? (timeout ?? 8) : min(timeout ?? 4, 8)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: wait)
            request.httpMethod = method
            if method != "GET" {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            for (name, value) in headers {
                request.setValue(value, forHTTPHeaderField: name)
            }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await transport(request)
            } catch {
                lastError = error
                continue
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 403, method == "GET", base != bases.last {
                lastError = StatsError.http(status, String(decoding: data, as: UTF8.self))
                continue
            }
            // Not one that was changed while it answered.
            if candidates.contains(base), activeBase != base { activeBase = base }
            guard (200..<300).contains(status) else {
                throw StatsError.http(status, String(decoding: data, as: UTF8.self))
            }
            return data
        }
        throw lastError
    }

    /// Checks both the address and the token, for the Settings page.
    func test() async -> String {
        do {
            _ = try await data("health")
            guard !token.isEmpty else { return "Reached \(activeBase?.absoluteString ?? "the server"), but no token is set." }
            let body = try JSONSerialization.data(withJSONObject: ["plays": [Any]()])
            _ = try await data("api/plays", method: "POST", body: body)
            return "Connected to \(activeBase?.absoluteString ?? "the server"). The token works."
        } catch {
            return error.localizedDescription
        }
    }
}
