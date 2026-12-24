import Foundation
import Observation

/// How a stats widget draws its numbers.
enum ChartStyle: String, Codable, CaseIterable, Identifiable {
    case tiles, list, carousel, bars, columns, donut, pie, line, area, stacked, heatmap

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tiles: "Number tiles"
        case .list: "Ranked list"
        case .carousel: "Cover cards"
        case .bars: "Horizontal bars"
        case .columns: "Columns"
        case .donut: "Donut"
        case .pie: "Pie"
        case .line: "Line"
        case .area: "Area"
        case .stacked: "Stacked columns"
        case .heatmap: "Grid"
        }
    }

    var systemImage: String {
        switch self {
        case .tiles: "square.grid.3x2"
        case .list: "list.number"
        case .carousel: "rectangle.stack"
        case .bars: "chart.bar.xaxis.ascending"
        case .columns: "chart.bar"
        case .donut: "chart.pie"
        case .pie: "chart.pie.fill"
        case .line: "chart.xyaxis.line"
        case .area: "chart.line.uptrend.xyaxis"
        case .stacked: "chart.bar.doc.horizontal"
        case .heatmap: "square.grid.4x3.fill"
        }
    }
}

enum StatsCategory: String, CaseIterable, Identifiable {
    case overview, top, taste, sound, habits, discovery, skips

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .top: "Top lists and trends"
        case .taste: "Genres and taste"
        case .sound: "Sound"
        case .habits: "Habits"
        case .discovery: "New music"
        case .skips: "Skips"
        }
    }
}

/// A choice a widget offers besides its chart, such as what a breakdown groups by.
struct WidgetOption: Hashable, Identifiable {
    let value: String
    let title: String
    var id: String { value }
}

/// Every statistic the Stats page can show. Each one reads one or two
/// musa-stats endpoints (see musa-stats/API.md).
enum StatsWidgetKind: String, Codable, CaseIterable, Identifiable {
    case summary, variety
    case listeningTime, listensOverTime, heatmap, hours, weekdays, sessions
    case topArtists, topTracks, topAlbums, risingTracks, risingArtists, coolingArtists, onRepeat
    case topGenres, genreMix, genreRising, genreFalling, tasteShifts, genreSwitches, moods
    case releaseYears, tempo, keys, mainstream
    case discovery, familiarity
    case howYouListen
    case mostSkipped, skipPositions, skipsOverTime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .summary: "Summary"
        case .variety: "Variety"
        case .listeningTime: "Listening time"
        case .listensOverTime: "Listens over time"
        case .heatmap: "When you listen"
        case .hours: "Hours of the day"
        case .weekdays: "Days of the week"
        case .sessions: "Listening sessions"
        case .topArtists: "Top artists"
        case .topTracks: "Top tracks"
        case .topAlbums: "Top albums"
        case .risingTracks: "Rising tracks"
        case .risingArtists: "Rising artists"
        case .coolingArtists: "Cooling off"
        case .onRepeat: "On repeat"
        case .topGenres: "Top genres"
        case .genreMix: "Genre mix over time"
        case .genreRising: "Genres on the rise"
        case .genreFalling: "Fading genres"
        case .tasteShifts: "Taste shifts"
        case .genreSwitches: "Genre switches"
        case .moods: "Moods"
        case .releaseYears: "Release years"
        case .tempo: "Tempo"
        case .keys: "Keys"
        case .mainstream: "Mainstream score"
        case .discovery: "New to you"
        case .familiarity: "New and familiar"
        case .howYouListen: "How you listen"
        case .mostSkipped: "Most skipped"
        case .skipPositions: "Where skips happen"
        case .skipsOverTime: "Skips over time"
        }
    }

    var summary: String {
        switch self {
        case .summary: "Listens, hours, tracks, artists, skip rate and your streak, against the period before."
        case .variety: "How much your top artists take, how often tracks repeat and how many genres you play."
        case .listeningTime: "Minutes per day, week or month."
        case .listensOverTime: "Listens per day, week or month."
        case .heatmap: "Listening by weekday and hour."
        case .hours: "Listens per hour of the day."
        case .weekdays: "Listens per day of the week."
        case .sessions: "Runs of listening with less than 20 minutes between tracks."
        case .topArtists: "The artists you played most."
        case .topTracks: "The tracks you played most. Tap one to play it."
        case .topAlbums: "The albums you played most."
        case .risingTracks: "Tracks with the most new listens against the period before."
        case .risingArtists: "Artists with the most new listens against the period before."
        case .coolingArtists: "Artists you play less than in the period before."
        case .onRepeat: "The tracks you played most times in one day."
        case .topGenres: "Your genres. A listen is split among its track's genres."
        case .genreMix: "Each day, week or month's mix of your top genres."
        case .genreRising: "Genres whose share grew most against the period before."
        case .genreFalling: "Genres whose share shrank most against the period before."
        case .tasteShifts: "How much your genre mix changes from one day, week or month to the next."
        case .genreSwitches: "When your most played genre changed."
        case .moods: "The moods Tidal tags your tracks with."
        case .releaseYears: "Listens by when the album came out."
        case .tempo: "Listens by beats per minute."
        case .keys: "Listens by musical key."
        case .mainstream: "The average Tidal popularity of what you play."
        case .discovery: "Tracks, artists and albums you heard for the first time."
        case .familiarity: "Listens to tracks new to you against ones you knew."
        case .howYouListen: "Quality, output, where plays start, network or device."
        case .mostSkipped: "Tracks with the highest skip rate."
        case .skipPositions: "How far into tracks your skips come."
        case .skipsOverTime: "Skips per day, week or month."
        }
    }

    var category: StatsCategory {
        switch self {
        case .summary, .variety, .listeningTime, .listensOverTime: .overview
        case .topArtists, .topTracks, .topAlbums, .risingTracks, .risingArtists, .coolingArtists, .onRepeat: .top
        case .topGenres, .genreMix, .genreRising, .genreFalling, .tasteShifts, .genreSwitches, .moods: .taste
        case .releaseYears, .tempo, .keys, .mainstream: .sound
        case .heatmap, .hours, .weekdays, .sessions, .howYouListen: .habits
        case .discovery, .familiarity: .discovery
        case .mostSkipped, .skipPositions, .skipsOverTime: .skips
        }
    }

    /// The charts this statistic can be drawn with. The first is the default.
    var styles: [ChartStyle] {
        switch self {
        case .summary, .variety:
            [.tiles]
        case .heatmap:
            [.heatmap]
        case .listeningTime, .listensOverTime, .sessions, .tasteShifts, .mainstream, .discovery, .familiarity, .skipsOverTime:
            [.columns, .line, .area]
        case .hours, .weekdays, .releaseYears, .tempo, .skipPositions:
            [.columns, .bars, .line, .area]
        case .topArtists, .topAlbums:
            [.carousel, .list, .bars]
        case .topTracks, .risingTracks, .risingArtists, .coolingArtists, .onRepeat, .mostSkipped:
            [.list, .carousel, .bars]
        case .topGenres, .moods, .keys, .howYouListen:
            [.donut, .pie, .bars, .list, .columns]
        case .genreRising, .genreFalling:
            [.bars, .list, .columns]
        case .genreMix:
            [.stacked, .area, .line]
        case .genreSwitches:
            [.list]
        }
    }

    /// A choice besides the chart, with the default first.
    var options: [WidgetOption] {
        switch self {
        case .howYouListen:
            [.init(value: "quality", title: "Quality"), .init(value: "output_route", title: "Output"),
             .init(value: "context_type", title: "Where plays start"), .init(value: "network", title: "Network"),
             .init(value: "device", title: "Device")]
        case .releaseYears:
            [.init(value: "decade", title: "By decade"), .init(value: "year", title: "By year")]
        case .sessions:
            [.init(value: "count", title: "Number of sessions"), .init(value: "length", title: "Average length")]
        case .tasteShifts:
            [.init(value: "both", title: "Similarity and spread"), .init(value: "similarity", title: "Similarity"),
             .init(value: "diversity", title: "Spread")]
        case .familiarity:
            [.init(value: "listens", title: "Listens"), .init(value: "share", title: "Share of new music")]
        default:
            []
        }
    }

    var optionTitle: String {
        switch self {
        case .howYouListen: "Group by"
        case .releaseYears: "Group"
        case .sessions, .tasteShifts, .familiarity: "Show"
        default: "Option"
        }
    }

    /// How many items a list can show, or empty when the widget has no list.
    var limits: [Int] {
        switch self {
        case .topArtists, .topTracks, .topAlbums, .risingTracks, .risingArtists, .coolingArtists, .onRepeat, .mostSkipped:
            [5, 10, 20]
        case .topGenres, .moods, .genreRising, .genreFalling, .genreSwitches, .keys:
            [5, 8, 12, 20]
        default:
            []
        }
    }

    var defaultLimit: Int? {
        switch self {
        case .topTracks, .topArtists, .topAlbums, .onRepeat: 10
        case .topGenres, .moods, .keys: 8
        case .risingTracks, .risingArtists, .coolingArtists, .mostSkipped, .genreRising, .genreFalling, .genreSwitches: 5
        default: nil
        }
    }
}

/// One widget on the Stats page: a statistic, its chart and its options.
struct StatsWidget: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: StatsWidgetKind
    var style: ChartStyle
    var option: String?
    var limit: Int?
    /// The widget's own timespan. Nil follows the page's period.
    var period: StatsPeriod?

    init(_ kind: StatsWidgetKind, style: ChartStyle? = nil, option: String? = nil) {
        self.kind = kind
        self.style = style ?? kind.styles[0]
        self.option = option ?? kind.options.first?.value
        self.limit = kind.defaultLimit
    }

    /// What a load depends on. The chart style isn't part of it, so changing
    /// the chart doesn't fetch again.
    var dataKey: String { "\(kind.rawValue)|\(option ?? "")|\(limit ?? 0)" }
}

/// The widgets on the Stats page, in order. Saved in UserDefaults.
@MainActor
@Observable
final class StatsLayout {
    /// The page's own. Made once, because reading it from UserDefaults for
    /// each redraw of the page's parent took time and was thrown away.
    static let shared = StatsLayout()

    var widgets: [StatsWidget] {
        didSet { save() }
    }

    private static let key = "stats.layout.v1"

    static let defaultWidgets: [StatsWidget] = [
        StatsWidget(.summary),
        StatsWidget(.listeningTime),
        StatsWidget(.heatmap),
        StatsWidget(.topArtists),
        StatsWidget(.topTracks),
        StatsWidget(.topAlbums),
        StatsWidget(.topGenres),
        StatsWidget(.genreMix),
        StatsWidget(.tasteShifts, style: .line),
        StatsWidget(.genreSwitches),
        StatsWidget(.genreRising),
        StatsWidget(.risingTracks),
        StatsWidget(.coolingArtists),
        StatsWidget(.discovery),
        StatsWidget(.familiarity, style: .area),
        StatsWidget(.hours),
        StatsWidget(.weekdays),
        StatsWidget(.sessions),
        StatsWidget(.howYouListen),
        StatsWidget(.releaseYears),
        StatsWidget(.tempo),
        StatsWidget(.keys),
        StatsWidget(.moods, style: .bars),
        StatsWidget(.mainstream, style: .line),
        StatsWidget(.variety),
        StatsWidget(.onRepeat),
        StatsWidget(.mostSkipped),
        StatsWidget(.skipPositions),
    ]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode([Lossy<StatsWidget>].self, from: data) {
            // A widget this version doesn't know, or a chart it no longer
            // offers, is left out or set back to the default.
            widgets = stored.compactMap(\.value).map { widget in
                var widget = widget
                if !widget.kind.styles.contains(widget.style) { widget.style = widget.kind.styles[0] }
                return widget
            }
        } else {
            widgets = Self.defaultWidgets
        }
    }

    func add(_ kind: StatsWidgetKind) {
        widgets.append(StatsWidget(kind))
    }

    func remove(_ widget: StatsWidget) {
        widgets.removeAll { $0.id == widget.id }
    }

    func setStyle(_ style: ChartStyle, of widget: StatsWidget) {
        guard let index = widgets.firstIndex(where: { $0.id == widget.id }) else { return }
        widgets[index].style = style
    }

    func setPeriod(_ period: StatsPeriod?, of widget: StatsWidget) {
        guard let index = widgets.firstIndex(where: { $0.id == widget.id }) else { return }
        widgets[index].period = period
    }

    func move(_ widget: StatsWidget, by offset: Int) {
        guard let index = widgets.firstIndex(where: { $0.id == widget.id }) else { return }
        let target = index + offset
        guard widgets.indices.contains(target) else { return }
        widgets.swapAt(index, target)
    }

    func restoreDefault() {
        widgets = Self.defaultWidgets.map { StatsWidget($0.kind, style: $0.style, option: $0.option) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(widgets) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

/// Decodes to nil instead of throwing.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
