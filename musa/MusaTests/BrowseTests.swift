import XCTest
@testable import Musa

/// Recent searches, Home's section order, the Updates cutoff, and what the
/// session recorder and network tap keep. Nothing here uses the network or
/// the Keychain.
final class BrowseTests: XCTestCase {
    // MARK: - Helpers

    private func track(_ id: String) -> Track {
        Track(
            id: id, title: "Track \(id)", version: nil, artists: [], album: nil, duration: 180,
            isrc: nil, explicit: false, mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
        )
    }

    /// Runs with the recent searches set to the given stored values, and puts
    /// the values from before back.
    @MainActor
    private func withStoredSearches(entries: Data?, old: [String]?, _ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let keys = ["search.history.entries", "search.history"]
        let before = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, before) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        for key in keys { defaults.removeObject(forKey: key) }
        if let entries { defaults.set(entries, forKey: keys[0]) }
        if let old { defaults.set(old, forKey: keys[1]) }
        try body()
    }

    /// Runs with a new recording and deletes it afterwards. Skips when this
    /// device already has one.
    private func withRecording(_ body: (SessionLog) throws -> Void) throws {
        let log = SessionLog.shared
        try XCTSkipIf(log.status.id != nil, "This device has a recording that the test would replace.")
        log.start(header: ["app": "test"])
        defer { log.discard() }
        try body(log)
    }

    /// The recorded entries of one kind. Musa itself runs as the test host
    /// and may add entries of its own.
    private func recorded(_ log: SessionLog, kind: String) throws -> [[String: Any]] {
        let data = try XCTUnwrap(log.contents())
        return try data.split(separator: 0x0A).map { line in
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
        }.filter { $0["kind"] as? String == kind }
    }

    // MARK: - Recent searches

    @MainActor
    func testBlankSearchesAreNotKept() {
        withStoredSearches(entries: nil, old: nil) {
            let history = SearchHistory()
            history.add("")
            history.add(" \n\t ")
            XCTAssertTrue(history.entries.isEmpty)
        }
    }

    @MainActor
    func testTheSameSearchIsKeptOnceAndMovesUp() {
        withStoredSearches(entries: nil, old: nil) {
            let history = SearchHistory()
            history.add("Abba")
            history.add("Björk")
            history.add("  ABBA ")
            XCTAssertEqual(history.entries, [.query("ABBA"), .query("Björk")])
        }
    }

    @MainActor
    func testRecentSearchesStopAtThirty() {
        withStoredSearches(entries: nil, old: nil) {
            let history = SearchHistory()
            for index in 0..<45 { history.add("query \(index)") }
            XCTAssertEqual(history.entries.count, 30)
            XCTAssertEqual(history.entries.first, .query("query 44"))
            XCTAssertEqual(history.entries.last, .query("query 15"))
        }
    }

    @MainActor
    func testAnOpenedResultReplacesItsText() {
        withStoredSearches(entries: nil, old: nil) {
            let history = SearchHistory()
            history.add("daft")
            history.add(.track(track("1")), foundWith: "Daft ")
            history.add(.track(track("1")), foundWith: "")
            XCTAssertEqual(history.entries, [.track(track("1"))])
        }
    }

    @MainActor
    func testRecentSearchesSurviveARelaunch() {
        withStoredSearches(entries: nil, old: ["from 0.6"]) {
            let history = SearchHistory()
            XCTAssertEqual(history.entries, [.query("from 0.6")])
            history.add("🎧 \"quoted\"")
            XCTAssertEqual(SearchHistory().entries, [.query("🎧 \"quoted\""), .query("from 0.6")])
            // Cleared searches don't come back from the 0.6 key.
            history.clear()
            XCTAssertTrue(SearchHistory().entries.isEmpty)
        }
    }

    @MainActor
    func testDamagedRecentSearchesAreDropped() {
        withStoredSearches(entries: Data("not json".utf8), old: nil) {
            XCTAssertTrue(SearchHistory().entries.isEmpty)
        }
    }

    // MARK: - Home and Updates

    func testHomeSectionOrderHasEverySectionOnce() {
        XCTAssertEqual(HomeSection.order(from: nil), HomeSection.allCases)
        XCTAssertEqual(HomeSection.order(from: []), HomeSection.allCases)
        let order = HomeSection.order(from: ["artists", "gone", "artists", "recent"])
        XCTAssertEqual(Array(order.prefix(2)), [.artists, .recent])
        XCTAssertEqual(order.count, HomeSection.allCases.count)
        XCTAssertEqual(Set(order), Set(HomeSection.allCases))
    }

    /// Release dates are compared as text, so the day must be Gregorian and
    /// padded with zeros.
    @MainActor
    func testDayString() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 12)))
        XCTAssertEqual(UpdatesStore.dayString(date), "2026-03-05")
        XCTAssertLessThan(UpdatesStore.dayString(date), "2026-10-01")
    }

    // MARK: - Session file

    func testEntriesAreOneLineEach() throws {
        try withRecording { log in
            log.write("test", ["text": "two\nlines \u{2028} 🎧 \"quoted\" /slash"])
            log.write("test")
            // Not a JSON value: left out, without a crash.
            log.write("test", ["bad": Date()])
            log.write("test", ["bad": Double.nan])
            let entries = try recorded(log, kind: "test")
            XCTAssertEqual(entries.count, 2)
            XCTAssertEqual(entries.first?["text"] as? String, "two\nlines \u{2028} 🎧 \"quoted\" /slash")
            XCTAssertNotNil(entries.first?["t"] as? Double)
            let start = try XCTUnwrap(try recorded(log, kind: "start").first)
            XCTAssertEqual(start["id"] as? String, log.status.id)
        }
    }

    func testEntriesFromManyThreadsStayWhole() throws {
        try withRecording { log in
            DispatchQueue.concurrentPerform(iterations: 400) { log.write("test", ["n": $0]) }
            let numbers = try recorded(log, kind: "test").compactMap { $0["n"] as? Int }
            XCTAssertEqual(numbers.sorted(), Array(0..<400))
        }
    }

    func testAStoppedRecordingKeepsItsFileAndTakesNoMore() throws {
        try withRecording { log in
            log.write("test")
            log.stop()
            log.write("test")
            XCTAssertFalse(log.isRecording)
            XCTAssertNotNil(log.status.id)
            XCTAssertEqual(try recorded(log, kind: "test").count, 1)
            log.discard()
            XCTAssertNil(log.contents())
            XCTAssertEqual(log.status, SessionLog.Status())
        }
    }

    /// The next launch takes the number from there and doesn't read the file.
    func testTheNumberOfLinesIsSavedWhenARecordingEnds() throws {
        let key = "developer.session.lines"
        try withRecording { log in
            log.write("test")
            log.write("test")
            XCTAssertNil(UserDefaults.standard.object(forKey: key))
            log.stop()
            let lines = try XCTUnwrap(log.contents()).split(separator: 0x0A).count
            XCTAssertGreaterThanOrEqual(lines, 3)
            XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Int, lines)
            log.discard()
            XCTAssertNil(UserDefaults.standard.object(forKey: key))
        }
    }

    func testARecordingStopsAtTheSizeLimit() throws {
        try withRecording { log in
            let big = String(repeating: "a", count: SessionLog.maxBytes / 4)
            for _ in 0..<5 { log.write("test", ["text": big]) }
            // Waits for the writes.
            let size = try XCTUnwrap(log.contents()).count
            XCTAssertLessThanOrEqual(size, SessionLog.maxBytes)
            XCTAssertFalse(log.isRecording)
            XCTAssertNotNil(log.status.stopReason)
        }
    }

    // MARK: - Secrets

    func testHeadersAreNotRecorded() throws {
        try withRecording { log in
            var request = URLRequest(url: try XCTUnwrap(URL(string: "https://openapi.tidal.com/v2/made-up?x=1")))
            request.setValue("Bearer made-up-secret", forHTTPHeaderField: "Authorization")
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json", "Set-Cookie": "made-up-secret"]
            )
            log.recordHTTP(request: request, requestBody: Data([0xFF, 0x00]), response: response, data: Data("{}".utf8), error: nil, started: Date())
            let text = String(decoding: try XCTUnwrap(log.contents()), as: UTF8.self)
            XCTAssertFalse(text.contains("made-up-secret"))
            let entry = try XCTUnwrap(try recorded(log, kind: "http").first { ($0["url"] as? String)?.contains("/v2/made-up") == true })
            XCTAssertEqual(entry["body"] as? String, "{}")
            XCTAssertEqual(entry["requestBodyBase64"] as? String, Data([0xFF, 0x00]).base64EncodedString())
            XCTAssertEqual(entry["status"] as? Int, 200)
        }
    }

    func testTheTapLeavesLoginsAndCoversAlone() throws {
        try XCTSkipIf(TestMode.isOn)
        func taps(_ url: String) throws -> Bool {
            NetworkTap.canInit(with: URLRequest(url: try XCTUnwrap(URL(string: url))))
        }
        // Nothing passes through the tap while no session is recorded.
        if !SessionLog.shared.isRecording {
            XCTAssertFalse(try taps("https://openapi.tidal.com/v2/tracks"))
        }
        try withRecording { _ in
            XCTAssertTrue(try taps("https://openapi.tidal.com/v2/tracks?x=1"))
            XCTAssertTrue(try taps("https://api.tidal.com/v1/users/1/subscription"))
            for url in [
                "https://auth.tidal.com/v1/oauth2/token",
                "https://api.tidal.com/v1/sessions",
                "https://api.tidal.com/v1/sessions?countryCode=FI",
                "https://et.tidal.com/api/events",
                "https://ec.tidal.com/api/event-batch",
                "https://resources.tidal.com/images/a.jpg",
                "https://openapi.tidal.com.example.org/v2",
                "file:///tmp/a",
            ] {
                XCTAssertFalse(try taps(url), url)
            }
        }
    }

    func testStatsAddresses() throws {
        let defaults = UserDefaults.standard
        defer {
            NetworkTap.setStatsAddresses([
                defaults.string(forKey: "stats.homeAddress") ?? "http://192.168.1.72:5007",
                defaults.string(forKey: "stats.remoteAddress") ?? "http://100.77.136.80:5007",
            ])
        }
        NetworkTap.setStatsAddresses(["http://stats.test:5007", "", "not an address"])
        XCTAssertTrue(NetworkTap.isStats(try XCTUnwrap(URL(string: "http://stats.test:5007/api/stats?x=1"))))
        XCTAssertFalse(NetworkTap.isStats(try XCTUnwrap(URL(string: "http://stats.test:5007/api/debug/sessions/a"))))
        XCTAssertFalse(NetworkTap.isStats(try XCTUnwrap(URL(string: "http://other.test:5007/api/stats"))))
        NetworkTap.setStatsAddresses([])
        XCTAssertFalse(NetworkTap.isStats(try XCTUnwrap(URL(string: "http://stats.test:5007/api/stats"))))
    }

    // MARK: - Test mode

    func testTestModeIsOffWithoutItsEnvironment() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["MUSA_FAKE_TIDAL"] != nil)
        XCTAssertFalse(TestMode.isOn)
        XCTAssertNil(TestMode.session)
        XCTAssertNil(TestMode.statsAddress)
        XCTAssertNil(TestMode.statsToken)
    }

    func testRedirectKeepsPathAndQuery() throws {
        let server = try XCTUnwrap(URL(string: "http://127.0.0.1:8765"))
        let url = try XCTUnwrap(URL(string: "https://openapi.tidal.com/v2/a%2Fb?filter%5Bquery%5D=a%2Bb%26c&x=%C3%A4"))
        XCTAssertEqual(
            TestMode.redirect(url, to: server)?.absoluteString,
            "http://127.0.0.1:8765/openapi.tidal.com/v2/a%2Fb?filter%5Bquery%5D=a%2Bb%26c&x=%C3%A4"
        )
        XCTAssertTrue(NetworkTap.isRedirected("auth.tidal.com"))
        XCTAssertTrue(NetworkTap.isRedirected("tidal.com"))
        XCTAssertFalse(NetworkTap.isRedirected("resources.tidal.com"))
        XCTAssertFalse(NetworkTap.isRedirected("nottidal.com"))
    }
}
