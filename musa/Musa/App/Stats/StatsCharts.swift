import Charts
import SwiftUI

/// How long the stats animations run. Long enough to see while scrolling slowly.
enum StatsMotion {
    static let duration = 1.4
    /// The extra wait for each next item in a list, bar or tile.
    static let step = 0.07

    static func grow(_ index: Int = 0) -> Animation {
        .smooth(duration: duration).delay(Double(index) * step)
    }
}

extension EnvironmentValues {
    /// False while the Stats page isn't the visible tab, so its widgets wait
    /// to animate until it is.
    @Entry var statsPageVisible = true
}

/// Gives its content `shown`, which turns true when at least `threshold` of
/// it is on screen and the Stats tab is showing. After each new load it turns
/// false and true again, so the content animates where it can be seen.
struct RevealOnScroll<Content: View>: View {
    let token: Int
    var threshold = 0.5
    @ViewBuilder let content: (Bool) -> Content

    @State private var pageVisible = false
    @State private var shown = false
    @State private var isVisible = false
    @State private var playedToken: Int?

    var body: some View {
        content(shown)
            .onScrollVisibilityChange(threshold: threshold) { visible in
                isVisible = visible
                play()
            }
            // Read by a view of its own, so opening or leaving Stats doesn't
            // build every chart again.
            .background {
                PageVisibilityReader { visible in
                    pageVisible = visible
                    play()
                }
            }
            .onChange(of: token) { _, _ in
                // Back to the start without animating, then grow again.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { shown = false }
                playedToken = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(80))
                    play()
                }
            }
    }

    private func play() {
        guard isVisible, pageVisible, playedToken != token else { return }
        playedToken = token
        shown = true
    }
}

/// Calls `changed` with whether Stats is the open tab, first when it appears.
private struct PageVisibilityReader: View {
    let changed: (Bool) -> Void
    @Environment(\.statsPageVisible) private var visible

    var body: some View {
        Color.clear.onChange(of: visible, initial: true) { _, visible in changed(visible) }
    }
}

/// A number that counts up as it animates.
struct RollingNumber: View, Animatable {
    var value: Double
    let format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(format(value)).monospacedDigit()
    }
}

/// The colours for charts with several series: the theme's tint first.
enum StatsPalette {
    /// Far enough apart to tell genres apart in a legend: teal, mint and
    /// cyan together looked alike.
    static let colors: [Color] = [.orange, .teal, .pink, .yellow, .indigo, .green, .brown, .red]

    /// The first colour is the accent, passed as a colour from the
    /// environment's `musaAccent`, not as `.tint`, which a chart's colour
    /// scale may draw in the system's accent.
    static func style(_ index: Int, accent: Color) -> AnyShapeStyle {
        index == 0 ? AnyShapeStyle(accent) : AnyShapeStyle(colors[(index - 1) % colors.count])
    }

    static func styles(for names: [String], accent: Color) -> [AnyShapeStyle] {
        names.enumerated().map { index, name in
            name == "Other" ? AnyShapeStyle(Color.gray.opacity(0.5)) : style(index, accent: accent)
        }
    }
}

// MARK: - Content

/// Draws a widget's result in its chosen style.
struct StatContentView: View {
    let result: StatResult
    let style: ChartStyle
    let token: Int
    let onTap: (StatEntry) -> Void

    var body: some View {
        switch result.content {
        case let .tiles(tiles):
            RevealOnScroll(token: token) { shown in TilesGrid(tiles: tiles, shown: shown) }
        case let .entries(entries, ordered):
            entriesView(entries, ordered: ordered)
        case let .series(series, bucket, percent):
            RevealOnScroll(token: token) { shown in
                SeriesChart(series: series, bucket: bucket, percent: percent, style: style, shown: shown)
            }
        case let .mix(columns, names, bucket):
            RevealOnScroll(token: token) { shown in
                MixChart(columns: columns, names: names, bucket: bucket, style: style, shown: shown)
            }
        case let .heatmap(cells):
            RevealOnScroll(token: token) { shown in HeatmapGrid(cells: cells, shown: shown) }
        }
    }

    @ViewBuilder private func entriesView(_ entries: [StatEntry], ordered: Bool) -> some View {
        switch style {
        case .list:
            EntryList(entries: entries, token: token, onTap: onTap)
        case .carousel:
            RevealOnScroll(token: token, threshold: 0.3) { shown in EntryCarousel(entries: entries, shown: shown, onTap: onTap) }
        case .bars:
            RevealOnScroll(token: token, threshold: min(0.5, 5 / Double(max(entries.count, 1)))) { shown in HorizontalBars(entries: entries, shown: shown) }
        case .donut, .pie:
            RevealOnScroll(token: token) { shown in ShareDonut(entries: entries, hole: style == .donut, shown: shown) }
        case .line, .area:
            RevealOnScroll(token: token) { shown in EntryLine(entries: entries, area: style == .area, shown: shown) }
        default:
            RevealOnScroll(token: token) { shown in EntryColumns(entries: entries, shown: shown) }
        }
    }
}

/// `onTap` isn't compared: it opens the entry it gets, whichever body made it.
extension StatContentView: Equatable {
    nonisolated static func == (a: StatContentView, b: StatContentView) -> Bool {
        a.token == b.token && a.style == b.style && a.result == b.result
    }
}

// MARK: - Tiles

private struct TilesGrid: View {
    let tiles: [StatTile]
    let shown: Bool

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                VStack(alignment: .leading, spacing: 4) {
                    Text(tile.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    RollingNumber(value: shown ? tile.value : 0, format: tile.text)
                        .font(.title2.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .animation(StatsMotion.grow(index), value: shown)
                    Text(tile.note ?? " ").font(.caption2.weight(.semibold)).foregroundStyle(.tint).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                .scaleEffect(shown ? 1 : 0.92)
                .opacity(shown ? 1 : 0.3)
                .animation(StatsMotion.grow(index), value: shown)
            }
        }
    }
}

// MARK: - Lists

/// Ranked rows. Each row grows in on its own as it scrolls into view.
private struct EntryList: View {
    let entries: [StatEntry]
    let token: Int
    let onTap: (StatEntry) -> Void

    var body: some View {
        let peak = max(entries.map(\.value).max() ?? 1, 0.0001)
        VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                RevealOnScroll(token: token, threshold: 0.9) { shown in
                    EntryRow(rank: index + 1, entry: entry, fraction: entry.value / peak, shown: shown, onTap: onTap)
                }
            }
        }
    }
}

private struct EntryRow: View {
    let rank: Int
    let entry: StatEntry
    let fraction: Double
    let shown: Bool
    let onTap: (StatEntry) -> Void

    var body: some View {
        Button { onTap(entry) } label: {
            HStack(spacing: 12) {
                Text("\(rank)")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                if entry.imageURL != nil || entry.link != nil {
                    ArtworkView(url: entry.imageURL, size: 44, circle: entry.circle)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.label).lineLimit(1)
                    if let subtitle = entry.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    // A thin bar that shows the value against the top item.
                    Capsule()
                        .fill(.tint.opacity(0.6))
                        .frame(height: 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .scaleEffect(x: shown ? max(fraction, 0.02) : 0.001, anchor: .leading)
                        .animation(StatsMotion.grow(), value: shown)
                }
                Spacer(minLength: 4)
                if entry.spark.count > 1 {
                    SparkShape(values: entry.spark)
                        .trim(from: 0, to: shown ? 1 : 0)
                        .stroke(.tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 52, height: 22)
                        .animation(.easeInOut(duration: StatsMotion.duration).delay(0.2), value: shown)
                }
                if !entry.valueText.isEmpty {
                    Text(entry.valueText)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(shown ? 1 : 0)
        .offset(x: shown ? 0 : 40)
        .animation(.smooth(duration: 0.9), value: shown)
    }
}

/// A small line of values, drawn from the left as it appears.
struct SparkShape: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1 else { return path }
        let peak = max(values.max() ?? 1, 0.0001)
        for (index, value) in values.enumerated() {
            let point = CGPoint(
                x: rect.width * CGFloat(index) / CGFloat(values.count - 1),
                y: rect.height * (1 - CGFloat(value / peak)) * 0.9 + rect.height * 0.05
            )
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

private struct EntryCarousel: View {
    let entries: [StatEntry]
    let shown: Bool
    let onTap: (StatEntry) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    Button { onTap(entry) } label: {
                        CoverCard(imageURL: entry.imageURL, title: entry.label, subtitle: entry.subtitle,
                                  circle: entry.circle, width: entry.circle ? 116 : 132)
                    }
                    .buttonStyle(.plain)
                    .scaleEffect(shown ? 1 : 0.6)
                    .opacity(shown ? 1 : 0)
                    .animation(.spring(response: 0.8, dampingFraction: 0.75).delay(Double(index) * StatsMotion.step * 1.5), value: shown)
                }
            }
        }
        // The cards reach the card's edges, not past them to the screen's.
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .padding(.horizontal, -16)
    }
}

// MARK: - Category charts

private struct HorizontalBars: View {
    let entries: [StatEntry]
    let shown: Bool

    var body: some View {
        let peak = max(entries.map(\.value).max() ?? 1, 0.0001)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.label).font(.subheadline).lineLimit(1)
                        Spacer()
                        Text(entry.valueText).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Capsule()
                        .fill(.tint)
                        .frame(height: 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .scaleEffect(x: shown ? max(entry.value / peak, 0.01) : 0.001, anchor: .leading)
                        .animation(StatsMotion.grow(index), value: shown)
                }
                .opacity(shown ? 1 : 0.2)
                .animation(StatsMotion.grow(index), value: shown)
            }
        }
    }
}

private struct EntryColumns: View {
    @Environment(\.musaAccent) private var accent
    let entries: [StatEntry]
    let shown: Bool

    var body: some View {
        let peak = max(entries.map(\.value).max() ?? 1, 0.0001)
        let every = max(1, Int((Double(entries.count) / 8).rounded(.up)))
        let labels = entries.enumerated().filter { $0.offset % every == 0 }.map(\.element.label)
        Chart(entries) { entry in
            BarMark(x: .value("Item", entry.label), y: .value("Value", shown ? entry.value : 0))
                .foregroundStyle(accent)
                .cornerRadius(3)
        }
        .chartYScale(domain: 0...peak)
        .chartXAxis {
            AxisMarks(values: labels) { _ in
                AxisValueLabel()
            }
        }
        .chartYAxis(.hidden)
        .frame(height: 170)
        .animation(.smooth(duration: StatsMotion.duration), value: shown)
    }
}

private struct EntryLine: View {
    @Environment(\.musaAccent) private var accent
    let entries: [StatEntry]
    let area: Bool
    let shown: Bool

    var body: some View {
        let peak = max(entries.map(\.value).max() ?? 1, 0.0001)
        let every = max(1, Int((Double(entries.count) / 8).rounded(.up)))
        let labels = entries.enumerated().filter { $0.offset % every == 0 }.map(\.element.label)
        Chart(entries) { entry in
            if area {
                AreaMark(x: .value("Item", entry.label), y: .value("Value", shown ? entry.value : 0))
                    .foregroundStyle(accent.opacity(0.35))
                    .interpolationMethod(.catmullRom)
            }
            LineMark(x: .value("Item", entry.label), y: .value("Value", shown ? entry.value : 0))
                .foregroundStyle(accent)
                .interpolationMethod(.catmullRom)
            // One point makes no line.
            if entries.count == 1 {
                PointMark(x: .value("Item", entry.label), y: .value("Value", shown ? entry.value : 0))
                    .foregroundStyle(accent)
            }
        }
        .chartYScale(domain: 0...peak)
        .chartXAxis {
            AxisMarks(values: labels) { _ in
                AxisValueLabel()
            }
        }
        .chartYAxis(.hidden)
        .frame(height: 170)
        .animation(.smooth(duration: StatsMotion.duration), value: shown)
    }
}

/// A donut or pie of the six largest items and "Other", with a legend.
private struct ShareDonut: View {
    @Environment(\.musaAccent) private var accent
    let entries: [StatEntry]
    let hole: Bool
    let shown: Bool

    /// True when every entry has the server's share of all listening.
    /// Then "Other" is the rest of the listening, not just the items cut.
    private var usesShares: Bool { !entries.isEmpty && entries.allSatisfy { $0.share != nil } }

    private var slices: [StatEntry] {
        if usesShares {
            var positive = entries.filter { ($0.share ?? 0) > 0 }
            for index in positive.indices { positive[index].value = positive[index].share ?? 0 }
            let shown = positive.count > 7 ? Array(positive.prefix(6)) : positive
            let rest = 1 - shown.reduce(0) { $0 + $1.value }
            return rest > 0.005 ? shown + [StatEntry(id: "Other", label: "Other", value: rest, valueText: "")] : shown
        }
        let positive = entries.filter { $0.value > 0 }
        guard positive.count > 7 else { return positive }
        let rest = positive.dropFirst(6).reduce(0) { $0 + $1.value }
        return Array(positive.prefix(6)) + [StatEntry(id: "Other", label: "Other", value: rest, valueText: "")]
    }

    var body: some View {
        let parts = slices
        let total = usesShares ? 1 : max(parts.reduce(0) { $0 + $1.value }, 0.0001)
        let names = parts.map(\.label)
        let styles = StatsPalette.styles(for: names, accent: accent)
        HStack(spacing: 16) {
            Chart(parts) { part in
                SectorMark(angle: .value("Value", part.value), innerRadius: .ratio(hole ? 0.6 : 0), angularInset: 1.5)
                    .foregroundStyle(by: .value("Name", part.label))
                    .cornerRadius(4)
            }
            .chartForegroundStyleScale(domain: names, range: styles)
            .chartLegend(.hidden)
            .frame(width: 130, height: 130)
            .rotationEffect(.degrees(shown ? 0 : -160))
            .scaleEffect(shown ? 1 : 0.5)
            .opacity(shown ? 1 : 0)
            .animation(.smooth(duration: StatsMotion.duration), value: shown)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                    HStack(spacing: 6) {
                        Circle().fill(styles[index]).frame(width: 8, height: 8)
                        Text(part.label).lineLimit(1)
                        Spacer()
                        Text(StatsFormat.percent(part.value / total))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    .opacity(shown ? 1 : 0)
                    .offset(x: shown ? 0 : 16)
                    .animation(StatsMotion.grow(index + 2), value: shown)
                }
            }
        }
    }
}

// MARK: - Time charts

private struct SeriesChart: View {
    @Environment(\.musaAccent) private var accent
    let series: [StatSeries]
    let bucket: Calendar.Component
    let percent: Bool
    let style: ChartStyle
    let shown: Bool

    /// Shares aren't stacked: two percentages on top of each other mean
    /// nothing, and went past the top of a 0 to 100 % chart.
    private var stacks: Bool { !percent && style != .line && series.count > 1 }

    var body: some View {
        let names = series.map(\.name)
        let peak = yPeak
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(series) { line in
                    ForEach(line.points) { point in
                        mark(line.name, point)
                    }
                    // One point makes no line.
                    if style == .line || style == .area, line.points.count == 1, let only = line.points.first {
                        PointMark(x: .value("Date", only.date, unit: bucket), y: .value("Value", shown ? only.value : 0))
                            .foregroundStyle(by: .value("Series", line.name))
                    }
                }
            }
            .chartForegroundStyleScale(domain: names, range: StatsPalette.styles(for: names, accent: accent))
            .chartLegend(.hidden)
            .chartYScale(domain: 0...peak)
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(percent ? StatsFormat.percent(number) : StatsFormat.number(number))
                        }
                    }
                }
            }
            .chartXAxis { Self.dateAxis }
            .frame(height: 180)
            .animation(.smooth(duration: StatsMotion.duration), value: shown)
            if series.count > 1 {
                Legend(names: names)
            }
        }
    }

    /// Dates along the bottom. Aligned marks keep the first and last label
    /// inside the chart; centred, the last one was cut to "Nov...".
    static var dateAxis: some AxisContent {
        AxisMarks(preset: .aligned) { _ in
            AxisGridLine()
            AxisTick()
            AxisValueLabel()
        }
    }

    private var yPeak: Double {
        if percent { return 1 }
        if stacks {
            var sums: [Date: Double] = [:]
            for line in series { for point in line.points { sums[point.date, default: 0] += point.value } }
            return max(sums.values.max() ?? 1, 1)
        }
        return max(series.flatMap(\.points).map(\.value).max() ?? 1, 1)
    }

    @ChartContentBuilder
    private func mark(_ name: String, _ point: StatPoint) -> some ChartContent {
        let value = shown ? point.value : 0
        switch style {
        case .line:
            LineMark(x: .value("Date", point.date, unit: bucket), y: .value("Value", value), series: .value("Series", name))
                .foregroundStyle(by: .value("Series", name))
                .interpolationMethod(.catmullRom)
        case .area:
            AreaMark(x: .value("Date", point.date, unit: bucket), y: .value("Value", value),
                     stacking: stacks ? .standard : .unstacked)
                .foregroundStyle(by: .value("Series", name))
                .interpolationMethod(.catmullRom)
                // Areas that overlap let the one behind show through.
                .opacity(stacks || series.count < 2 ? 1 : 0.5)
        default:
            if stacks || series.count < 2 {
                BarMark(x: .value("Date", point.date, unit: bucket), y: .value("Value", value))
                    .foregroundStyle(by: .value("Series", name))
                    .cornerRadius(2)
            } else {
                // Side by side rather than stacked.
                BarMark(x: .value("Date", point.date, unit: bucket), y: .value("Value", value))
                    .foregroundStyle(by: .value("Series", name))
                    .position(by: .value("Series", name))
                    .cornerRadius(2)
            }
        }
    }
}

/// Each bucket's shares, such as the genre mix of each week.
private struct MixChart: View {
    @Environment(\.musaAccent) private var accent
    let columns: [MixColumn]
    let names: [String]
    let bucket: Calendar.Component
    let style: ChartStyle
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(columns) { column in
                    ForEach(column.parts) { part in
                        mark(column.date, part)
                        // One point makes no line.
                        if style == .line || style == .area, columns.count == 1 {
                            PointMark(x: .value("Date", column.date, unit: bucket), y: .value("Share", shown ? part.share : 0))
                                .foregroundStyle(by: .value("Genre", part.name))
                        }
                    }
                }
            }
            .chartForegroundStyleScale(domain: names, range: StatsPalette.styles(for: names, accent: accent))
            .chartLegend(.hidden)
            .chartYScale(domain: 0...1)
            .chartYAxis {
                AxisMarks(values: [0, 0.5, 1]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = value.as(Double.self) { Text(StatsFormat.percent(number)) }
                    }
                }
            }
            .chartXAxis { SeriesChart.dateAxis }
            .frame(height: 200)
            .animation(.smooth(duration: StatsMotion.duration), value: shown)
            Legend(names: names)
        }
    }

    @ChartContentBuilder
    private func mark(_ date: Date, _ part: MixPart) -> some ChartContent {
        let share = shown ? part.share : 0
        switch style {
        case .line:
            LineMark(x: .value("Date", date, unit: bucket), y: .value("Share", share), series: .value("Genre", part.name))
                .foregroundStyle(by: .value("Genre", part.name))
                .interpolationMethod(.catmullRom)
        case .area:
            AreaMark(x: .value("Date", date, unit: bucket), y: .value("Share", share), stacking: .standard)
                .foregroundStyle(by: .value("Genre", part.name))
                .interpolationMethod(.catmullRom)
        default:
            BarMark(x: .value("Date", date, unit: bucket), y: .value("Share", share), stacking: .standard)
                .foregroundStyle(by: .value("Genre", part.name))
        }
    }
}

private struct Legend: View {
    @Environment(\.musaAccent) private var accent
    let names: [String]

    var body: some View {
        let styles = StatsPalette.styles(for: names, accent: accent)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { items(styles) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), alignment: .leading)], alignment: .leading, spacing: 4) {
                items(styles)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private func items(_ styles: [AnyShapeStyle]) -> some View {
        ForEach(Array(names.enumerated()), id: \.offset) { index, name in
            HStack(spacing: 4) {
                Circle().fill(styles[index]).frame(width: 8, height: 8)
                Text(name).lineLimit(1)
            }
        }
    }
}

// MARK: - Heatmap

/// Seven rows of 24 cells, Monday first. Darker cells mean more listening.
/// The cells pop in hour by hour.
private struct HeatmapGrid: View {
    let cells: [HeatCell]
    let shown: Bool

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
                            .fill(.tint.opacity(minutes == 0 || !shown ? 0.08 : 0.2 + 0.8 * minutes / peak))
                            .aspectRatio(1, contentMode: .fit)
                            .scaleEffect(shown ? 1 : 0.3)
                            .animation(.spring(response: 0.6, dampingFraction: 0.7).delay(Double(hour) * 0.04 + Double(weekday) * 0.02), value: shown)
                    }
                }
            }
            HStack {
                Spacer().frame(width: 31)
                ForEach(["0", "6", "12", "18"], id: \.self) { label in
                    Text(label).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityLabel("Listening by weekday and hour")
    }
}
