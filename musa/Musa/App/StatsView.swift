import Charts
import SwiftUI

// MARK: - Response models (see musa-stats/API.md)

private struct StatsResponse<Item: Decodable>: Decodable {
    let item: Item?
    let items: [Item]?
    let bucket: String?
    let seriesBucket: String?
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

private struct TopItem: Decodable, Identifiable {
    let id: String
    let title: String?
    let name: String?
    let image: String?
    let artistNames: [String]?
    let listens: Int
    let minutes: Double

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

// MARK: - Screen

/// Listening stats from musa-stats, drawn on the phone.
struct StatsView: View {
    @Environment(StatsConnection.self) private var connection
    @Environment(PlayRecorder.self) private var recorder
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player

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
    @State private var quality: [BreakdownItem] = []
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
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

                if let summary { summaryTiles(summary) }

                if !timeline.isEmpty {
                    card("Listening time") { timelineChart }
                }
                if !heatmap.isEmpty {
                    card("When you listen") { HeatmapGrid(cells: heatmap) }
                }
                if !topArtists.isEmpty {
                    Carousel(title: "Top artists") {
                        ForEach(topArtists) { artist in
                            NavigationLink(value: Route.artist(ArtistRef(id: artist.id, name: artist.label))) {
                                CoverCard(imageURL: artist.imageURL, title: artist.label, subtitle: "\(artist.listens) listens", circle: true, width: 116)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !topTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        sectionTitle("Top tracks")
                        ForEach(Array(topTracks.prefix(10).enumerated()), id: \.element.id) { index, track in
                            rankedRow(rank: index + 1, item: track) { Task { await play(trackID: track.id) } }
                        }
                    }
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
                }
                if !rising.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        sectionTitle("Rising")
                        ForEach(rising) { item in
                            Button {
                                Task { await play(trackID: item.id) }
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(url: item.image.flatMap(URL.init(string:)), size: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.label).lineLimit(1)
                                        Text(item.artistNames?.joined(separator: ", ") ?? "")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Label("+\(item.change)", systemImage: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tint)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 20)
                        }
                    }
                }
                if !quality.isEmpty {
                    card("Quality") { qualityChart }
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
        .navigationTitle("Stats")
        .task(id: period) { await load() }
        .refreshable {
            recorder.flush()
            await load()
        }
    }

    // MARK: - Pieces

    private func summaryTiles(_ summary: Summary) -> some View {
        let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return LazyVGrid(columns: columns, spacing: 10) {
            tile("Listens", "\(summary.listens)", change: change(summary.listens, summary.previous?.listens))
            tile("Hours", String(format: "%.1f", summary.minutes / 60), change: change(Int(summary.minutes), summary.previous.map { Int($0.minutes) }))
            tile("Tracks", "\(summary.tracks)", change: change(summary.tracks, summary.previous?.tracks))
            tile("Artists", "\(summary.artists)", change: change(summary.artists, summary.previous?.artists))
            tile("Skip rate", summary.skipRate.map { "\(Int(($0 * 100).rounded())) %" } ?? "–", change: nil)
            tile("Streak", "\(streaks?.currentDays ?? 0) d", change: streaks.map { "Best \($0.longestDays) d" })
        }
        .padding(.horizontal, 20)
    }

    private func tile(_ title: String, _ value: String, change: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
            Text(change ?? " ").font(.caption2.weight(.semibold)).foregroundStyle(.tint).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    private func change(_ now: Int, _ before: Int?) -> String? {
        guard let before, before > 0 else { return nil }
        let percent = Int((Double(now - before) / Double(before) * 100).rounded())
        return percent >= 0 ? "+\(percent) %" : "\(percent) %"
    }

    private var timelineChart: some View {
        Chart(timeline) { point in
            BarMark(
                x: .value("Date", StatsDate.parse(point.t) ?? .now, unit: calendarUnit),
                y: .value("Minutes", point.minutes)
            )
            .foregroundStyle(.tint)
            .cornerRadius(3)
        }
        .chartYAxisLabel("min")
        .frame(height: 180)
    }

    private var calendarUnit: Calendar.Component {
        switch bucket {
        case "week": .weekOfYear
        case "month": .month
        default: .day
        }
    }

    private var qualityChart: some View {
        Chart(quality) { item in
            SectorMark(angle: .value("Listens", item.listens), innerRadius: .ratio(0.6), angularInset: 2)
                .foregroundStyle(by: .value("Quality", qualityName(item.value)))
                .cornerRadius(4)
        }
        .frame(height: 180)
    }

    private func qualityName(_ value: String) -> String {
        switch value {
        case "HI_RES_LOSSLESS": "Hi-res"
        case "LOSSLESS": "Lossless"
        case "HIGH": "AAC 320"
        case "LOW": "AAC 96"
        default: value.capitalized
        }
    }

    private func rankedRow(rank: Int, item: TopItem, action: @escaping () -> Void) -> some View {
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
                Text("\(item.listens)")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.tint)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.title2.bold()).padding(.horizontal, 20).padding(.bottom, 6)
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content()
        }
        .padding(16)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 20)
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

    // MARK: - Loading

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        let periodItem = URLQueryItem(name: "period", value: period.rawValue)
        do {
            let summaryResponse: StatsResponse<Summary> = try await fetch("summary", [periodItem])
            summary = summaryResponse.item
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
        async let qualityResponse: StatsResponse<BreakdownItem>? = try? fetch("breakdown", [periodItem, URLQueryItem(name: "by", value: "quality")])

        streaks = await streakResponse?.item
        let timelineData = await timelineResponse
        timeline = timelineData?.items ?? []
        bucket = timelineData?.bucket ?? timelineData?.seriesBucket ?? "day"
        heatmap = await heatResponse?.items ?? []
        topArtists = await artistsResponse?.items ?? []
        topTracks = await tracksResponse?.items ?? []
        topAlbums = await albumsResponse?.items ?? []
        rising = (await risingResponse?.items ?? []).filter { $0.change > 0 }
        quality = await qualityResponse?.items ?? []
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

/// Seven rows of 24 cells, Monday first. Darker cells mean more listening.
private struct HeatmapGrid: View {
    let cells: [HeatCell]

    private let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        let peak = max(cells.map(\.minutes).max() ?? 1, 1)
        let lookup = Dictionary(cells.map { ($0.id, $0.minutes) }, uniquingKeysWith: { first, _ in first })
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
                            .fill(.tint.opacity(minutes == 0 ? 0.08 : 0.2 + 0.8 * minutes / peak))
                            .aspectRatio(1, contentMode: .fit)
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
