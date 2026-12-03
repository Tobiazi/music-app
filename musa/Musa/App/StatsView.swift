import Charts
import SwiftUI

// MARK: - Response models (see musa-stats/API.md)

private struct StatsResponse<Item: Decodable>: Decodable {
    let item: Item?
    let items: [Item]?
    let bucket: String?
    let seriesBucket: String?

    private enum CodingKeys: String, CodingKey {
        case item, items, bucket, seriesBucket
    }

    /// An item the app can't read is left out, so one odd row doesn't empty a whole card.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = try container.decodeIfPresent(Item.self, forKey: .item)
        items = try container.decodeIfPresent([Lossy<Item>].self, forKey: .items)?.compactMap(\.value)
        bucket = try? container.decodeIfPresent(String.self, forKey: .bucket)
        seriesBucket = try? container.decodeIfPresent(String.self, forKey: .seriesBucket)
    }
}

/// Decodes to nil instead of throwing.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private struct SummaryNumbers: Decodable {
    let listens: Int
    let minutes: Double
    let tracks: Int
    let artists: Int
    let albums: Int
    let skips: Int
    let skipRate: Double?
    let activeDays: Int
    let minutesPerDay: Double
}

private struct Summary: Decodable {
    let listens: Int
    let minutes: Double
    let tracks: Int
    let artists: Int
    let albums: Int
    let skips: Int
    let skipRate: Double?
    let activeDays: Int
    let minutesPerDay: Double
    let previous: SummaryNumbers?
}

private struct TimelinePoint: Decodable, Identifiable {
    let t: String
    let listens: Int
    let minutes: Double
    var id: String { t }
}

private struct HeatCell: Decodable, Identifiable {
    let weekday: Int
    let hour: Int
    let listens: Int
    let minutes: Double
    var id: Int { weekday * 100 + hour }
}

private struct SeriesPoint: Decodable {
    let t: String
    let listens: Int
}

private struct TopItem: Decodable, Identifiable {
    let id: String
    let title: String?
    let name: String?
    let image: String?
    let artistNames: [String]?
    let listens: Int
    let minutes: Double
    let series: [SeriesPoint]?

    var label: String { title ?? name ?? id }
    var imageURL: URL? { image.flatMap(URL.init(string:)) }
}

private struct TrendItem: Decodable, Identifiable {
    let id: String
    let title: String?
    let name: String?
    let image: String?
    let artistNames: [String]?
    let listens: Int
    let previousListens: Int
    let change: Int

    var label: String { title ?? name ?? id }
}

private struct SkipItem: Decodable, Identifiable {
    let id: String
    let title: String?
    let name: String?
    let image: String?
    let artistNames: [String]?
    let plays: Int
    let skips: Int
    let skipRate: Double

    var label: String { title ?? name ?? id }
}

private struct SkipBucket: Decodable, Identifiable {
    let fromPct: Int
    let toPct: Int
    let skips: Int
    let share: Double
    var id: Int { fromPct }
}

private struct DiscoveryPoint: Decodable, Identifiable {
    let t: String
    let newTracks: Int
    let newArtists: Int
    let newAlbums: Int
    var id: String { t }
}

private struct Streaks: Decodable {
    let currentDays: Int
    let longestDays: Int
}

private struct BreakdownItem: Decodable, Identifiable {
    let value: String
    let listens: Int
    let minutes: Double
    let share: Double
    var id: String { value }
}

private enum StatsPeriod: String, CaseIterable, Identifiable {
    case week = "7d", month = "30d", quarter = "90d", year = "365d", all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .quarter: "3 months"
        case .year: "Year"
        case .all: "All"
        }
    }
}

/// The fields of the "How you listen" card, sent as `by` to the breakdown stat.
private enum BreakdownField: String, CaseIterable, Identifiable {
    case quality
    case outputRoute = "output_route"
    case contextType = "context_type"
    case network

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quality: "Quality"
        case .outputRoute: "Output"
        case .contextType: "From"
        case .network: "Network"
        }
    }

    func name(_ value: String) -> String {
        switch (self, value) {
        case (_, "unknown"): "Unknown"
        case (.quality, "HI_RES_LOSSLESS"): "Hi-res"
        case (.quality, "LOSSLESS"): "Lossless"
        case (.quality, "HIGH"): "AAC 320"
        case (.quality, "LOW"): "AAC 96"
        case (.contextType, "favorites"): "Liked tracks"
        case (.network, "wifi"): "Wi-Fi"
        case (.network, "cellular"): "Mobile data"
        default: value.prefix(1).uppercased() + value.dropFirst()
        }
    }
}

// MARK: - Screen

/// Listening stats from musa-stats, drawn on the phone. Charts and numbers
/// grow in when new numbers arrive.
struct StatsView: View {
    @Environment(StatsConnection.self) private var connection
    @Environment(PlayRecorder.self) private var recorder
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation

    @State private var period: StatsPeriod = .month
    @State private var summary: Summary?
    @State private var streaks: Streaks?
    @State private var timeline: [TimelinePoint] = []
    @State private var bucket = "day"
    @State private var heatmap: [HeatCell] = []
    @State private var topArtists: [TopItem] = []
    @State private var topTracks: [TopItem] = []
    @State private var topAlbums: [TopItem] = []
    @State private var rising: [TrendItem] = []
    @State private var falling: [TrendItem] = []
    @State private var skipped: [SkipItem] = []
    @State private var skipPositions: [SkipBucket] = []
    @State private var discovery: [DiscoveryPoint] = []
    @State private var discoveryBucket = "day"
    @State private var breakdownField: BreakdownField = .quality
    @State private var breakdown: [BreakdownItem] = []
    @State private var isLoading = false
    @State private var error: String?
    /// Goes up after each load, so every section animates again.
    @State private var loadToken = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                RootHeader(title: "Stats")
                    .padding(.horizontal, 20)
                    .padding(.bottom, -8)
                Picker("Period", selection: $period) {
                    ForEach(StatsPeriod.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)

                if let error {
                    errorCard(error)
                }

                if recorder.pendingCount > 0 {
                    Label("\(recorder.pendingCount) plays wait to be sent", systemImage: "arrow.up.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                }

                if let summary {
                    Reveal(token: loadToken) { progress in summaryTiles(summary, progress: progress) }
                }

                if !timeline.isEmpty {
                    card("Listening time", detail: timelineDetail) { progress in timelineChart(progress) }
                }
                if !heatmap.isEmpty {
                    card("When you listen", detail: peakText) { progress in HeatmapGrid(cells: heatmap, reveal: progress) }
                }
                if !topArtists.isEmpty {
                    Carousel(title: "Top artists") {
                        ForEach(topArtists) { artist in
                            NavigationLink(value: Route.artist(ArtistRef(id: artist.id, name: artist.label))) {
                                CoverCard(imageURL: artist.imageURL, title: artist.label, subtitle: "\(artist.listens) listens · \(hours(artist.minutes))", circle: true, width: 116)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if !topTracks.isEmpty {
                    Reveal(token: loadToken) { progress in
                        VStack(alignment: .leading, spacing: 0) {
                            sectionTitle("Top tracks")
                            ForEach(Array(topTracks.prefix(10).enumerated()), id: \.element.id) { index, track in
                                rankedRow(rank: index + 1, item: track, progress: progress) { Task { await play(trackID: track.id) } }
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if !topAlbums.isEmpty {
                    Carousel(title: "Top albums") {
                        ForEach(topAlbums) { album in
                            NavigationLink(value: Route.album(AlbumRef(id: album.id, title: album.label, cover: nil))) {
                                CoverCard(imageURL: album.imageURL, title: album.label, subtitle: "\(album.listens) listens")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if !rising.isEmpty {
                    trendSection("Rising", items: rising, systemImage: "arrow.up.right") { item in
                        Task { await play(trackID: item.id) }
                    }
                }
                if !falling.isEmpty {
                    trendSection("Cooling off", items: falling, systemImage: "arrow.down.right") { item in
                        navigation.open(.artist(ArtistRef(id: item.id, name: item.label)))
                    }
                }
                if discovery.contains(where: { $0.newTracks > 0 }) {
                    card("New to you", detail: discoveryDetail) { progress in discoveryChart(progress) }
                }
                card("How you listen", detail: nil) { progress in
                    Picker("Breakdown", selection: $breakdownField) {
                        ForEach(BreakdownField.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if breakdown.isEmpty {
                        Text("No plays in this period.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        breakdownChart(progress)
                    }
                }
                if !skipped.isEmpty {
                    Reveal(token: loadToken) { progress in
                        VStack(alignment: .leading, spacing: 0) {
                            sectionTitle("Most skipped")
                            ForEach(skipped) { item in
                                skipRow(item, progress: progress)
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if skipPositions.contains(where: { $0.skips > 0 }) {
                    card("Where skips happen", detail: "Share of skips by how far into the track they came, in percent of its length") { progress in
                        skipPositionChart(progress)
                    }
                }

                if let url = connection.pageURL {
                    Link(destination: url) {
                        Label("Open the full stats page", systemImage: "safari")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.vertical, 8)
        }
        .overlay {
            if isLoading, summary == nil { ProgressView() }
        }
        .rootTitle("Stats")
        .task(id: period) { await load() }
        .task(id: breakdownField) { await loadBreakdown() }
        .refreshable {
            recorder.flush()
            await load()
        }
    }

    // MARK: - Summary

    private func summaryTiles(_ summary: Summary, progress reveal: Double) -> some View {
        let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        let previous = summary.previous
        return LazyVGrid(columns: columns, spacing: 10) {
            tile("Listens", Double(summary.listens), progress: reveal, format: "%.0f", change: change(Double(summary.listens), previous.map { Double($0.listens) }))
            tile("Hours", summary.minutes / 60, progress: reveal, format: "%.1f", change: change(summary.minutes, previous?.minutes))
            tile("Per day", summary.minutesPerDay, progress: reveal, format: "%.0f min", change: change(summary.minutesPerDay, previous?.minutesPerDay))
            tile("Tracks", Double(summary.tracks), progress: reveal, format: "%.0f", change: change(Double(summary.tracks), previous.map { Double($0.tracks) }))
            tile("Artists", Double(summary.artists), progress: reveal, format: "%.0f", change: change(Double(summary.artists), previous.map { Double($0.artists) }))
            tile("Albums", Double(summary.albums), progress: reveal, format: "%.0f", change: change(Double(summary.albums), previous.map { Double($0.albums) }))
            tile("Active days", Double(summary.activeDays), progress: reveal, format: "%.0f", change: nil)
            tile("Skip rate", (summary.skipRate ?? 0) * 100, progress: reveal, format: "%.0f %%", change: summary.skips > 0 ? "\(summary.skips) skips" : nil)
            tile("Streak", Double(streaks?.currentDays ?? 0), progress: reveal, format: "%.0f d", change: streaks.map { "Best \($0.longestDays) d" })
        }
        .padding(.horizontal, 20)
    }

    /// A number tile. The number rolls up from zero after each load.
    private func tile(_ title: String, _ value: Double, progress: Double, format: String, change: String?) -> some View {
        let shown = value * progress
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(String(format: format, shown))
                .font(.title2.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText(value: shown))
            Text(change ?? " ").font(.caption2.weight(.semibold)).foregroundStyle(.tint).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    private func change(_ now: Double, _ before: Double?) -> String? {
        guard let before, before > 0 else { return nil }
        let percent = Int(((now - before) / before * 100).rounded())
        return percent >= 0 ? "+\(percent) %" : "\(percent) %"
    }

    // MARK: - Charts

    private var timelineDetail: String? {
        guard let best = timeline.max(by: { $0.minutes < $1.minutes }), best.minutes > 0 else { return nil }
        let label = StatsDate.parse(best.t).map { $0.formatted(.dateTime.day().month(.abbreviated)) } ?? best.t
        return "Most on \(label), \(hours(best.minutes))"
    }

    private func timelineChart(_ reveal: Double) -> some View {
        Chart(timeline) { point in
            BarMark(
                x: .value("Date", StatsDate.parse(point.t) ?? .now, unit: calendarUnit(bucket)),
                y: .value("Minutes", point.minutes * reveal)
            )
            .foregroundStyle(.tint)
            .cornerRadius(3)
        }
        .chartYScale(domain: 0...max(timeline.map(\.minutes).max() ?? 1, 1))
        .chartYAxisLabel("min")
        .frame(height: 180)
    }

    private func calendarUnit(_ bucket: String) -> Calendar.Component {
        switch bucket {
        case "week": .weekOfYear
        case "month": .month
        default: .day
        }
    }

    private var peakText: String? {
        guard let peak = heatmap.max(by: { $0.minutes < $1.minutes }), peak.minutes > 0 else { return nil }
        let days = ["Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays", "Sundays"]
        let day = days.indices.contains(peak.weekday - 1) ? days[peak.weekday - 1] : ""
        return "Most on \(day) around \(peak.hour):00"
    }

    private var discoveryDetail: String? {
        let tracks = discovery.reduce(0) { $0 + $1.newTracks }
        let artists = discovery.reduce(0) { $0 + $1.newArtists }
        let albums = discovery.reduce(0) { $0 + $1.newAlbums }
        return "\(tracks) tracks, \(artists) artists and \(albums) albums heard for the first time. Bars are tracks, the line is artists."
    }

    private func discoveryChart(_ reveal: Double) -> some View {
        Chart(discovery) { point in
            BarMark(
                x: .value("Date", StatsDate.parse(point.t) ?? .now, unit: calendarUnit(discoveryBucket)),
                y: .value("New tracks", Double(point.newTracks) * reveal)
            )
            .foregroundStyle(.tint)
            .cornerRadius(3)
            LineMark(
                x: .value("Date", StatsDate.parse(point.t) ?? .now, unit: calendarUnit(discoveryBucket)),
                y: .value("New artists", Double(point.newArtists) * reveal)
            )
            .foregroundStyle(Color.orange)
            .interpolationMethod(.catmullRom)
        }
        .chartYScale(domain: 0...Double(max(discovery.map(\.newTracks).max() ?? 1, 1)))
        .frame(height: 160)
    }

    private func breakdownChart(_ reveal: Double) -> some View {
        HStack(spacing: 16) {
            Chart(breakdown) { item in
                SectorMark(angle: .value("Listens", item.listens), innerRadius: .ratio(0.6), angularInset: 2)
                    .foregroundStyle(by: .value("Value", breakdownField.name(item.value)))
                    .cornerRadius(4)
            }
            .chartLegend(.hidden)
            .frame(width: 130, height: 130)
            .rotationEffect(.degrees(-120 * (1 - reveal)))
            .scaleEffect(0.7 + 0.3 * reveal)
            .opacity(reveal)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(breakdown.prefix(5)) { item in
                    HStack {
                        Text(breakdownField.name(item.value)).lineLimit(1)
                        Spacer()
                        Text("\(Int((item.share * 100).rounded())) %")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private func skipPositionChart(_ reveal: Double) -> some View {
        Chart(skipPositions) { item in
            BarMark(
                x: .value("Position", "\(item.fromPct)"),
                y: .value("Share", item.share * reveal)
            )
            .foregroundStyle(Color.orange)
            .cornerRadius(3)
        }
        .chartYScale(domain: 0...max(skipPositions.map(\.share).max() ?? 1, 0.01))
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let share = value.as(Double.self) {
                        Text("\(Int((share * 100).rounded())) %")
                    }
                }
            }
        }
        .frame(height: 150)
    }

    // MARK: - Lists

    private func rankedRow(rank: Int, item: TopItem, progress reveal: Double, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text("\(rank)")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                ArtworkView(url: item.imageURL, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label).lineLimit(1)
                    Text(item.artistNames?.joined(separator: ", ") ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let series = item.series, series.count > 1 {
                    Sparkline(values: series.map { Double($0.listens) }, reveal: reveal)
                        .frame(width: 52, height: 22)
                }
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(item.listens)")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.tint)
                    Text(hours(item.minutes))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }

    private func trendSection(_ title: String, items: [TrendItem], systemImage: String, onTap: @escaping (TrendItem) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle(title)
            ForEach(items) { item in
                Button {
                    onTap(item)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(url: item.image.flatMap(URL.init(string:)), size: 44, circle: item.title == nil)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label).lineLimit(1)
                            Text(trendSubtitle(item))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Label(item.change > 0 ? "+\(item.change)" : "\(item.change)", systemImage: systemImage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(item.change > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.orange))
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func trendSubtitle(_ item: TrendItem) -> String {
        let counts = "\(item.listens) listens, \(item.previousListens) before"
        guard let artists = item.artistNames, !artists.isEmpty else { return counts }
        return "\(counts) · \(artists.joined(separator: ", "))"
    }

    private func skipRow(_ item: SkipItem, progress reveal: Double) -> some View {
        Button {
            Task { await play(trackID: item.id) }
        } label: {
            HStack(spacing: 12) {
                ArtworkView(url: item.image.flatMap(URL.init(string:)), size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label).lineLimit(1)
                    Text("Skipped \(item.skips) of \(item.plays) plays")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Gauge(value: min(max(item.skipRate * reveal, 0), 1)) {
                    EmptyView()
                } currentValueLabel: {
                    Text("\(Int((item.skipRate * 100).rounded()))")
                        .font(.caption2.weight(.semibold))
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(.orange)
                .scaleEffect(0.7)
                .frame(width: 40, height: 40)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.title2.bold()).padding(.horizontal, 20).padding(.bottom, 6)
    }

    /// A chart card. Its content gets a progress from 0 to 1 that runs when
    /// the card scrolls into view.
    private func card<Content: View>(_ title: String, detail: String?, @ViewBuilder content: @escaping (Double) -> Content) -> some View {
        Reveal(token: loadToken) { progress in
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if let detail {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                content(progress)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 22))
        }
        .padding(.horizontal, 20)
        .scrollTransition(.interactive, axis: .vertical) { content, phase in
            content
                .opacity(phase.isIdentity ? 1 : 0.55)
                .scaleEffect(phase.isIdentity ? 1 : 0.97)
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Can't reach musa-stats", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Text("Check that Tailscale is on, or that you're on the home Wi-Fi. The addresses are in Settings, Stats server.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 20)
    }

    private func hours(_ minutes: Double) -> String {
        minutes >= 60 ? String(format: "%.1f h", minutes / 60) : "\(Int(minutes.rounded())) min"
    }

    // MARK: - Loading

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        let periodItem = URLQueryItem(name: "period", value: period.rawValue)
        let loadedSummary: Summary?
        do {
            let summaryResponse: StatsResponse<Summary> = try await fetch("summary", [periodItem])
            loadedSummary = summaryResponse.item
            error = nil
        } catch {
            if !PagedLoader<Track>.isCancellation(error) { self.error = error.localizedDescription }
            return
        }
        async let streakResponse: StatsResponse<Streaks>? = try? fetch("streaks", [periodItem])
        async let timelineResponse: StatsResponse<TimelinePoint>? = try? fetch("timeline", [periodItem, URLQueryItem(name: "bucket", value: "auto")])
        async let heatResponse: StatsResponse<HeatCell>? = try? fetch("heatmap", [periodItem])
        async let artistsResponse: StatsResponse<TopItem>? = try? fetch("top-artists", [periodItem, URLQueryItem(name: "limit", value: "12")])
        async let tracksResponse: StatsResponse<TopItem>? = try? fetch("top-tracks", [periodItem, URLQueryItem(name: "limit", value: "10")])
        async let albumsResponse: StatsResponse<TopItem>? = try? fetch("top-albums", [periodItem, URLQueryItem(name: "limit", value: "12")])
        async let risingResponse: StatsResponse<TrendItem>? = try? fetch("trends", [periodItem, URLQueryItem(name: "group", value: "tracks"), URLQueryItem(name: "limit", value: "5")])
        async let fallingResponse: StatsResponse<TrendItem>? = try? fetch("trends", [periodItem, URLQueryItem(name: "group", value: "artists"), URLQueryItem(name: "direction", value: "falling"), URLQueryItem(name: "limit", value: "5")])
        async let skipsResponse: StatsResponse<SkipItem>? = try? fetch("skips", [periodItem, URLQueryItem(name: "group", value: "tracks"), URLQueryItem(name: "limit", value: "5")])
        async let positionsResponse: StatsResponse<SkipBucket>? = try? fetch("skip-positions", [periodItem])
        async let discoveryResponse: StatsResponse<DiscoveryPoint>? = try? fetch("discovery", [periodItem, URLQueryItem(name: "bucket", value: "auto")])

        let loadedStreaks = await streakResponse?.item
        let timelineData = await timelineResponse
        let loadedHeatmap = await heatResponse?.items ?? []
        let loadedArtists = await artistsResponse?.items ?? []
        let loadedTracks = await tracksResponse?.items ?? []
        let loadedAlbums = await albumsResponse?.items ?? []
        let loadedRising = (await risingResponse?.items ?? []).filter { $0.change > 0 }
        let loadedFalling = (await fallingResponse?.items ?? []).filter { $0.change < 0 }
        let loadedSkips = await skipsResponse?.items ?? []
        let loadedPositions = await positionsResponse?.items ?? []
        let discoveryData = await discoveryResponse

        withAnimation(.smooth(duration: 0.35)) {
            summary = loadedSummary
            streaks = loadedStreaks
            timeline = timelineData?.items ?? []
            bucket = timelineData?.bucket ?? timelineData?.seriesBucket ?? "day"
            heatmap = loadedHeatmap
            topArtists = loadedArtists
            topTracks = loadedTracks
            topAlbums = loadedAlbums
            rising = loadedRising
            falling = loadedFalling
            skipped = loadedSkips
            skipPositions = loadedPositions
            discovery = discoveryData?.items ?? []
            discoveryBucket = discoveryData?.bucket ?? "day"
        }
        // Every section on screen plays its animation again; the others play
        // theirs when scrolled to.
        loadToken += 1
    }

    private func loadBreakdown() async {
        let query = [URLQueryItem(name: "period", value: period.rawValue), URLQueryItem(name: "by", value: breakdownField.rawValue)]
        let response: StatsResponse<BreakdownItem>? = try? await fetch("breakdown", query)
        withAnimation(.smooth(duration: 0.4)) { breakdown = response?.items ?? [] }
    }

    private func fetch<Item: Decodable>(_ name: String, _ query: [URLQueryItem]) async throws -> StatsResponse<Item> {
        let data = try await connection.data("api/stats/\(name)", query: query)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(StatsResponse<Item>.self, from: data)
    }

    private func play(trackID: String) async {
        guard let track = try? await catalog.track(id: trackID) else { return }
        player.play([track], context: PlayContext(kind: .queue, id: nil, name: "Stats"), startAt: 0)
    }
}

/// Gives its content a progress from 0 to 1 that animates when the content
/// scrolls into view, and again after each load while it's on screen.
private struct Reveal<Content: View>: View {
    let token: Int
    @ViewBuilder let content: (Double) -> Content

    @State private var progress = 0.0
    @State private var isVisible = false
    @State private var playedToken: Int?

    var body: some View {
        content(progress)
            .onScrollVisibilityChange(threshold: 0.25) { visible in
                isVisible = visible
                if visible { play() }
            }
            .onChange(of: token) { _, _ in
                progress = 0
                playedToken = nil
                guard isVisible else { return }
                Task {
                    // A frame at zero first, so the growth has a start.
                    try? await Task.sleep(for: .milliseconds(60))
                    play()
                }
            }
    }

    private func play() {
        guard playedToken != token else { return }
        playedToken = token
        withAnimation(.smooth(duration: 1.0)) { progress = 1 }
    }
}

/// A small line of listens over the period, drawn from the left as it appears.
private struct Sparkline: View {
    let values: [Double]
    let reveal: Double

    var body: some View {
        let peak = max(values.max() ?? 1, 1)
        Canvas { context, size in
            guard values.count > 1 else { return }
            var path = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: size.width * CGFloat(index) / CGFloat(values.count - 1),
                    y: size.height * (1 - CGFloat(value / peak)) * 0.9 + size.height * 0.05
                )
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(
                path.trimmedPath(from: 0, to: min(max(reveal, 0), 1)),
                with: .style(.tint),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
        }
        .accessibilityHidden(true)
    }
}

/// Seven rows of 24 cells, Monday first. Darker cells mean more listening.
/// The cells pop in hour by hour after each load.
private struct HeatmapGrid: View {
    let cells: [HeatCell]
    let reveal: Double

    private let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        let peak = max(cells.map(\.minutes).max() ?? 1, 1)
        let lookup = Dictionary(cells.map { ($0.id, $0.minutes) }, uniquingKeysWith: { first, _ in first })
        let shown = reveal > 0.5
        VStack(alignment: .leading, spacing: 3) {
            ForEach(1...7, id: \.self) { weekday in
                HStack(spacing: 3) {
                    Text(days[weekday - 1])
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .leading)
                    ForEach(0..<24, id: \.self) { hour in
                        let minutes = lookup[weekday * 100 + hour] ?? 0
                        RoundedRectangle(cornerRadius: 2)
                            .fill(.tint.opacity(minutes == 0 || !shown ? 0.08 : 0.2 + 0.8 * minutes / peak))
                            .aspectRatio(1, contentMode: .fit)
                            .scaleEffect(shown ? 1 : 0.4)
                            .animation(.spring(response: 0.4, dampingFraction: 0.7).delay(Double(hour) * 0.02), value: shown)
                    }
                }
            }
            HStack {
                Spacer().frame(width: 31)
                Text("0").frame(maxWidth: .infinity, alignment: .leading)
                Text("6").frame(maxWidth: .infinity, alignment: .leading)
                Text("12").frame(maxWidth: .infinity, alignment: .leading)
                Text("18").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityLabel("Listening by weekday and hour")
    }
}

private enum StatsDate {
    static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Helsinki")
        return formatter
    }()

    static func parse(_ text: String) -> Date? { formatter.date(from: text) }
}
