import XCTest
@testable import Musa

/// Getting a new token when the old one ran out. The answers are made up, so
/// nothing here asks Tidal.
@MainActor
final class TidalAuthTests: XCTestCase {
    /// Tidal's part. It can hold back what it says about the account.
    private actor Tidal {
        private(set) var refreshes = 0
        private(set) var sessionReads = 0
        private var country = "FI"
        private var isHeld = false
        private var refreshIsHeld = false
        private var sendsRefreshToken = true

        func set(country: String) { self.country = country }
        func hold(_ held: Bool) { isHeld = held }
        func holdRefresh(_ held: Bool) { refreshIsHeld = held }
        func keepsRefreshToken() { sendsRefreshToken = false }

        func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let url = try XCTUnwrap(request.url)
            let text: String
            if url.path() == "/v1/sessions" {
                sessionReads += 1
                while isHeld { try await Task.sleep(for: .milliseconds(5)) }
                text = #"{"sessionId":"x","userId":7,"countryCode":"\#(country)"}"#
            } else {
                refreshes += 1
                let count = refreshes
                while refreshIsHeld { try await Task.sleep(for: .milliseconds(5)) }
                let refreshToken = sendsRefreshToken ? #","refresh_token":"refresh \#(count)""# : ""
                text = #"{"access_token":"token \#(count)","expires_in":3600\#(refreshToken)}"#
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(text.utf8), response)
        }
    }

    private let tidal = Tidal()
    private var auth: TidalAuth!

    override func setUp() async throws {
        let session = TidalSession(accessToken: "old", refreshToken: "refresh 0", expiresAt: .distantPast, userId: 7, countryCode: "FI")
        auth = TidalAuth(session: session) { [tidal] in try await tidal.answer($0) }
    }

    override func tearDown() async throws {
        await tidal.hold(false)
        await tidal.holdRefresh(false)
        // Also takes the made-up login out of the Keychain.
        auth?.logout()
        auth = nil
    }

    private func settle(until condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testTheTokenDoesNotWaitForTheCountry() async throws {
        await tidal.hold(true)
        let token = try await auth.validAccessToken()
        XCTAssertEqual(token, "token 1")
        XCTAssertEqual(auth.session?.refreshToken, "refresh 1")
        XCTAssertEqual(auth.session?.countryCode, "FI")
        XCTAssertEqual(auth.session?.userId, 7)
        XCTAssertGreaterThan(auth.session?.expiresAt.timeIntervalSinceNow ?? 0, 3000)
        // Good for the next request too.
        let next = try await auth.validAccessToken()
        XCTAssertEqual(next, "token 1")
        let refreshes = await tidal.refreshes
        XCTAssertEqual(refreshes, 1)
    }

    func testANewCountryArrivesLaterAndChangesNothingElse() async throws {
        await tidal.set(country: "SE")
        await tidal.hold(true)
        let token = try await auth.validAccessToken()
        try await settle { await tidal.sessionReads == 1 }
        // Refused meanwhile, so the token must stay marked as run out.
        auth.invalidate(token: token)
        await tidal.hold(false)
        try await settle { auth.session?.countryCode == "SE" }
        XCTAssertEqual(auth.session?.countryCode, "SE")
        XCTAssertEqual(auth.session?.expiresAt, .distantPast)
        XCTAssertEqual(auth.session?.refreshToken, "refresh 1")
        let next = try await auth.validAccessToken()
        XCTAssertEqual(next, "token 2")
    }

    func testALogoutWhileTheCountryLoadsStays() async throws {
        await tidal.set(country: "SE")
        await tidal.hold(true)
        _ = try await auth.validAccessToken()
        try await settle { await tidal.sessionReads == 1 }
        auth.logout()
        await tidal.hold(false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(auth.session)
    }

    func testALogoutDuringTheRefreshStays() async throws {
        await tidal.holdRefresh(true)
        let auth = try XCTUnwrap(auth)
        let request = Task { try await auth.validAccessToken() }
        try await settle { await tidal.refreshes == 1 }
        auth.logout()
        await tidal.holdRefresh(false)
        let result = await request.result
        XCTAssertThrowsError(try result.get())
        XCTAssertNil(auth.session)
    }

    func testRequestsAtTheSameTimeShareARefresh() async throws {
        let auth = try XCTUnwrap(auth)
        async let first = auth.validAccessToken()
        async let second = auth.validAccessToken()
        let tokens = try await [first, second]
        XCTAssertEqual(tokens, ["token 1", "token 1"])
        let refreshes = await tidal.refreshes
        XCTAssertEqual(refreshes, 1)
    }

    func testTheRefreshTokenStaysWhenTidalSendsNone() async throws {
        await tidal.keepsRefreshToken()
        _ = try await auth.validAccessToken()
        XCTAssertEqual(auth.session?.refreshToken, "refresh 0")
    }
}
