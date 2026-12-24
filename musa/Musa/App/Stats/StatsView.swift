import SwiftUI

/// The loaded result of each widget, kept while the page scrolls, so a
/// widget that comes back into view doesn't load again.
@MainActor
@Observable
final class StatsResults {
    struct Entry {
        var result: StatResult?
        var error: String?
        /// The load this entry answers: refresh token, period and the widget's data key.
        var key: String
        /// Goes up when the numbers change, which replays the widget's animation.
        var version: Int
    }

    private(set) var entries: [UUID: Entry] = [:]

    func store(_ result: StatResult, key: String, for id: UUID) {
        let old = entries[id]
        let changed = old?.result != result
        entries[id] = Entry(result: result, error: nil, key: key, version: (old?.version ?? 0) + (changed ? 1 : 0))
    }

    func fail(_ message: String, key: String, for id: UUID) {
        var entry = entries[id] ?? Entry(result: nil, error: nil, key: key, version: 0)
        entry.error = message
        // Numbers for another period or setting would show under this one.
        if Self.numbers(entry.key) != Self.numbers(key) { entry.result = nil }
        entry.key = key
        entries[id] = entry
    }

    /// The key without the refresh token: the period and the widget's data key.
    private static func numbers(_ key: String) -> Substring { key.drop { $0 != "|" } }
}

// MARK: - Screen

/// Listening stats from musa-stats, drawn on the phone as widgets that the
/// user picks, orders and draws with the chart of their choice.
struct StatsView: View {
    @Environment(StatsConnection.self) private var connection
    @Environment(PlayRecorder.self) private var recorder
    @Environment(NetworkMonitor.self) private var network
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.scenePhase) private var scenePhase

    @State private var layout = StatsLayout.shared
    @State private var results = StatsResults()
    /// The page's period, kept between launches. Widgets with their own
    /// timespan ignore it.
    @AppStorage("stats.period") private var periodRaw = StatsPeriod.month.rawValue
    @State private var editsPeriod = false
    /// Goes up after each successful refresh. Widgets load again when it changes.
    @State private var token = 0
    @State private var connectionError: String?
    /// Failed refreshes in a row. Each one schedules a retry.
    @State private var failures = 0
    @State private var lastRefresh: Date?
    @State private var isRefreshing = false
    @State private var refreshAgain = false
    @State private var showsEditor = false
    @State private var editingWidget: StatsWidget?

    private var period: StatsPeriod { StatsPeriod(rawValue: periodRaw) ?? .month }

    /// The page's period for pickers. Never nil: a period that isn't one of
    /// their choices shows no checkmark.
    private var pageChoice: Binding<StatsPeriod?> {
        Binding(get: { period }, set: { if let new = $0 { periodRaw = new.rawValue } })
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center) {
                    RootHeader(title: "Stats")
                    GlassIconButton(systemImage: "slider.horizontal.3", label: "Edit the page") { showsEditor = true }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, -8)

                HStack(spacing: 10) {
                    Picker("Period", selection: pageChoice) {
                        ForEach(StatsPeriod.pageChoices) { Text($0.pageTitle).tag($0 as StatsPeriod?) }
                    }
                    .pickerStyle(.segmented)
                    Menu {
                        Picker("Period", selection: pageChoice) {
                            ForEach(StatsPeriod.widgetChoices) { Text($0.title).tag($0 as StatsPeriod?) }
                        }
                        Button("Custom…", systemImage: "slider.horizontal.3") { editsPeriod = true }
                    } label: {
                        Image(systemName: "calendar")
                            .font(.body.weight(.semibold))
                            .frame(width: 34, height: 32)
                            .menuGlass(in: .circle)
                    }
                    .accessibilityLabel("More periods")
                }
                .padding(.horizontal, 20)
                if !StatsPeriod.pageChoices.contains(period) {
                    Text("Showing the last \(period.title)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 20)
                        .padding(.top, -12)
                }

                if let connectionError {
                    errorCard(connectionError)
                }

                if recorder.pendingCount > 0 {
                    Label("\(recorder.pendingCount) plays wait to be sent", systemImage: "arrow.up.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                }

                ForEach(layout.widgets) { widget in
                    WidgetCard(widget: widget, period: period, token: token, results: results, isUnreachable: connectionError != nil, layout: layout) {
                        editingWidget = widget
                    }
                }

                if layout.widgets.isEmpty {
                    ContentUnavailableView {
                        Label("No stats on the page", systemImage: "chart.bar.xaxis")
                    } description: {
                        Text("Add the statistics you want to see.")
                    } actions: {
                        Button("Add stats") { showsEditor = true }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        showsEditor = true
                    } label: {
                        Label("Edit the page", systemImage: "slider.horizontal.3")
                    }
                    if let url = connection.pageURL {
                        Link(destination: url) {
                            Label("Open the full stats page", systemImage: "safari")
                        }
                    }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 20)
            }
            .padding(.vertical, 8)
        }
        .overlay {
            if isRefreshing, lastRefresh == nil, connectionError == nil { ProgressView() }
        }
        .environment(\.statsPageVisible, navigation.tab == .stats)
        .rootTitle("Stats")
        .task { if lastRefresh == nil { await refreshDetached() } }
        // The refresh runs in its own task: a pull-to-refresh task gets
        // cancelled when the page changes under it, and a cancelled request
        // left the page as it was.
        .refreshable { await refreshDetached() }
        .onChange(of: periodRaw) { _, _ in Task { await refreshDetached() } }
        .sheet(isPresented: $editsPeriod) {
            NavigationStack {
                MusaForm {
                    PeriodFields(period: Binding(get: { period }, set: { periodRaw = $0.rawValue }))
                }
                .navigationTitle("Period")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { editsPeriod = false } }
                }
            }
            .presentationDetents([.height(280)])
            .musaTheme()
        }
        // Numbers from another server are out of date at once.
        .onChange(of: [connection.homeAddress, connection.remoteAddress]) { _, _ in lastRefresh = nil }
        .onChange(of: recorder.lastUpload) { _, _ in
            if navigation.tab == .stats { Task { await refreshDetached() } }
        }
        .onChange(of: network.pathChanges) { _, _ in
            if connectionError != nil || results.entries.values.contains(where: { $0.error != nil }) || isStale(after: 30) {
                Task { await refreshDetached() }
            }
        }
        .onChange(of: navigation.tab) { _, tab in
            if tab == .stats, connectionError != nil || isStale(after: 120) { Task { await refreshDetached() } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, navigation.tab == .stats, connectionError != nil || isStale(after: 120) {
                Task { await refreshDetached() }
            }
        }
        // Tries again after a failed refresh: 5 s, then 10, 15, up to 30 s apart.
        .task(id: failures) {
            guard failures > 0 else { return }
            try? await Task.sleep(for: .seconds(min(5 * failures, 30)))
            // Only while Stats shows. Coming back to it, or to Musa, tries again.
            guard !Task.isCancelled, navigation.tab == .stats, scenePhase == .active else { return }
            await refreshDetached()
        }
        .sheet(isPresented: $showsEditor) {
            StatsEditor(layout: layout, period: period, token: token, results: results)
                .musaTheme()
        }
        .sheet(item: $editingWidget) { widget in
            NavigationStack {
                WidgetEditor(widget: binding(for: widget), period: period, token: token, results: results)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { editingWidget = nil }
                        }
                    }
            }
            .musaTheme()
        }
    }

    private func isStale(after seconds: TimeInterval) -> Bool {
        guard let lastRefresh else { return true }
        if let sent = recorder.lastUpload, sent > lastRefresh { return true }
        if let reset = recorder.lastReset, reset > lastRefresh { return true }
        return Date().timeIntervalSince(lastRefresh) > seconds
    }

    private func refreshDetached() async {
        await Task { await refresh() }.value
    }

    /// Checks that musa-stats answers, then has every widget load again. A
    /// refresh asked for while one runs runs once more after it.
    private func refresh() async {
        if isRefreshing {
            refreshAgain = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshAgain = false
            recorder.flush()
            do {
                _ = try await connection.data("health")
                connectionError = nil
                failures = 0
                lastRefresh = Date()
                token += 1
            } catch {
                connectionError = error.localizedDescription
                failures += 1
                return
            }
        } while refreshAgain
    }

    private func binding(for widget: StatsWidget) -> Binding<StatsWidget> {
        Binding {
            layout.widgets.first { $0.id == widget.id } ?? widget
        } set: { updated in
            if let index = layout.widgets.firstIndex(where: { $0.id == widget.id }) {
                layout.widgets[index] = updated
            }
        }
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Can't reach musa-stats", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Text("Musa tries again by itself, and as soon as the network changes. Check that Tailscale is on, or that you're on the home Wi-Fi. The addresses are in Settings, Stats server.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(isRefreshing ? "Trying" : "Try now") { Task { await refreshDetached() } }
                .font(.footnote.weight(.semibold))
                .disabled(isRefreshing)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 20)
    }
}

// MARK: - Widget card

/// One widget: its title, a line of detail and the chart. It loads its own
/// numbers after each refresh, when it's on screen.
struct WidgetCard: View {
    let widget: StatsWidget
    let period: StatsPeriod
    let token: Int
    let results: StatsResults
    /// True when musa-stats didn't answer the page's last refresh.
    var isUnreachable = false
    /// Nil in the editor's preview, which has no menu.
    var layout: StatsLayout?
    var onEdit: (() -> Void)?

    @Environment(StatsConnection.self) private var connection
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation

    /// The widget's own timespan, or the page's.
    private var shownPeriod: StatsPeriod { widget.period ?? period }

    private var loadKey: String { "\(token)|\(shownPeriod.rawValue)|\(widget.dataKey)" }

    var body: some View {
        let entry = results.entries[widget.id]
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(widget.kind.title).font(.headline)
                    Spacer(minLength: 0)
                    if let own = widget.period {
                        Text(own.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.tint.opacity(0.14), in: Capsule())
                            .lineLimit(1)
                    }
                }
                if let detail = entry?.result?.detail, entry?.result?.emptyMessage == nil {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let result = entry?.result {
                if let message = result.emptyMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                } else {
                    StatContentView(result: result, style: widget.style, token: entry?.version ?? 0, onTap: layout == nil ? { _ in } : open)
                        // Numbers of the period before, until the new ones come.
                        .opacity(entry?.key.hasSuffix("|\(shownPeriod.rawValue)|\(widget.dataKey)") == true ? 1 : 0.4)
                }
            } else if let error = entry?.error {
                Text("Couldn't load this: \(error)").font(.footnote).foregroundStyle(.secondary)
            } else if token == 0, isUnreachable {
                Text("No numbers yet. They load when musa-stats answers.").font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 90)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 22))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22))
        .contextMenu { menu }
        .padding(.horizontal, 20)
        .task(id: loadKey) { await load() }
    }

    @ViewBuilder private var menu: some View {
        if let layout {
            if widget.kind.styles.count > 1 {
                Picker("Chart", selection: Binding(get: { widget.style }, set: { layout.setStyle($0, of: widget) })) {
                    ForEach(widget.kind.styles) { style in
                        Label(style.title, systemImage: style.systemImage).tag(style)
                    }
                }
                .pickerStyle(.menu)
            }
            Picker("Timespan", selection: Binding(get: { widget.period }, set: { layout.setPeriod($0, of: widget) })) {
                Text("Same as the page").tag(nil as StatsPeriod?)
                ForEach(periodChoices) { Text($0.title).tag($0 as StatsPeriod?) }
            }
            .pickerStyle(.menu)
            if let onEdit {
                Button("Edit widget", systemImage: "slider.horizontal.3", action: onEdit)
            }
            Button("Move up", systemImage: "arrow.up") { withAnimation { layout.move(widget, by: -1) } }
            Button("Move down", systemImage: "arrow.down") { withAnimation { layout.move(widget, by: 1) } }
            Button("Remove", systemImage: "trash", role: .destructive) { withAnimation { layout.remove(widget) } }
        }
    }

    private func load() async {
        // Token 0 means the page hasn't reached musa-stats yet.
        guard token > 0 else { return }
        let key = loadKey
        let known = results.entries[widget.id]
        guard known?.key != key || known?.error != nil else { return }
        do {
            let result = try await StatsLoader(connection: connection).load(widget, period: shownPeriod)
            results.store(result, key: key, for: widget.id)
        } catch {
            // A widget scrolled away mid-load loads again when it comes back.
            guard !PagedLoader<Track>.isCancellation(error) else { return }
            results.fail(error.localizedDescription, key: key, for: widget.id)
        }
    }

    /// The quick choices, plus the widget's own timespan when it's another one.
    private var periodChoices: [StatsPeriod] {
        var choices = StatsPeriod.widgetChoices
        if let own = widget.period, !choices.contains(own) { choices.insert(own, at: 0) }
        return choices
    }

    private func open(_ entry: StatEntry) {
        switch entry.link {
        case let .track(id):
            Task {
                guard let track = try? await catalog.track(id: id) else {
                    navigation.showToast("Couldn't load \(entry.label) from Tidal.")
                    return
                }
                player.play([track], context: PlayContext(kind: .queue, id: nil, name: "Stats"), startAt: 0)
            }
        case let .artist(artist):
            navigation.open(.artist(artist))
        case let .album(album):
            navigation.open(.album(album))
        case nil:
            break
        }
    }
}

// MARK: - Editing

/// Reorder, remove and add widgets, and open one to pick its chart.
struct StatsEditor: View {
    @Bindable var layout: StatsLayout
    let period: StatsPeriod
    let token: Int
    let results: StatsResults

    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRestore = false

    var body: some View {
        NavigationStack {
            MusaList {
                Section {
                    ForEach($layout.widgets) { $widget in
                        NavigationLink {
                            WidgetEditor(widget: $widget, period: period, token: token, results: results)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: widget.style.systemImage)
                                    .foregroundStyle(.tint)
                                    .frame(width: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(widget.kind.title)
                                    Text([widget.style.title, widget.period?.title].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onMove { layout.widgets.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { layout.widgets.remove(atOffsets: $0) }
                } header: {
                    Text("On the page")
                } footer: {
                    Text("Tap a widget to pick its chart and timespan. Tap Edit to reorder or remove widgets. On the Stats page, touch and hold a widget for the same choices.")
                }

                ForEach(StatsCategory.allCases) { category in
                    Section("Add: \(category.title)") {
                        ForEach(StatsWidgetKind.allCases.filter { $0.category == category }) { kind in
                            addRow(kind)
                        }
                    }
                }

                Section {
                    Button("Restore the default page", role: .destructive) { confirmsRestore = true }
                }
            }
            .navigationTitle("Edit Stats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Restore the default page?", isPresented: $confirmsRestore, titleVisibility: .visible) {
                Button("Restore", role: .destructive) { withAnimation { layout.restoreDefault() } }
            } message: {
                Text("Your own order, charts and added widgets are replaced by the default page.")
            }
        }
    }

    private func addRow(_ kind: StatsWidgetKind) -> some View {
        let count = layout.widgets.filter { $0.kind == kind }.count
        return Button {
            withAnimation { layout.add(kind) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title).foregroundStyle(.primary)
                    Text(kind.summary).font(.caption).foregroundStyle(.secondary)
                    if count > 0 {
                        Text(count == 1 ? "On the page" : "On the page \(count) times")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tint)
                    }
                }
                Spacer()
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One widget's chart and options, with a live preview.
struct WidgetEditor: View {
    @Binding var widget: StatsWidget
    let period: StatsPeriod
    let token: Int
    let results: StatsResults

    var body: some View {
        Form {
            Section("Preview") {
                WidgetCard(widget: widget, period: period, token: token, results: results)
                    .padding(.horizontal, -20)
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    .listRowBackground(Color.clear)
            }
            options.musaRows()
        }
        .musaPage()
        .navigationTitle(widget.kind.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var options: some View {
        if widget.kind.styles.count > 1 {
            Section("Chart") {
                Picker("Chart", selection: $widget.style) {
                    ForEach(widget.kind.styles) { style in
                        Label(style.title, systemImage: style.systemImage).tag(style)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
        if !widget.kind.options.isEmpty {
            Section(widget.kind.optionTitle) {
                Picker(widget.kind.optionTitle, selection: $widget.option) {
                    ForEach(widget.kind.options) { option in
                        Text(option.title).tag(option.value as String?)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
        Section {
            Toggle("Same as the page", isOn: Binding(
                get: { widget.period == nil },
                set: { widget.period = $0 ? nil : (widget.period ?? StatsPeriod(2, .week)) }
            ))
            if widget.period != nil {
                PeriodFields(period: Binding(get: { widget.period ?? period }, set: { widget.period = $0 }))
            }
        } header: {
            Text("Timespan")
        } footer: {
            Text(timespanNote)
        }
        if !widget.kind.limits.isEmpty {
            Section("Items") {
                Picker("Items", selection: $widget.limit) {
                    ForEach(widget.kind.limits, id: \.self) { limit in
                        Text("\(limit)").tag(limit as Int?)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        Section("About") {
            Text(widget.kind.summary).foregroundStyle(.secondary)
        }
    }

    private var timespanNote: String {
        guard let own = widget.period else {
            let page = period == .all ? "all time" : "the last \(period.title)"
            return "Follows the period picked at the top of the Stats page, now \(page)."
        }
        if own == .all { return "Counts all your plays, whatever the page shows." }
        return "Counts the last \(own.title), up to today, whatever the page shows."
    }
}

/// A number and a unit for a period, such as 3 weeks, or all time.
struct PeriodFields: View {
    @Binding var period: StatsPeriod

    var body: some View {
        Picker("Unit", selection: Binding(
            get: { period.unit },
            set: { unit in
                // Keep the span about as long in the new unit.
                let days = Double(period.count) * Self.days(period.unit)
                period = StatsPeriod(Int((days / Self.days(unit)).rounded()), unit)
            }
        )) {
            ForEach(StatsPeriod.Unit.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        if period.unit != .all {
            Stepper(value: Binding(get: { period.count }, set: { period = StatsPeriod($0, period.unit) }), in: period.unit.range) {
                Text("Last \(period.title)").monospacedDigit()
            }
        }
    }

    private static func days(_ unit: StatsPeriod.Unit) -> Double {
        switch unit {
        case .day: 1
        case .week: 7
        case .month: 30.4
        case .year: 365
        case .all: 3650
        }
    }
}
