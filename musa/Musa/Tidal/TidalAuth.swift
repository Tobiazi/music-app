import Foundation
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

    init() {
        if let session = TestMode.session {
            self.session = session
            return
        }
        if let data = Keychain.load(account: Self.keychainAccount) {
            session = try? JSONDecoder().decode(TidalSession.self, from: data)
        }
    }

    var isLoggedIn: Bool { session != nil }

    func startLogin() async throws -> DeviceAuthorization {
        let (data, status) = try await Self.postForm(Self.deviceURL, [
            "client_id": TidalClient.id,
            "scope": TidalClient.scope,
        ])
        guard status == 200 else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        return try JSONDecoder().decode(DeviceAuthorization.self, from: data)
    }

    /// Polls until the user approves the code on link.tidal.com, then stores the session.
    func finishLogin(_ auth: DeviceAuthorization) async throws {
        let deadline = Date().addingTimeInterval(auth.expiresIn)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(max(auth.interval, 1)))
            let (data, status) = try await Self.postForm(Self.tokenURL, [
                "client_id": TidalClient.id,
                "client_secret": TidalClient.secret,
                "device_code": auth.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                "scope": TidalClient.scope,
            ])
            if status == 200 {
                let token = try JSONDecoder().decode(TokenResponse.self, from: data)
                try await store(token, previousRefreshToken: nil)
                pollMessage = nil
                return
            }
            // Like tidalapi: keep polling on any error except an expired code.
            let error = (try? JSONDecoder().decode(OAuthError.self, from: data))?.error ?? "HTTP \(status)"
            if error == "expired_token" { break }
            pollMessage = error
        }
        throw TidalError.loginExpired
    }

    func logout() {
        refreshTask?.cancel()
        refreshTask = nil
        session = nil
        Keychain.delete(account: Self.keychainAccount)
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
        let (data, status) = try await Self.postForm(Self.tokenURL, [
            "client_id": TidalClient.id,
            "client_secret": TidalClient.secret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])
        guard status == 200 else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        try await store(token, previousRefreshToken: refreshToken)
        return token.accessToken
    }

    private func store(_ token: TokenResponse, previousRefreshToken: String?) async throws {
        guard let refreshToken = token.refreshToken ?? previousRefreshToken else {
            throw TidalError.unexpected("Tidal returned no refresh token.")
        }
        // The user id and country come from the same endpoint tidalapi uses.
        var request = URLRequest(url: Self.sessionsURL)
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        let info = try JSONDecoder().decode(SessionInfo.self, from: data)
        // A refresh that ends after logging out, or after logging in again,
        // mustn't bring the old session back.
        if let previousRefreshToken, session?.refreshToken != previousRefreshToken || Task.isCancelled {
            throw TidalError.notLoggedIn
        }

        let newSession = TidalSession(
            accessToken: token.accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(token.expiresIn),
            userId: info.userId,
            countryCode: info.countryCode
        )
        session = newSession
        Keychain.save(try JSONEncoder().encode(newSession), account: Self.keychainAccount)
    }

    private static func postForm(_ url: URL, _ fields: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = fields
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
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
