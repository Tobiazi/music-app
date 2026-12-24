import Foundation

/// How far back a statistic looks from today: a number of days, weeks,
/// months or years, or all plays.
struct StatsPeriod: Hashable, Identifiable, Codable {
    enum Unit: String, Codable, CaseIterable, Identifiable {
        case day = "d", week = "w", month = "m", year = "y", all

        var id: String { rawValue }

        var title: String {
            switch self {
            case .day: "Days"
            case .week: "Weeks"
            case .month: "Months"
            case .year: "Years"
            case .all: "All"
            }
        }

        var range: ClosedRange<Int> {
            switch self {
            case .day: 1...365
            case .week: 1...52
            case .month: 1...24
            case .year: 1...10
            case .all: 1...1
            }
        }
    }

    var count: Int
    var unit: Unit

    init(_ count: Int, _ unit: Unit) {
        self.unit = unit
        self.count = unit == .all ? 1 : min(max(count, unit.range.lowerBound), unit.range.upperBound)
    }

    static let week = StatsPeriod(7, .day)
    static let month = StatsPeriod(30, .day)
    static let quarter = StatsPeriod(90, .day)
    static let year = StatsPeriod(365, .day)
    static let all = StatsPeriod(1, .all)

    /// The choices in the page's segmented control.
    static let pageChoices: [StatsPeriod] = [.week, .month, .quarter, .year, .all]
    /// Quick choices in a widget's menu.
    static let widgetChoices: [StatsPeriod] = [
        StatsPeriod(1, .week), StatsPeriod(2, .week), StatsPeriod(3, .week), StatsPeriod(4, .week),
        StatsPeriod(3, .month), StatsPeriod(6, .month), StatsPeriod(1, .year), .all,
    ]

    var id: String { rawValue }

    /// "30d", "2w", "6m", "1y" or "all".
    var rawValue: String { unit == .all ? "all" : "\(count)\(unit.rawValue)" }

    init?(rawValue: String) {
        if rawValue == "all" {
            self = .all
            return
        }
        guard let last = rawValue.last, let unit = Unit(rawValue: String(last)), unit != .all,
              let count = Int(rawValue.dropLast()), unit.range.contains(count)
        else { return nil }
        self.init(count, unit)
    }

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let period = StatsPeriod(rawValue: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown period \(text)"))
        }
        self = period
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// The short title in the page's segmented control.
    var pageTitle: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .quarter: "3 months"
        case .year: "Year"
        case .all: "All"
        default: title
        }
    }

    /// "2 weeks", "30 days" or "All time".
    var title: String {
        switch unit {
        case .day: count == 1 ? "1 day" : "\(count) days"
        case .week: count == 1 ? "1 week" : "\(count) weeks"
        case .month: count == 1 ? "1 month" : "\(count) months"
        case .year: count == 1 ? "1 year" : "\(count) years"
        case .all: "All time"
        }
    }

    /// The query for musa-stats. It names 7d, 30d, 90d, 365d and all itself;
    /// other spans go as a from and to date, both inclusive.
    /// Days end where musa-stats counts them, in Helsinki, so a span such
    /// as 2 weeks ends on the same day as 7d does.
    static let serverCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Helsinki") ?? .current
        return calendar
    }()

    func queryItems(today: Date = .now, calendar: Calendar = StatsPeriod.serverCalendar) -> [URLQueryItem] {
        if self == .all || (unit == .day && [7, 30, 90, 365].contains(count)) {
            return [URLQueryItem(name: "period", value: rawValue)]
        }
        let component: Calendar.Component
        var amount = count
        switch unit {
        case .day: component = .day
        case .week:
            component = .day
            amount = count * 7
        case .month: component = .month
        case .year, .all: component = .year
        }
        let back = calendar.date(byAdding: component, value: -amount, to: today) ?? today
        let from = calendar.date(byAdding: .day, value: 1, to: back) ?? back
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return [URLQueryItem(name: "from", value: formatter.string(from: from)),
                URLQueryItem(name: "to", value: formatter.string(from: today))]
    }
}

// MARK: - What a widget draws

/// Where tapping an item leads.
enum StatLink: Hashable {
    case track(String)
    case artist(ArtistRef)
    case album(AlbumRef)
}

/// One named number, such as a genre and its listens or a track and its plays.
struct StatEntry: Identifiable, Hashable {
    var id: String
    var label: String
    var subtitle: String?
    var value: Double
    var valueText: String
    var imageURL: URL?
    var circle = false
    /// Listens per bucket over the period, for a sparkline.
    var spark: [Double] = []
    var link: StatLink?
    /// The server's share of all listening, for lists that show only the
    /// top items, so a chart's percentages match the list's.
    var share: Double?
}

struct StatPoint: Identifiable, Hashable {
    let date: Date
    let value: Double
    var id: Date { date }
}

/// A named line of values over time.
struct StatSeries: Identifiable, Hashable {
    let name: String
    let points: [StatPoint]
    var id: String { name }
}

struct MixPart: Identifiable, Hashable {
    let name: String
    let share: Double
    var id: String { name }
}

/// The shares of one time bucket, such as one week's genre mix.
struct MixColumn: Identifiable, Hashable {
    let date: Date
    let parts: [MixPart]
    var id: Date { date }
}

struct HeatCell: Identifiable, Hashable {
    let weekday: Int
    let hour: Int
    let minutes: Double
    var id: Int { weekday * 100 + hour }
}

enum TileFormat: Hashable {
    case integer, decimal, percent, minutes, days, hours
}

struct StatTile: Identifiable, Hashable {
    let title: String
    let value: Double
    let format: TileFormat
    var note: String?
    var id: String { title }

    func text(_ value: Double) -> String {
        switch format {
        case .integer: String(format: "%.0f", value)
        case .decimal: String(format: "%.1f", value)
        case .percent: String(format: "%.0f %%", value * 100)
        case .minutes: String(format: "%.0f min", value)
        case .days: String(format: "%.0f d", value)
        case .hours: String(format: "%.1f h", value)
        }
    }
}

enum StatContent: Hashable {
    case tiles([StatTile])
    /// `ordered` entries have a natural order, such as hours, and keep it.
    case entries([StatEntry], ordered: Bool)
    /// `percent` series hold ratios from 0 to 1.
    case series([StatSeries], bucket: Calendar.Component, percent: Bool)
    case mix([MixColumn], names: [String], bucket: Calendar.Component)
    case heatmap([HeatCell])
}

struct StatResult: Hashable {
    var content: StatContent
    var detail: String?
    /// Shown instead of the chart when there is nothing to draw.
    var emptyMessage: String?
}

// MARK: - Loading

/// Fetches and reads the musa-stats endpoints behind each widget. Not on the
/// main actor, so reading an answer never holds up a frame.
struct StatsLoader {
    let connection: StatsConnection
    /// Where answers are kept for the next time.
    var answers: StatsAnswers?
    /// Reads kept answers only and asks the server nothing.
    var readsKept = false

    private struct NothingKept: Error {}

    typealias JSON = [String: Any]

    func load(_ widget: StatsWidget, period: StatsPeriod) async throws -> StatResult {
        let limit = widget.limit ?? widget.kind.defaultLimit ?? 10
        switch widget.kind {
        case .summary: return try await summary(period)
        case .variety: return try await variety(period)
        case .listeningTime: return try await timeline(period, field: "minutes", name: "Minutes")
        case .listensOverTime: return try await timeline(period, field: "listens", name: "Listens")
        case .skipsOverTime: return try await timeline(period, field: "skips", name: "Skips")
        case .heatmap: return try await heatmap(period)
        case .hours: return try await hours(period)
        case .weekdays: return try await weekdays(period)
        case .sessions: return try await sessions(period, option: widget.option ?? "count")
        case .topArtists: return try await top("top-artists", period, limit: limit, kind: .artist)
        case .topTracks: return try await top("top-tracks", period, limit: limit, kind: .track)
        case .topAlbums: return try await top("top-albums", period, limit: limit, kind: .album)
        case .risingTracks: return try await trends(period, group: "tracks", rising: true, limit: limit)
        case .risingArtists: return try await trends(period, group: "artists", rising: true, limit: limit)
        case .coolingArtists: return try await trends(period, group: "artists", rising: false, limit: limit)
        case .onRepeat: return try await onRepeat(period, limit: limit)
        case .topGenres: return try await tags("top-genres", field: "genre", period, limit: limit)
        case .moods: return try await tags("top-moods", field: "mood", period, limit: limit)
        case .genreMix: return try await genreMix(period)
        case .genreRising: return try await genreTrends(period, rising: true, limit: limit)
        case .genreFalling: return try await genreTrends(period, rising: false, limit: limit)
        case .tasteShifts: return try await tasteShifts(period, option: widget.option ?? "both")
        case .genreSwitches: return try await genreSwitches(period, limit: limit)
        case .releaseYears: return try await releaseYears(period, by: widget.option ?? "decade")
        case .tempo: return try await tempo(period)
        case .keys: return try await keys(period, limit: limit)
        case .mainstream: return try await mainstream(period)
        case .discovery: return try await discovery(period)
        case .familiarity: return try await familiarity(period, option: widget.option ?? "listens")
        case .howYouListen: return try await breakdown(period, by: widget.option ?? "quality")
        case .mostSkipped: return try await skipped(period, limit: limit)
        case .skipPositions: return try await skipPositions(period)
        }
    }

    private func fetch(_ name: String, _ period: StatsPeriod, _ params: [String: String] = [:]) async throws -> JSON {
        let params = params.sorted { $0.key < $1.key }
        // The period's name, not its dates, so "2 weeks" is found again tomorrow.
        let id = ([name, period.rawValue] + params.map { "\($0.key)=\($0.value)" }).joined(separator: "|")
        let server = await connection.addresses
        if readsKept {
            guard let data = await answers?.answer(id, server: server),
                  let json = try JSONSerialization.jsonObject(with: data) as? JSON
            else { throw NothingKept() }
            return json
        }
        let asked = await answers?.currentOrigin(server: server)
        let query = period.queryItems() + params.map { URLQueryItem(name: $0.key, value: $0.value) }
        let data = try await connection.data("api/stats/\(name)", query: query)
        guard let json = try JSONSerialization.jsonObject(with: data) as? JSON else {
            throw StatsError.http(200, "The answer was not a JSON object.")
        }
        if let asked { await answers?.keep(data, for: id, asked: asked) }
        return json
    }

    private static let noPlays = "No plays in this period."
    private static let noGenres = "No genres yet. Musa looks them up on Tidal after it sends your plays, so they fill in over the next uploads."
    private static let noDetails = "No track details yet. Musa looks them up on Tidal after it sends your plays."

    // MARK: Overview

    private func summary(_ period: StatsPeriod) async throws -> StatResult {
        async let summaryJSON = fetch("summary", period)
        async let streakJSON = try? fetch("streaks", .all)
        let item = (try await summaryJSON).object("item")
        let streak = (await streakJSON)?.object("item")
        // `try?` hides that the load was cancelled.
        try Task.checkCancellation()
        let previous = item.object("previous")
        func change(_ key: String) -> String? {
            guard let now = item.double(key), let before = previous.double(key), before > 0 else { return nil }
            let percent = Int(((now - before) / before * 100).rounded())
            return percent >= 0 ? "+\(percent) %" : "\(percent) %"
        }
        let skips = item.int("skips") ?? 0
        var tiles = [
            StatTile(title: "Listens", value: item.double("listens") ?? 0, format: .integer, note: change("listens")),
            StatTile(title: "Hours", value: (item.double("minutes") ?? 0) / 60, format: .decimal, note: change("minutes")),
            StatTile(title: "Per day", value: item.double("minutes_per_day") ?? 0, format: .minutes, note: change("minutes_per_day")),
            StatTile(title: "Tracks", value: item.double("tracks") ?? 0, format: .integer, note: change("tracks")),
            StatTile(title: "Artists", value: item.double("artists") ?? 0, format: .integer, note: change("artists")),
            StatTile(title: "Albums", value: item.double("albums") ?? 0, format: .integer, note: change("albums")),
            StatTile(title: "Active days", value: item.double("active_days") ?? 0, format: .integer),
            StatTile(title: "Skip rate", value: item.double("skip_rate") ?? 0, format: .percent, note: skips > 0 ? "\(skips) skips" : nil),
        ]
        if let streak {
            tiles.append(StatTile(title: "Streak", value: streak.double("current_days") ?? 0, format: .days,
                                  note: "Best \(streak.int("longest_days") ?? 0) d"))
        }
        let empty = (item.int("plays") ?? 0) == 0 ? Self.noPlays : nil
        return StatResult(content: .tiles(tiles), emptyMessage: empty)
    }

    private func variety(_ period: StatsPeriod) async throws -> StatResult {
        let item = try await fetch("variety", period).object("item")
        var tiles = [
            StatTile(title: "Tracks", value: item.double("tracks") ?? 0, format: .integer),
            StatTile(title: "Artists", value: item.double("artists") ?? 0, format: .integer),
            StatTile(title: "Genres", value: item.double("genre_count") ?? 0, format: .integer),
            StatTile(title: "Top artist", value: item.double("top_artist_share") ?? 0, format: .percent, note: "of artist listens"),
            StatTile(title: "Top 5 artists", value: item.double("top5_artist_share") ?? 0, format: .percent, note: "of artist listens"),
            StatTile(title: "Per track", value: item.double("repeat_rate") ?? 0, format: .decimal, note: "listens"),
        ]
        if let spread = item.double("diversity") {
            tiles.append(StatTile(title: "Genre spread", value: spread, format: .percent, note: "100 % is even"))
        }
        return StatResult(content: .tiles(tiles), emptyMessage: (item.int("listens") ?? 0) == 0 ? Self.noPlays : nil)
    }

    private func timeline(_ period: StatsPeriod, field: String, name: String) async throws -> StatResult {
        let json = try await fetch("timeline", period, ["bucket": "auto"])
        let bucket = StatsDate.unit(json.string("bucket"))
        let items = json.list("items")
        let points = items.compactMap { row -> StatPoint? in
            guard let date = StatsDate.parse(row.string("t")) else { return nil }
            return StatPoint(date: date, value: row.double(field) ?? 0)
        }
        var detail: String?
        if let best = items.max(by: { ($0.double(field) ?? 0) < ($1.double(field) ?? 0) }), (best.double(field) ?? 0) > 0 {
            let value = best.double(field) ?? 0
            let amount = field == "minutes" ? StatsFormat.hours(value) : "\(Int(value)) \(name.lowercased())"
            detail = "Most on \(StatsDate.label(best.string("t"), bucket: bucket)), \(amount)"
        }
        let played = items.contains { ($0.int("plays") ?? 0) > 0 }
        let empty = points.contains { $0.value > 0 } ? nil
            : (played ? "No \(field == "skips" ? "skips" : "listens") in this period." : Self.noPlays)
        return StatResult(content: .series([StatSeries(name: name, points: points)], bucket: bucket, percent: false),
                          detail: detail, emptyMessage: empty)
    }

    private func heatmap(_ period: StatsPeriod) async throws -> StatResult {
        let cells = try await fetch("heatmap", period).list("items").map {
            HeatCell(weekday: $0.int("weekday") ?? 1, hour: $0.int("hour") ?? 0, minutes: $0.double("minutes") ?? 0)
        }
        var detail: String?
        if let peak = cells.max(by: { $0.minutes < $1.minutes }), peak.minutes > 0 {
            detail = "Most on \(StatsFormat.weekdayPlural(peak.weekday)) around \(peak.hour):00"
        }
        return StatResult(content: .heatmap(cells), detail: detail,
                          emptyMessage: cells.contains { $0.minutes > 0 } ? nil : Self.noPlays)
    }

    private func hours(_ period: StatsPeriod) async throws -> StatResult {
        let rows = try await fetch("hours", period).list("items")
        let entries = rows.map { row in
            let hour = row.int("hour") ?? 0
            return StatEntry(id: "\(hour)", label: "\(hour)", value: row.double("listens") ?? 0,
                             valueText: "\(row.int("listens") ?? 0)")
        }
        let peak = entries.max { $0.value < $1.value }
        let detail = peak.flatMap { $0.value > 0 ? "Most around \($0.label):00" : nil }
        return StatResult(content: .entries(entries, ordered: true), detail: detail,
                          emptyMessage: detail == nil ? Self.noPlays : nil)
    }

    private func weekdays(_ period: StatsPeriod) async throws -> StatResult {
        let rows = try await fetch("weekdays", period).list("items")
        let entries = rows.map { row in
            let day = row.int("weekday") ?? 1
            return StatEntry(id: "\(day)", label: StatsFormat.weekdayShort(day), value: row.double("listens") ?? 0,
                             valueText: "\(row.int("listens") ?? 0)")
        }
        let peak = rows.max { ($0.double("listens") ?? 0) < ($1.double("listens") ?? 0) }
        let detail = peak.flatMap { ($0.double("listens") ?? 0) > 0 ? "Most on \(StatsFormat.weekdayPlural($0.int("weekday") ?? 1))" : nil }
        return StatResult(content: .entries(entries, ordered: true), detail: detail,
                          emptyMessage: detail == nil ? Self.noPlays : nil)
    }

    private func sessions(_ period: StatsPeriod, option: String) async throws -> StatResult {
        let json = try await fetch("sessions", period, ["bucket": "auto"])
        let bucket = StatsDate.unit(json.string("bucket"))
        let field = option == "length" ? "average_minutes" : "sessions"
        let points = json.list("items").compactMap { row -> StatPoint? in
            guard let date = StatsDate.parse(row.string("t")) else { return nil }
            return StatPoint(date: date, value: row.double(field) ?? 0)
        }
        let total = json.int("total") ?? 0
        var detail: String?
        if total > 0 {
            var text = "\(total) sessions, \(StatsFormat.minutes(json.double("average_minutes") ?? 0)) on average"
            if let longest = json.double("longest_minutes"), let date = json.string("longest_date") {
                text += ". The longest was \(StatsFormat.minutes(longest)) on \(StatsDate.label(date, bucket: .day))."
            }
            detail = text
        }
        let name = option == "length" ? "Minutes" : "Sessions"
        return StatResult(content: .series([StatSeries(name: name, points: points)], bucket: bucket, percent: false),
                          detail: detail, emptyMessage: total == 0 ? Self.noPlays : nil)
    }

    // MARK: Top lists

    private enum ItemKind { case track, artist, album }

    private func entry(_ row: JSON, kind: ItemKind, value: Double, valueText: String, subtitle: String?) -> StatEntry {
        let id = row.string("id") ?? UUID().uuidString
        var label = row.string("title") ?? row.string("name") ?? id
        if let version = row.string("version"), !version.isEmpty { label += " (\(version))" }
        let link: StatLink = switch kind {
        case .track: .track(id)
        case .artist: .artist(ArtistRef(id: id, name: label))
        case .album: .album(AlbumRef(id: id, title: label, cover: nil))
        }
        return StatEntry(
            id: id, label: label, subtitle: subtitle, value: value, valueText: valueText,
            imageURL: row.string("image").flatMap(URL.init(string:)), circle: kind == .artist,
            spark: row.list("series").map { $0.double("listens") ?? 0 }, link: link
        )
    }

    private func artistNames(_ row: JSON) -> String? {
        let names = row["artist_names"] as? [String] ?? []
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private func top(_ name: String, _ period: StatsPeriod, limit: Int, kind: ItemKind) async throws -> StatResult {
        let rows = try await fetch(name, period, ["limit": "\(limit)"]).list("items")
        let entries = rows.map { row in
            let listens = row.int("listens") ?? 0
            let minutes = StatsFormat.hours(row.double("minutes") ?? 0)
            let subtitle = kind == .artist ? "\(listens) listens · \(minutes)" : [artistNames(row), "\(listens) listens"].compactMap { $0 }.joined(separator: " · ")
            return entry(row, kind: kind, value: Double(listens), valueText: "\(listens)", subtitle: subtitle)
        }
        return StatResult(content: .entries(entries, ordered: false), emptyMessage: entries.isEmpty ? Self.noPlays : nil)
    }

    private func trends(_ period: StatsPeriod, group: String, rising: Bool, limit: Int) async throws -> StatResult {
        guard period.unit != .all else {
            return StatResult(content: .entries([], ordered: false), emptyMessage: "Pick a shorter period to compare it with the one before.")
        }
        let rows = try await fetch("trends", period, ["group": group, "direction": rising ? "rising" : "falling", "limit": "\(limit)"]).list("items")
        let entries = rows.map { row in
            let change = row.int("change") ?? 0
            let counts = "\(row.int("listens") ?? 0) listens, \(row.int("previous_listens") ?? 0) before"
            let subtitle = [counts, artistNames(row)].compactMap { $0 }.joined(separator: " · ")
            return entry(row, kind: group == "tracks" ? .track : .artist, value: Double(abs(change)),
                         valueText: change > 0 ? "+\(change)" : "\(change)", subtitle: subtitle)
        }
        return StatResult(content: .entries(entries, ordered: false),
                          emptyMessage: entries.isEmpty ? "Nothing changed much against the period before." : nil)
    }

    private func onRepeat(_ period: StatsPeriod, limit: Int) async throws -> StatResult {
        let rows = try await fetch("on-repeat", period, ["limit": "\(limit)"]).list("items")
        let entries = rows.map { row in
            let listens = row.int("listens") ?? 0
            let day = StatsDate.label(row.string("date"), bucket: .day)
            let subtitle = [day, artistNames(row)].compactMap { $0 }.joined(separator: " · ")
            return entry(row, kind: .track, value: Double(listens), valueText: "\(listens)×", subtitle: subtitle)
        }
        return StatResult(content: .entries(entries, ordered: false),
                          emptyMessage: entries.isEmpty ? "No track played more than once in a day." : nil)
    }

    // MARK: Taste

    /// The server's coverage is null when the period has no plays.
    private func genresMissing(_ json: JSON) -> String { json.double("coverage") == nil ? Self.noPlays : Self.noGenres }

    private func coverageDetail(_ json: JSON, what: String) -> String? {
        guard let coverage = json.double("coverage"), coverage > 0 else { return nil }
        return coverage >= 0.995 ? nil : "\(what) known for \(Int((coverage * 100).rounded())) % of listens"
    }

    private func tags(_ name: String, field: String, _ period: StatsPeriod, limit: Int) async throws -> StatResult {
        let json = try await fetch(name, period, ["limit": "\(limit)"])
        let entries = json.list("items").map { row in
            let label = StatsFormat.title(row.string(field) ?? "")
            let share = row.double("share") ?? 0
            return StatEntry(id: label, label: label, subtitle: "\(StatsFormat.number(row.double("weighted_listens") ?? 0)) listens",
                             value: row.double("weighted_listens") ?? 0, valueText: StatsFormat.percent(share),
                             spark: row.list("series").map { $0.double("listens") ?? 0 }, share: row.double("share"))
        }
        let what = field == "genre" ? "Genres" : "Moods"
        return StatResult(content: .entries(entries, ordered: false), detail: coverageDetail(json, what: what),
                          emptyMessage: entries.isEmpty ? (field == "genre" || json.double("coverage") == nil ? genresMissing(json) : "No moods yet. Tidal tags only some tracks with moods.") : nil)
    }

    private func genreMix(_ period: StatsPeriod) async throws -> StatResult {
        let json = try await fetch("genre-timeline", period, ["bucket": "auto", "top": "6"])
        let bucket = StatsDate.unit(json.string("bucket"))
        let names = (json["genres"] as? [String] ?? []).map(StatsFormat.title)
        let columns = json.list("items").compactMap { row -> MixColumn? in
            guard let date = StatsDate.parse(row.string("t")) else { return nil }
            let parts = row.list("genres").map { MixPart(name: StatsFormat.title($0.string("genre") ?? ""), share: $0.double("share") ?? 0) }
            return MixColumn(date: date, parts: parts)
        }
        return StatResult(content: .mix(columns, names: names, bucket: bucket), detail: coverageDetail(json, what: "Genres"),
                          emptyMessage: names.isEmpty ? genresMissing(json) : nil)
    }

    private func genreTrends(_ period: StatsPeriod, rising: Bool, limit: Int) async throws -> StatResult {
        guard period.unit != .all else {
            return StatResult(content: .entries([], ordered: false), emptyMessage: "Pick a shorter period to compare it with the one before.")
        }
        let rows = try await fetch("genre-trends", period, ["direction": rising ? "rising" : "falling", "limit": "\(limit)"]).list("items")
        let entries = rows.map { row in
            let label = StatsFormat.title(row.string("genre") ?? "")
            let change = row.double("share_change") ?? 0
            let subtitle = "\(StatsFormat.percent(row.double("share") ?? 0)) now, \(StatsFormat.percent(row.double("previous_share") ?? 0)) before"
            return StatEntry(id: label, label: label, subtitle: subtitle, value: abs(change),
                             valueText: String(format: change > 0 ? "+%.1f pts" : "%.1f pts", change))
        }
        return StatResult(content: .entries(entries, ordered: false),
                          emptyMessage: entries.isEmpty ? "Your genre mix stayed the same, or genres aren't known yet." : nil)
    }

    private func tasteShifts(_ period: StatsPeriod, option: String) async throws -> StatResult {
        let json = try await fetch("taste-shifts", period, ["bucket": "auto"])
        let bucket = StatsDate.unit(json.string("bucket"))
        let rows = json.list("items")
        func series(_ field: String, _ name: String) -> StatSeries {
            StatSeries(name: name, points: rows.compactMap { row in
                guard let date = StatsDate.parse(row.string("t")), let value = row.double(field) else { return nil }
                return StatPoint(date: date, value: value)
            })
        }
        var list: [StatSeries] = []
        if option != "diversity" { list.append(series("similarity", "Same as before")) }
        if option != "similarity" { list.append(series("diversity", "Genre spread")) }
        var parts: [String] = []
        if let average = json.double("average_similarity") {
            parts.append("On average \(StatsFormat.percent(average)) the same as the bucket before")
        }
        if let last = json.list("switches").last {
            parts.append("Last switch: \(StatsFormat.title(last.string("from") ?? "")) to \(StatsFormat.title(last.string("to") ?? "")) on \(StatsDate.label(last.string("t"), bucket: bucket))")
        }
        let empty = list.allSatisfy { $0.points.isEmpty }
        return StatResult(content: .series(list, bucket: bucket, percent: true),
                          detail: parts.isEmpty ? nil : parts.joined(separator: ". "),
                          emptyMessage: empty ? ((json.double("coverage") ?? 0) > 0 ? "Needs plays on more days to compare." : genresMissing(json)) : nil)
    }

    private func genreSwitches(_ period: StatsPeriod, limit: Int) async throws -> StatResult {
        let json = try await fetch("taste-shifts", period, ["bucket": "auto"])
        let bucket = StatsDate.unit(json.string("bucket"))
        let switches = json.list("switches").reversed().prefix(limit)
        let entries = switches.map { row in
            let from = StatsFormat.title(row.string("from") ?? "")
            let to = StatsFormat.title(row.string("to") ?? "")
            let when = StatsDate.label(row.string("t"), bucket: bucket)
            return StatEntry(id: "\(row.string("t") ?? "")-\(to)", label: "\(from) to \(to)", subtitle: when,
                             value: 1, valueText: "")
        }
        let empty = json.list("items").allSatisfy { $0["top_genre"] == nil || $0["top_genre"] is NSNull }
            ? genresMissing(json) : "Your top genre stayed the same."
        return StatResult(content: .entries(Array(entries), ordered: false),
                          emptyMessage: entries.isEmpty ? empty : nil)
    }

    // MARK: Sound

    private func shareEntries(_ rows: [JSON], label: (JSON) -> String) -> [StatEntry] {
        rows.map { row in
            let text = label(row)
            return StatEntry(id: text, label: text, subtitle: "\(row.int("listens") ?? 0) listens",
                             value: row.double("listens") ?? 0, valueText: StatsFormat.percent(row.double("share") ?? 0),
                             share: row.double("share"))
        }
    }

    private func releaseYears(_ period: StatsPeriod, by: String) async throws -> StatResult {
        let json = try await fetch("release-years", period, ["by": by])
        let entries = shareEntries(json.list("items")) { $0.string("value") ?? "" }
        let detail = json.int("median_year").map { "Half of your listens came out in \($0) or earlier" }
        return StatResult(content: .entries(entries, ordered: true), detail: detail,
                          emptyMessage: entries.isEmpty ? Self.noDetails : nil)
    }

    private func tempo(_ period: StatsPeriod) async throws -> StatResult {
        let json = try await fetch("tempo", period)
        let entries = shareEntries(json.list("items")) { "\($0.int("from_bpm") ?? 0)" }
        let detail = json.double("average_bpm").map { "\(Int($0)) BPM on average" }
        return StatResult(content: .entries(entries, ordered: true), detail: detail,
                          emptyMessage: entries.contains { $0.value > 0 } ? nil : Self.noDetails)
    }

    private func keys(_ period: StatsPeriod, limit: Int) async throws -> StatResult {
        let json = try await fetch("keys", period)
        let entries = Array(shareEntries(json.list("items")) { $0.string("value") ?? "" }.prefix(limit))
        let detail = json.double("minor_share").map { "\(StatsFormat.percent($0)) in a minor key" }
        return StatResult(content: .entries(entries, ordered: false), detail: detail,
                          emptyMessage: entries.isEmpty ? Self.noDetails : nil)
    }

    private func mainstream(_ period: StatsPeriod) async throws -> StatResult {
        let json = try await fetch("popularity", period, ["bucket": "auto"])
        let bucket = StatsDate.unit(json.string("bucket"))
        let points = json.list("items").compactMap { row -> StatPoint? in
            guard let date = StatsDate.parse(row.string("t")), let value = row.double("popularity") else { return nil }
            return StatPoint(date: date, value: value)
        }
        let detail = json.double("average").map { "\(Int(($0 * 100).rounded())) of 100 on average. Higher is more mainstream." }
        return StatResult(content: .series([StatSeries(name: "Popularity", points: points)], bucket: bucket, percent: true),
                          detail: detail, emptyMessage: points.isEmpty ? Self.noDetails : nil)
    }

    // MARK: Discovery

    private func discovery(_ period: StatsPeriod) async throws -> StatResult {
        let json = try await fetch("discovery", period, ["bucket": "auto"])
        let bucket = StatsDate.unit(json.string("bucket"))
        let rows = json.list("items")
        func series(_ field: String, _ name: String) -> StatSeries {
            StatSeries(name: name, points: rows.compactMap { row in
                StatsDate.parse(row.string("t")).map { StatPoint(date: $0, value: row.double(field) ?? 0) }
            })
        }
        let sum = { (field: String) in rows.reduce(0) { $0 + ($1.int(field) ?? 0) } }
        let detail = "\(sum("new_tracks")) tracks, \(sum("new_artists")) artists and \(sum("new_albums")) albums heard for the first time"
        return StatResult(
            content: .series([series("new_tracks", "Tracks"), series("new_artists", "Artists"), series("new_albums", "Albums")],
                             bucket: bucket, percent: false),
            detail: detail, emptyMessage: sum("new_tracks") == 0 ? "Nothing new in this period." : nil
        )
    }

    private func familiarity(_ period: StatsPeriod, option: String) async throws -> StatResult {
        let json = try await fetch("familiarity", period, ["bucket": "auto"])
        let bucket = StatsDate.unit(json.string("bucket"))
        let rows = json.list("items")
        func series(_ field: String, _ name: String) -> StatSeries {
            StatSeries(name: name, points: rows.compactMap { row in
                guard let date = StatsDate.parse(row.string("t")), let value = row.double(field) else { return nil }
                return StatPoint(date: date, value: value)
            })
        }
        let new = rows.reduce(0) { $0 + ($1.int("new_listens") ?? 0) }
        let familiar = rows.reduce(0) { $0 + ($1.int("familiar_listens") ?? 0) }
        let detail = new + familiar > 0 ? "\(StatsFormat.percent(Double(new) / Double(new + familiar))) of your listens were tracks new to you" : nil
        let content: StatContent = option == "share"
            ? .series([series("new_share", "New")], bucket: bucket, percent: true)
            : .series([series("new_listens", "New"), series("familiar_listens", "Familiar")], bucket: bucket, percent: false)
        return StatResult(content: content, detail: detail, emptyMessage: new + familiar == 0 ? Self.noPlays : nil)
    }

    // MARK: Listening and skips

    private func breakdown(_ period: StatsPeriod, by: String) async throws -> StatResult {
        let rows = try await fetch("breakdown", period, ["by": by]).list("items")
        let entries = shareEntries(rows) { StatsFormat.breakdownName(by, $0.string("value") ?? "unknown") }
        return StatResult(content: .entries(entries, ordered: false), emptyMessage: entries.isEmpty ? Self.noPlays : nil)
    }

    private func skipped(_ period: StatsPeriod, limit: Int) async throws -> StatResult {
        let rows = try await fetch("skips", period, ["group": "tracks", "limit": "\(limit)"]).list("items")
        let entries = rows.map { row in
            let rate = row.double("skip_rate") ?? 0
            let subtitle = "Skipped \(row.int("skips") ?? 0) of \(row.int("plays") ?? 0) plays"
            return entry(row, kind: .track, value: rate, valueText: StatsFormat.percent(rate), subtitle: subtitle)
        }
        return StatResult(content: .entries(entries, ordered: false),
                          emptyMessage: entries.isEmpty ? "No track was skipped often enough to show." : nil)
    }

    private func skipPositions(_ period: StatsPeriod) async throws -> StatResult {
        let rows = try await fetch("skip-positions", period).list("items")
        let entries = rows.map { row in
            let from = row.int("from_pct") ?? 0
            return StatEntry(id: "\(from)", label: "\(from) %", subtitle: "\(row.int("skips") ?? 0) skips",
                             value: row.double("share") ?? 0, valueText: StatsFormat.percent(row.double("share") ?? 0))
        }
        let total = rows.reduce(0) { $0 + ($1.int("skips") ?? 0) }
        return StatResult(content: .entries(entries, ordered: true),
                          detail: total > 0 ? "Share of \(total) skips by how far into the track they came" : nil,
                          emptyMessage: total == 0 ? "No skips in this period." : nil)
    }
}

// MARK: - Reading JSON

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? { self[key] as? String }

    func double(_ key: String) -> Double? {
        guard let number = self[key] as? NSNumber else { return nil }
        return number.doubleValue
    }

    func int(_ key: String) -> Int? {
        guard let number = self[key] as? NSNumber else { return nil }
        return number.intValue
    }

    func object(_ key: String) -> [String: Any] { self[key] as? [String: Any] ?? [:] }

    func list(_ key: String) -> [[String: Any]] { self[key] as? [[String: Any]] ?? [] }
}

// MARK: - Formatting

enum StatsDate {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // A calendar date, at midnight where the phone is, so labels and the
        // charts' day, week and month buckets keep it on its own day.
        formatter.timeZone = .autoupdatingCurrent
        // Some zones skip midnight when the clocks go forward.
        formatter.isLenient = true
        return formatter
    }()

    static func parse(_ text: String?) -> Date? { text.flatMap(formatter.date(from:)) }

    static func unit(_ bucket: String?) -> Calendar.Component {
        switch bucket {
        case "week": .weekOfYear
        case "month": .month
        default: .day
        }
    }

    /// "3 Jun", "week of 3 Jun" or "June 2026".
    static func label(_ text: String?, bucket: Calendar.Component) -> String {
        guard let date = parse(text) else { return text ?? "" }
        switch bucket {
        case .month: return date.formatted(.dateTime.month(.wide).year())
        case .weekOfYear: return "the week of \(date.formatted(.dateTime.day().month(.abbreviated)))"
        default: return date.formatted(.dateTime.day().month(.abbreviated))
        }
    }
}

enum StatsFormat {
    static func hours(_ minutes: Double) -> String {
        minutes >= 60 ? String(format: "%.1f h", minutes / 60) : "\(Int(minutes.rounded())) min"
    }

    static func minutes(_ minutes: Double) -> String { hours(minutes) }

    static func percent(_ ratio: Double) -> String { "\(Int((ratio * 100).rounded())) %" }

    static func number(_ value: Double) -> String {
        value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    /// Genre and mood names arrive in lower case: "hip hop" becomes "Hip hop".
    static func title(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    static func weekdayShort(_ day: Int) -> String {
        let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        return days.indices.contains(day - 1) ? days[day - 1] : "\(day)"
    }

    static func weekdayPlural(_ day: Int) -> String {
        let days = ["Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays", "Sundays"]
        return days.indices.contains(day - 1) ? days[day - 1] : ""
    }

    static func breakdownName(_ field: String, _ value: String) -> String {
        switch (field, value) {
        case (_, "unknown"): "Unknown"
        case ("quality", "HI_RES_LOSSLESS"): "Hi-res"
        case ("quality", "LOSSLESS"): "Lossless"
        case ("quality", "HIGH"): "AAC 320"
        case ("quality", "LOW"): "AAC 96"
        case ("context_type", "favorites"): "Liked tracks"
        case ("network", "wifi"): "Wi-Fi"
        case ("network", "cellular"): "Mobile data"
        // Names such as "iPhone14,6" and "iPad" keep their case.
        case ("device", _), ("output_route", _): value
        default: value.prefix(1).uppercased() + value.dropFirst()
        }
    }
}
