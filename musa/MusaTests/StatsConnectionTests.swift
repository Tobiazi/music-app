import XCTest
@testable import Musa

/// How Musa finds the musa-stats address that answers. The servers are made
/// up: no request leaves the test.
@MainActor
final class StatsConnectionTests: XCTestCase {
    /// The hosts home.invalid, remote.invalid and new.invalid.
    private actor Servers {
        /// Seconds until a host answers. One that isn't here never does.
        var delays: [String: Double] = [:]
        var statuses: [String: Int] = [:]
        /// Hosts that refuse the connection at once.
        var refusing: Set<String> = []
        private(set) var requests: [String] = []
        /// Hosts that got a token, and the paths it came with.
        private(set) var tokens: Set<String> = []

        func set(_ delays: [String: Double], statuses: [String: Int] = [:], refusing: Set<String> = []) {
            self.delays = delays
            self.statuses = statuses
            self.refusing = refusing
        }

        func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let url = try XCTUnwrap(request.url)
            let host = String((url.host() ?? "").prefix { $0 != "." })
            requests.append("\(request.httpMethod ?? "GET") \(host)\(url.path())")
            if request.value(forHTTPHeaderField: "Authorization") != nil { tokens.insert(host + url.path()) }
            if refusing.contains(host) { throw URLError(.cannotConnectToHost) }
            guard let delay = delays[host], delay <= request.timeoutInterval else {
                try await Task.sleep(for: .seconds(request.timeoutInterval))
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .seconds(delay))
            let status = statuses[host] ?? 200
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(host.utf8), response)
        }

        func count(_ request: String) -> Int { requests.filter { $0 == request }.count }
    }

    private static let addressKeys = ["stats.homeAddress", "stats.remoteAddress"]
    private var savedAddresses: [String?] = []
    private var savedToken = ""
    private let servers = Servers()
    private var connection: StatsConnection!

    override func setUp() async throws {
        savedAddresses = Self.addressKeys.map { UserDefaults.standard.string(forKey: $0) }
        connection = StatsConnection { [servers] in try await servers.answer($0) }
        savedToken = connection.token
        connection.token = "secret"
        connection.homeAddress = "http://home.invalid:5007"
        connection.remoteAddress = "http://remote.invalid:5007"
    }

    override func tearDown() async throws {
        connection?.token = savedToken
        connection = nil
        for (key, value) in zip(Self.addressKeys, savedAddresses) { UserDefaults.standard.set(value, forKey: key) }
        // Tells the network tap about the saved addresses again.
        _ = StatsConnection()
    }

    private var activeHost: String? { connection.activeBase?.host() }

    private func get(_ path: String = "api/stats") async throws -> String {
        String(decoding: try await connection.data(path), as: UTF8.self)
    }

    private func seconds(_ work: () async throws -> Void) async rethrows -> Double {
        let start = ContinuousClock.now
        try await work()
        return (ContinuousClock.now - start) / .seconds(1)
    }

    func testAtHomeOnlyHomeIsAsked() async throws {
        await servers.set(["home": 0.01, "remote": 0.01])
        _ = try await connection.data("api/plays", method: "POST", body: Data())
        let first = await servers.requests
        XCTAssertEqual(first, ["GET home/health", "POST home/api/plays"])
        XCTAssertEqual(activeHost, "home.invalid")
        // The address is known now.
        _ = try await get()
        let all = await servers.requests
        XCTAssertEqual(all.count, 3)
    }

    /// Away from home the first request used to wait 4 seconds for home.
    func testAwayFromHomeRequestsShareOneQuickSearch() async throws {
        await servers.set(["remote": 0.02])
        let connection = try XCTUnwrap(connection)
        let took = try await seconds {
            async let read = connection.data("api/stats")
            async let play = connection.data("api/plays", method: "POST", body: Data())
            async let other = connection.data("api/other")
            _ = try await (read, play, other)
        }
        XCTAssertLessThan(took, 3)
        XCTAssertEqual(activeHost, "remote.invalid")
        // A play and the token go to the address that answered, and nowhere else.
        let requests = await servers.requests
        XCTAssertEqual(requests.filter { $0.hasPrefix("POST") }, ["POST remote/api/plays"])
        XCTAssertEqual(requests.filter { $0.contains("home") }, ["GET home/health"])
        let tokens = await servers.tokens
        XCTAssertEqual(tokens, ["remote/api/plays"])
    }

    func testAfterLeavingHomeTheOtherAddressIsFound() async throws {
        await servers.set(["home": 0.01, "remote": 0.02])
        _ = try await get()
        await servers.set(["remote": 0.02])
        connection.networkChanged()
        // The Stats page keeps its address until the next request.
        XCTAssertEqual(activeHost, "home.invalid")
        let took = try await seconds { _ = try await get() }
        XCTAssertLessThan(took, 3)
        XCTAssertEqual(activeHost, "remote.invalid")
    }

    func testAnotherNetworkWithTheSameServerAsksOnce() async throws {
        await servers.set(["home": 0.01, "remote": 0.01])
        _ = try await get()
        connection.networkChanged()
        _ = try await get()
        _ = try await get()
        let searches = await servers.count("GET home/health")
        XCTAssertEqual(searches, 2)
        XCTAssertEqual(activeHost, "home.invalid")
    }

    func testHomeTakesOverWhenItAnswersLate() async throws {
        await servers.set(["home": 0.8, "remote": 0.01])
        let answer = try await get()
        XCTAssertEqual(answer, "remote")
        for _ in 0..<300 where activeHost != "home.invalid" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(activeHost, "home.invalid")
    }

    func testWithoutAnyServerTheErrorSaysWhy() async throws {
        await servers.set([:], refusing: ["home", "remote"])
        do {
            _ = try await connection.data("api/plays", method: "POST", body: Data())
            XCTFail("nothing answered")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }
        // The play wasn't sent anywhere, so its upload can try again.
        let requests = await servers.requests
        XCTAssertEqual(requests.sorted(), ["GET home/health", "GET remote/health"])
        XCTAssertNil(connection.activeBase)
    }

    /// The home address allows no reads from outside, so they go to the other one.
    func testReadsThatHomeRefusesGoToTheOtherAddress() async throws {
        await servers.set(["home": 0.01, "remote": 0.01], statuses: ["home": 403])
        let answer = try await get()
        XCTAssertEqual(answer, "remote")
    }

    func testAnErrorOfTheServerIsShown() async throws {
        await servers.set(["home": 0.01, "remote": 0.01], statuses: ["home": 500, "remote": 500])
        do {
            _ = try await get()
            XCTFail("the error got lost")
        } catch StatsError.http(let status, _) {
            XCTAssertEqual(status, 500)
        }
    }

    func testAnAddressChangedDuringTheSearchIsUsed() async throws {
        await servers.set(["remote": 0.3, "new": 0.01])
        let connection = try XCTUnwrap(connection)
        async let first = connection.data("api/stats")
        try await Task.sleep(for: .milliseconds(100))
        connection.homeAddress = "http://new.invalid:5007"
        let second = try await get()
        XCTAssertEqual(second, "new")
        _ = try await first
        XCTAssertEqual(activeHost, "new.invalid")
    }

    func testOneAddressIsAskedAtOnce() async throws {
        await servers.set(["home": 0.01])
        connection.remoteAddress = ""
        _ = try await get()
        let requests = await servers.requests
        XCTAssertEqual(requests, ["GET home/api/stats"])
    }

    func testAPlayWithoutATokenAsksNobody() async throws {
        connection.token = ""
        do {
            _ = try await connection.data("api/plays", method: "POST", body: Data())
            XCTFail("sent without a token")
        } catch StatsError.noToken {
        }
        let requests = await servers.requests
        XCTAssertEqual(requests, [])
    }
}
