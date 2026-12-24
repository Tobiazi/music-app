import Foundation
import UIKit
import Observation

/// Tokens and account details from a Tidal device login. Stored in the Keychain.
struct TidalSession: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userId: Int
    var countryCode: String
}

/// Response of auth.tidal.com/v1/oauth2/device_authorization.
struct DeviceAuthorization: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationUriComplete: String
    let expiresIn: Double
    let interval: Double

    /// Tidal returns "link.tidal.com/ABCDE" without a scheme.
    var loginURL: URL? {
        let raw = verificationUriComplete
        return URL(string: raw.hasPrefix("http") ? raw : "https://" + raw)
    }
}

enum TidalError: LocalizedError {
    case http(Int, String)
    case notLoggedIn
    case loginExpired
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case let .http(status, body): "Tidal answered \(status): \(body.prefix(300))"
        case .notLoggedIn: "Not logged in to Tidal."
        case .loginExpired: "The login code expired. Start the login again."
        case let .unexpected(what): what
        }
    }
}

/// Device login with the same client and requests as tidalapi.
@MainActor
@Observable
final class TidalAuth {
    private(set) var session: TidalSession?
    /// Last error from the login poll, shown while waiting.
    private(set) var pollMessage: String?

    private static let keychainAccount = "tidal-session"
    private static let deviceURL = URL(string: "https://auth.tidal.com/v1/oauth2/device_authorization")!
    private static let tokenURL = URL(string: "https://auth.tidal.com/v1/oauth2/token")!
    private static let sessionsURL = URL(string: "https://api.tidal.com/v1/sessions")!

    private var refreshTask: Task<String, Error>?
    /// Asks for the account's country after a refresh.
    @ObservationIgnored private var countryTask: Task<Void, Never>?

    /// Answers a request in Tidal's place, for tests.
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    @ObservationIgnored private let transport: Transport?

    /// Tests give a login and the answers. Musa takes the login from the Keychain.
    init(session given: TidalSession? = nil, transport: Transport? = nil) {
        self.transport = transport
        TidalAPI.tokenRefused = { [weak self] token in
            Task { @MainActor in self?.invalidate(token: token) }
        }
        if let given {
            session = given
            return
        }
        if let session = TestMode.session {
            self.session = session
            return
        }
        if let data = Keychain.load(account: Self.keychainAccount) {
            session = try? JSONDecoder().decode(TidalSession.self, from: data)
            if let session { AccountData.remember(session.userId) }
        } else if Keychain.isLocked(account: Self.keychainAccount) {
            // Started before the first unlock, as for a play command after a
            // restart: the login is there, but readable only after unlocking.
            unlockObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.session == nil, let data = Keychain.load(account: Self.keychainAccount) {
                        self.session = try? JSONDecoder().decode(TidalSession.self, from: data)
                        if let session = self.session { AccountData.remember(session.userId) }
                    }
                    if let observer = self.unlockObserver { NotificationCenter.default.removeObserver(observer) }
                    self.unlockObserver = nil
                }
            }
        }
    }

    @ObservationIgnored private var unlockObserver: NSObjectProtocol?

    var isLoggedIn: Bool { session != nil }

    func startLogin() async throws -> DeviceAuthorization {
        let (data, status) = try await postForm(Self.deviceURL, [
            "client_id": TidalClient.id,
            "scope": TidalClient.scope,
        ])
        guard status == 200 else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        return try JSONDecoder().decode(DeviceAuthorization.self, from: data)
    }

    /// Polls until the user approves the code on link.tidal.com, then stores the session.
    func finishLogin(_ auth: DeviceAuthorization) async throws {
        pollMessage = nil
        let deadline = Date().addingTimeInterval(auth.expiresIn)
        var interval = max(auth.interval, 1)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(interval))
            let answer: (Data, Int)
            do {
                answer = try await postForm(Self.tokenURL, [
                    "client_id": TidalClient.id,
                    "client_secret": TidalClient.secret,
                    "device_code": auth.deviceCode,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    "scope": TidalClient.scope,
                ])
            } catch let error as URLError where error.code != .cancelled {
                // Musa is in the background while the code is approved in
                // Safari, and a request open then may fail.
                pollMessage = error.localizedDescription
                continue
            }
            let (data, status) = answer
            if status == 200 {
                let token = try JSONDecoder().decode(TokenResponse.self, from: data)
                try await store(token)
                pollMessage = nil
                return
            }
            // Like tidalapi: keep polling on any error except an expired code.
            let error = (try? JSONDecoder().decode(OAuthError.self, from: data))?.error ?? "HTTP \(status)"
            if error == "expired_token" { break }
            // OAuth asks for a longer wait between polls.
            if error == "slow_down" { interval += 5 }
            pollMessage = error
        }
        throw TidalError.loginExpired
    }

    func logout() {
        refreshTask?.cancel()
        refreshTask = nil
        countryTask?.cancel()
        countryTask = nil
        session = nil
        Keychain.delete(account: Self.keychainAccount)
    }

    /// Tidal refused this token, so the next request gets a new one.
    func invalidate(token: String) {
        guard session?.accessToken == token else { return }
        session?.expiresAt = .distantPast
    }

    /// Returns an access token that is valid for at least another minute.
    func validAccessToken() async throws -> String {
        guard let session else { throw TidalError.notLoggedIn }
        if session.expiresAt.timeIntervalSinceNow > 60 { return session.accessToken }
        if let refreshTask { return try await refreshTask.value }
        let task = Task { try await refresh(using: session.refreshToken) }
        refreshTask = task
        // Not one started after a logout and a new login.
        defer { if refreshTask == task { refreshTask = nil } }
        return try await task.value
    }

    private func refresh(using refreshToken: String) async throws -> String {
        let (data, status) = try await postForm(Self.tokenURL, [
            "client_id": TidalClient.id,
            "client_secret": TidalClient.secret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])
        guard status == 200 else {
            // The login was revoked, such as after a password change. Only a
            // new login helps, so the login screen shows instead of errors.
            let error = (try? JSONDecoder().decode(OAuthError.self, from: data))?.error
            if error == "invalid_grant", session?.refreshToken == refreshToken {
                AppLog.error(.tidal, "Tidal no longer accepts the login, so Musa logged out")
                logout()
                throw TidalError.notLoggedIn
            }
            throw TidalError.http(status, String(decoding: data, as: UTF8.self))
        }
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        // A refresh that ends after logging out, or after logging in again,
        // mustn't bring the old session back.
        guard var renewed = session, renewed.refreshToken == refreshToken, !Task.isCancelled else { throw TidalError.notLoggedIn }
        renewed.accessToken = token.accessToken
        renewed.refreshToken = token.refreshToken ?? refreshToken
        renewed.expiresAt = Date().addingTimeInterval(token.expiresIn)
        session = renewed
        // At once: Tidal may not accept the old refresh token any more.
        Keychain.save(try JSONEncoder().encode(renewed), account: Self.keychainAccount)
        updateCountry(token.accessToken, refreshToken: renewed.refreshToken)
        return token.accessToken
    }

    /// Asks for the account's country without holding up the request that
    /// needed the token. Without an answer the known one stays.
    private func updateCountry(_ accessToken: String, refreshToken: String) {
        countryTask?.cancel()
        countryTask = Task {
            guard let info = try? await sessionInfo(accessToken), !Task.isCancelled,
                  // The session may have a newer token by now, so only the
                  // country changes.
                  var current = session, current.refreshToken == refreshToken, current.countryCode != info.countryCode
            else { return }
            current.countryCode = info.countryCode
            session = current
            if let data = try? JSONEncoder().encode(current) { Keychain.save(data, account: Self.keychainAccount) }
        }
    }

    /// The user id and country, from the same endpoint tidalapi uses.
    private func sessionInfo(_ accessToken: String) async throws -> SessionInfo {
        var request = URLRequest(url: Self.sessionsURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        if let transport {
            (data, response) = try await transport(request)
        } else {
            (data, response) = try await URLSession.uncached.loggedData(for: request)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        return try JSONDecoder().decode(SessionInfo.self, from: data)
    }

    /// Stores a new login.
    private func store(_ token: TokenResponse) async throws {
        guard let refreshToken = token.refreshToken else {
            throw TidalError.unexpected("Tidal returned no refresh token.")
        }
        let info = try await sessionInfo(token.accessToken)
        let newSession = TidalSession(
            accessToken: token.accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(token.expiresIn),
            userId: info.userId,
            countryCode: info.countryCode
        )
        // Before the session, so no page shows the account before this one.
        AccountData.loggedIn(info.userId)
        session = newSession
        Keychain.save(try JSONEncoder().encode(newSession), account: Self.keychainAccount)
    }

    private func postForm(_ url: URL, _ fields: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = fields
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8)
        let data: Data, response: URLResponse
        if let transport {
            (data, response) = try await transport(request)
        } else {
            (data, response) = try await URLSession.uncached.data(for: request)
        }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Double

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

private struct OAuthError: Decodable {
    let error: String
}

private struct SessionInfo: Decodable {
    let userId: Int
    let countryCode: String
}
