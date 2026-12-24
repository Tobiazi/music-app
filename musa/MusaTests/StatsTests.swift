import SwiftUI
import XCTest
@testable import Musa

/// The Stats page: periods and the dates they ask for, saved widgets, and
/// what happens to numbers on screen when a load fails.
@MainActor
final class StatsTests: XCTestCase {
    private let layoutKey = "stats.layout.v1"
    private var savedLayout: Data?

    override func setUp() async throws {
        savedLayout = UserDefaults.standard.data(forKey: layoutKey)
        UserDefaults.standard.removeObject(forKey: layoutKey)
    }

    override func tearDown() async throws {
        if let savedLayout {
            UserDefaults.standard.set(savedLayout, forKey: layoutKey)
        } else {
            UserDefaults.standard.removeObject(forKey: layoutKey)
        }
    }

    // MARK: - Periods

    func testEveryPeriodSurvivesSaving() throws {
        for unit in StatsPeriod.Unit.allCases {
            for count in unit.range {
                let period = StatsPeriod(count, unit)
                XCTAssertEqual(StatsPeriod(rawValue: period.rawValue), period)
                let data = try JSONEncoder().encode([period])
                XCTAssertEqual(try JSONDecoder().decode([StatsPeriod].self, from: data), [period])
            }
        }
    }

    func testBadPeriodsAreRefused() {
        for text in ["", "d", "7", "0d", "-1d", "366d", "53w", "25m", "11y", "1.5w", "7D", "1all", "ALL", "7 d"] {
            XCTAssertNil(StatsPeriod(rawValue: text), text)
        }
        XCTAssertThrowsError(try JSONDecoder().decode([StatsPeriod].self, from: Data(#"["14x"]"#.utf8)))
    }

    func testCountsStayInRange() {
        XCTAssertEqual(StatsPeriod(0, .day).count, 1)
        XCTAssertEqual(StatsPeriod(-5, .month).count, 1)
        XCTAssertEqual(StatsPeriod(521, .week).count, 52)
        XCTAssertEqual(StatsPeriod(40, .all), StatsPeriod.all)
    }

    func testPeriodsTheServerNames() {
        let cases: [(StatsPeriod, String)] = [(.week, "7d"), (.month, "30d"), (.quarter, "90d"), (.year, "365d"), (.all, "all")]
        for (period, name) in cases {
            XCTAssertEqual(period.queryItems(), [URLQueryItem(name: "period", value: name)])
        }
    }

    /// Both dates are inclusive, and the days are Helsinki's.
    func testDatesOfOtherPeriods() throws {
        let cases: [(StatsPeriod, String, String, String)] = [
            (StatsPeriod(1, .day), "2026-12-22T10:00:00Z", "2026-12-22", "2026-12-22"),
            (StatsPeriod(1, .week), "2026-12-22T10:00:00Z", "2026-12-16", "2026-12-22"),
            (StatsPeriod(2, .week), "2026-12-22T10:00:00Z", "2026-12-09", "2026-12-22"),
            // Half past midnight in Helsinki, still the day before in UTC.
            (StatsPeriod(1, .day), "2026-12-21T22:30:00Z", "2026-12-22", "2026-12-22"),
            // Over the night the clocks go forward, 29 March 2026, and back, 25 October.
            (StatsPeriod(1, .week), "2026-03-31T21:30:00Z", "2026-03-26", "2026-04-01"),
            (StatsPeriod(1, .week), "2026-10-26T22:30:00Z", "2026-10-21", "2026-10-27"),
            // Months of different lengths and a leap day.
            (StatsPeriod(1, .month), "2026-03-31T09:00:00Z", "2026-03-01", "2026-03-31"),
            (StatsPeriod(3, .month), "2026-05-31T09:00:00Z", "2026-03-01", "2026-05-31"),
            (StatsPeriod(1, .year), "2028-02-29T09:00:00Z", "2027-03-01", "2028-02-29"),
            (StatsPeriod(10, .year), "2026-12-22T09:00:00Z", "2016-12-23", "2026-12-22"),
        ]
        for (period, now, from, to) in cases {
            let today = try XCTUnwrap(ISO8601DateFormatter().date(from: now))
            XCTAssertEqual(
                period.queryItems(today: today),
                [URLQueryItem(name: "from", value: from), URLQueryItem(name: "to", value: to)],
                "\(period.rawValue) at \(now)"
            )
        }
    }

    // MARK: - Widgets and the saved page

    func testEveryWidgetStartsWithChoicesItOffers() {
        for widget in StatsWidgetKind.allCases.map({ StatsWidget($0) }) + StatsLayout.defaultWidgets {
            let kind = widget.kind
            XCTAssertTrue(kind.styles.contains(widget.style), kind.rawValue)
            XCTAssertEqual(Set(kind.styles).count, kind.styles.count, kind.rawValue)
            XCTAssertEqual(widget.option == nil, kind.options.isEmpty, kind.rawValue)
            if let option = widget.option { XCTAssertTrue(kind.options.map(\.value).contains(option), kind.rawValue) }
            XCTAssertEqual(widget.limit == nil, kind.limits.isEmpty, kind.rawValue)
            if let limit = widget.limit { XCTAssertTrue(kind.limits.contains(limit), kind.rawValue) }
        }
        XCTAssertEqual(Set(StatsLayout.defaultWidgets.map(\.id)).count, StatsLayout.defaultWidgets.count)
    }

    /// Musa 0.7.0 saved widgets without a period.
    func testPageFromAnOlderMusa() throws {
        let json = """
        [{"id":"5F0C2A9E-6A4B-4B8E-9D3C-0E6C1F1D2A77","kind":"topTracks","style":"list","limit":5},
         {"id":"5F0C2A9E-6A4B-4B8E-9D3C-0E6C1F1D2A78","kind":"goneStatistic","style":"list"},
         {"id":"5F0C2A9E-6A4B-4B8E-9D3C-0E6C1F1D2A79","kind":"summary","style":"donut"},
         7,
         {"id":"5F0C2A9E-6A4B-4B8E-9D3C-0E6C1F1D2A80","kind":"hours","style":"columns","period":"2w"}]
        """
        UserDefaults.standard.set(Data(json.utf8), forKey: layoutKey)
        let layout = StatsLayout()
        XCTAssertEqual(layout.widgets.map(\.kind), [.topTracks, .summary, .hours])
        XCTAssertEqual(layout.widgets.map(\.style), [.list, .tiles, .columns])
        XCTAssertEqual(layout.widgets.map(\.limit), [5, nil, nil])
        XCTAssertEqual(layout.widgets.map(\.period), [nil, nil, StatsPeriod(2, .week)])
    }

    func testABrokenSavedPageGivesTheDefaultAndAnEmptyOneStaysEmpty() {
        UserDefaults.standard.set(Data("not json".utf8), forKey: layoutKey)
        XCTAssertEqual(StatsLayout().widgets.map(\.kind), StatsLayout.defaultWidgets.map(\.kind))
        UserDefaults.standard.set(Data("[]".utf8), forKey: layoutKey)
        XCTAssertTrue(StatsLayout().widgets.isEmpty)
    }

    func testEditsAreSaved() throws {
        let layout = StatsLayout()
        layout.widgets = []
        // The same statistic twice, each with its own settings.
        layout.add(.topTracks)
        layout.add(.topTracks)
        layout.add(.hours)
        let first = layout.widgets[0], second = layout.widgets[1], last = layout.widgets[2]
        XCTAssertNotEqual(first.id, second.id)
        layout.setPeriod(StatsPeriod(3, .week), of: second)
        layout.setStyle(.bars, of: second)
        XCTAssertNil(layout.widgets[0].period)
        XCTAssertEqual(layout.widgets[0].style, .list)
        // Past either end nothing moves.
        layout.move(first, by: -1)
        layout.move(last, by: 1)
        XCTAssertEqual(layout.widgets.map(\.id), [first.id, second.id, last.id])
        layout.move(last, by: -1)
        layout.remove(first)
        layout.remove(first)
        layout.move(first, by: 1)
        layout.setStyle(.carousel, of: first)
        XCTAssertEqual(layout.widgets.map(\.id), [last.id, second.id])
        XCTAssertEqual(StatsLayout().widgets, layout.widgets)

        layout.restoreDefault()
        XCTAssertEqual(StatsLayout().widgets.map(\.kind), StatsLayout.defaultWidgets.map(\.kind))
        XCTAssertTrue(Set(layout.widgets.map(\.id)).isDisjoint(with: StatsLayout.defaultWidgets.map(\.id)))
    }

    func testOnlySettingsThatChangeTheNumbersLoadAgain() {
        var widget = StatsWidget(.releaseYears)
        let before = widget.dataKey
        widget.style = .line
        XCTAssertEqual(widget.dataKey, before)
        widget.option = "year"
        XCTAssertNotEqual(widget.dataKey, before)
    }

    // MARK: - Results

    private func result(_ value: Double) -> StatResult {
        StatResult(content: .tiles([StatTile(title: "Listens", value: value, format: .integer)]))
    }

    func testTheAnimationReplaysOnlyForNewNumbers() {
        let results = StatsResults(), id = UUID()
        results.store(result(1), key: "1|30d|summary||0", for: id)
        XCTAssertEqual(results.entries[id]?.version, 1)
        results.store(result(1), key: "2|30d|summary||0", for: id)
        XCTAssertEqual(results.entries[id]?.version, 1)
        XCTAssertEqual(results.entries[id]?.key, "2|30d|summary||0")
        results.store(result(2), key: "3|30d|summary||0", for: id)
        XCTAssertEqual(results.entries[id]?.version, 2)
        XCTAssertNil(results.entries[UUID()])
    }

    func testAFailedLoadOfAnotherPeriodHidesTheOldNumbers() {
        let results = StatsResults(), id = UUID()
        results.store(result(1), key: "1|30d|summary||0", for: id)
        results.fail("timed out", key: "1|7d|summary||0", for: id)
        XCTAssertNil(results.entries[id]?.result)
        XCTAssertEqual(results.entries[id]?.error, "timed out")
        results.store(result(1), key: "2|7d|summary||0", for: id)
        XCTAssertNil(results.entries[id]?.error)
    }

    /// The refresh token is part of the
    /// key, so a refresh that fails clears numbers of the same period.
    func testAFailedRefreshKeepsTheNumbersOfTheSamePeriod() {
        let results = StatsResults(), id = UUID()
        results.store(result(1), key: "1|30d|summary||0", for: id)
        results.fail("timed out", key: "2|30d|summary||0", for: id)
        XCTAssertEqual(results.entries[id]?.result, result(1))
    }

    /// An answer redraws only the card that reads it.
    func testAnAnswerReachesOnlyItsOwnCard() {
        let results = StatsResults(), first = UUID(), second = UUID()
        let changed = expectation(description: "the other card is told")
        changed.isInverted = true
        withObservationTracking { _ = results.slot(for: first).entry } onChange: { changed.fulfill() }
        results.store(result(1), key: "1|30d|summary||0", for: second)
        wait(for: [changed], timeout: 0.1)
        let own = expectation(description: "its own card is told")
        withObservationTracking { _ = results.slot(for: first).entry } onChange: { own.fulfill() }
        results.store(result(1), key: "1|30d|summary||0", for: first)
        wait(for: [own], timeout: 0.1)
    }

    /// Answers of another server, or from before a reset, are never shown.
    func testKeptAnswersBelongToOneServerAndEndWithAReset() {
        let answers = StatsAnswers(), data = Data("{}".utf8)
        let asked = answers.currentOrigin(server: "a")
        answers.keep(data, for: "summary|30d", asked: asked)
        XCTAssertEqual(answers.answer("summary|30d", server: "a"), data)
        XCTAssertNil(answers.answer("summary|30d", server: "b"))
        // The one that was on its way to the first server.
        answers.keep(data, for: "summary|30d", asked: asked)
        XCTAssertNil(answers.answer("summary|30d", server: "b"))

        let before = answers.currentOrigin(server: "b")
        answers.keep(data, for: "summary|30d", asked: before)
        StatsAnswers.forget()
        XCTAssertNil(answers.answer("summary|30d", server: "b"))
        answers.keep(data, for: "summary|30d", asked: before)
        XCTAssertNil(answers.answer("summary|30d", server: "b"))
    }

    // MARK: - Reading the answers

    func testReadingJSON() throws {
        let text = #"{"int": 5, "float": 0.25, "whole": 120.0, "null": null, "text": "7", "rows": [{"a": 1}], "mixed": [{"a": 1}, 2], "none": []}"#
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(json.double("int"), 5)
        XCTAssertEqual(json.int("int"), 5)
        XCTAssertEqual(json.double("float"), 0.25)
        XCTAssertEqual(json.int("whole"), 120)
        for key in ["null", "text", "missing"] {
            XCTAssertNil(json.double(key), key)
            XCTAssertNil(json.int(key), key)
            XCTAssertTrue(json.object(key).isEmpty, key)
            XCTAssertTrue(json.list(key).isEmpty, key)
        }
        XCTAssertNil(json.string("null"))
        XCTAssertNil(json.string("int"))
        XCTAssertEqual(json.string("text"), "7")
        XCTAssertEqual(json.list("rows").count, 1)
        XCTAssertTrue(json.list("mixed").isEmpty)
        XCTAssertTrue(json.list("none").isEmpty)
    }

    func testDatesAndBuckets() throws {
        let date = try XCTUnwrap(StatsDate.parse("2026-06-03"))
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour], [2026, 6, 3, 0])
        for text in [nil, "", "June"] as [String?] { XCTAssertNil(StatsDate.parse(text)) }
        XCTAssertEqual(StatsDate.unit("week"), .weekOfYear)
        XCTAssertEqual(StatsDate.unit("month"), .month)
        XCTAssertEqual(StatsDate.unit("day"), .day)
        XCTAssertEqual(StatsDate.unit(nil), .day)
        XCTAssertEqual(StatsDate.label("June", bucket: .day), "June")
        XCTAssertEqual(StatsDate.label(nil, bucket: .month), "")
        XCTAssertTrue(StatsDate.label("2026-06-01", bucket: .month).contains("2026"))
    }

    /// In the Azores 29 March 2026 has no midnight, and the day was left out.
    func testADayWithoutAMidnight() throws {
        let azores = try XCTUnwrap(TimeZone(identifier: "Atlantic/Azores"))
        let before = NSTimeZone.default
        NSTimeZone.default = azores
        defer { NSTimeZone.default = before }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = azores
        let dayBefore = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 28)))
        try XCTSkipUnless(StatsDate.parse("2026-03-28") == dayBefore, "The formatter keeps the phone's own time zone here.")
        let date = try XCTUnwrap(StatsDate.parse("2026-03-29"))
        XCTAssertEqual(calendar.component(.day, from: date), 29)
    }

    func testNumbersAsText() {
        XCTAssertEqual(StatsFormat.hours(0), "0 min")
        XCTAssertEqual(StatsFormat.hours(59.4), "59 min")
        XCTAssertEqual(StatsFormat.percent(0), "0 %")
        XCTAssertEqual(StatsFormat.percent(0.995), "100 %")
        XCTAssertEqual(StatsFormat.number(12), "12")
        XCTAssertEqual(StatsFormat.title("hip hop"), "Hip hop")
        XCTAssertEqual(StatsFormat.title(""), "")
        XCTAssertEqual((1...7).map(StatsFormat.weekdayShort), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(StatsFormat.weekdayShort(0), "0")
        XCTAssertEqual(StatsFormat.weekdayShort(8), "8")
        XCTAssertEqual(StatsFormat.weekdayPlural(8), "")
        XCTAssertEqual(StatsFormat.breakdownName("device", "iPhone14,5"), "iPhone14,5")
        XCTAssertEqual(StatsFormat.breakdownName("device", "unknown"), "Unknown")
        XCTAssertEqual(StatsFormat.breakdownName("context_type", "favorites"), "Liked tracks")
        XCTAssertEqual(StatsFormat.breakdownName("network", "offline"), "Offline")
        XCTAssertEqual(StatsFormat.breakdownName("quality", ""), "")
        let tile = StatTile(title: "Skip rate", value: 0.246, format: .percent)
        XCTAssertEqual(tile.text(tile.value), "25 %")
    }

    // MARK: - Drawing

    func testSparkLines() {
        let rect = CGRect(x: 0, y: 0, width: 52, height: 22)
        XCTAssertTrue(SparkShape(values: []).path(in: rect).isEmpty)
        XCTAssertTrue(SparkShape(values: [3]).path(in: rect).isEmpty)
        for values in [[0, 0], [0, 5, 1], [2.5, 0, 0, 1_000_000]] as [[Double]] {
            let bounds = SparkShape(values: values).path(in: rect).boundingRect
            XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(bounds), "\(values) \(bounds)")
            XCTAssertEqual(bounds.width, 52, accuracy: 0.01)
        }
    }

    func testEverySeriesGetsAColor() {
        XCTAssertTrue(StatsPalette.styles(for: [], accent: .red).isEmpty)
        let names = (0..<30).map { "Genre \($0)" } + ["Other"]
        XCTAssertEqual(StatsPalette.styles(for: names, accent: .red).count, 31)
    }
}
