import SwiftUI

// MARK: - Screen

/// Listening stats from musa-stats, drawn on the phone as widgets that the
/// user picks, orders and draws with the chart of their choice.
///
/// It holds nothing itself, so a redraw of the tabs around it stops here.
struct StatsView: View {
    var body: some View { StatsPage() }
}

private struct StatsPage: View {
    @Environment(StatsConnection.self) private var connection
    @Environment(PlayRecorder.self) private var recorder
    @Environment(NetworkMonitor.self) private var network
    @Environment(AppNavigation.self) private var navigation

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
    /// The network changed while a refresh ran.
    @State private var pathChanged = false
    /// Set when a period was picked without asking for `health` first. The
    /// first card that can't reach the server then checks the connection.
    @State private var checksFailures = false
    /// False until the first load, which waits a moment after the launch.
    @State private var hasStarted = false
    @State private var showsEditor = false
    @State private var editingWidget: StatsWidget?

    private var period: StatsPeriod { StatsPeriod(rawValue: periodRaw) ?? .month }

    /// The page's period for pickers. Never nil: a period that isn't one of
    /// their choices shows no checkmark.
    private var pageChoice: Binding<StatsPeriod?> {
        Binding(get: { period }, set: { if let new = $0 { pick(new) } })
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
                    WidgetCard(widget: widget, period: period, token: token, results: results, isUnreachable: connectionError != nil, layout: layout, onUnreachable: cardFailed) {
                        editingWidget = widget
                    }
                    .equatable()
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
        .modifier(StatsPageVisibility())
        .rootTitle("Stats")
        .task {
            // The launch goes first. Opening Stats meanwhile loads at once.
            if navigation.tab != .stats { try? await Task.sleep(for: .seconds(3)) }
            guard !Task.isCancelled, lastRefresh == nil, !isRefreshing else { return }
            await refreshDetached()
        }
        // The refresh runs in its own task: a pull-to-refresh task gets
        // cancelled when the page changes under it, and a cancelled request
        // left the page as it was.
        .refreshable { await refreshDetached() }
        .background {
            StatsTriggers(failures: failures, loadKey: "\(token)|\(periodRaw)", refresh: refreshDetached, isStale: isStale,
                          uploaded: { Task { await refreshDetached() } }, pathChanged: networkChanged,
                          serverChanged: { lastRefresh = nil }, loadRest: loadRest)
        }
        .sheet(isPresented: $editsPeriod) {
            NavigationStack {
                MusaForm {
                    PeriodFields(period: Binding(get: { period }, set: { pick($0) }))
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

    /// Whether the page needs new numbers: it couldn't reach the server, or
    /// its numbers are older than this.
    private func isStale(after seconds: TimeInterval) -> Bool {
        guard connectionError == nil, let lastRefresh else { return true }
        if let sent = recorder.lastUpload, sent > lastRefresh { return true }
        if let reset = recorder.lastReset, reset > lastRefresh { return true }
        return Date().timeIntervalSince(lastRefresh) > seconds
    }

    private func refreshDetached() async {
        await Task { await refresh() }.value
    }

    /// Shows another period. Every widget loads again, as after a refresh,
    /// but without waiting for `health` first.
    private func pick(_ new: StatsPeriod) {
        guard new.rawValue != periodRaw else { return }
        periodRaw = new.rawValue
        if token == 0 { Task { await results.showKept(layout.widgets, period: new, from: connection) } }
        // A running refresh has them load when it's done.
        guard !isRefreshing else { return }
        guard connectionError == nil, token > 0 else {
            Task { await refreshDetached() }
            return
        }
        recorder.flush()
        lastRefresh = Date()
        checksFailures = true
        token += 1
    }

    /// Shows the error card when a picked period couldn't be loaded. Only
    /// once for each period, or a server that answers `health` and nothing
    /// else would be asked without end.
    private func cardFailed(_ error: Error) {
        guard checksFailures, !(error is StatsError) else { return }
        checksFailures = false
        Task { await refreshDetached() }
    }

    private func networkChanged() {
        // Stats loads for the first time by itself, soon after the launch.
        guard hasStarted else { return }
        if isRefreshing {
            pathChanged = true
        } else if isStale(after: 30) || results.entries.values.contains(where: { $0.error != nil }) {
            Task { await refreshDetached() }
        }
    }

    /// Loads the widgets further down the page, one after another, so they
    /// have their numbers when they scroll into view.
    private func loadRest() async {
        // The cards on the screen go first.
        try? await Task.sleep(for: .milliseconds(300))
        for widget in layout.widgets {
            guard !Task.isCancelled, !network.usesCellularQuality else { return }
            if let error = await results.load(widget, period: period, token: token, from: connection), !(error is StatsError) { return }
        }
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
        if !hasStarted {
            hasStarted = true
            Task { await results.showKept(layout.widgets, period: period, from: connection) }
        }
        repeat {
            refreshAgain = false
            pathChanged = false
            checksFailures = false
            recorder.flush()
            do {
                _ = try await connection.data("health")
                connectionError = nil
                failures = 0
                lastRefresh = Date()
                token += 1
            } catch {
                // Joining Wi-Fi or a VPN broke this request, so the next one
                // may get through.
                if pathChanged {
                    refreshAgain = true
                    continue
                }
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

/// Watches everything that makes the page load again. A view of its own, so
/// a tab switch or a play that ends doesn't redraw the page.
private struct StatsTriggers: View {
    let failures: Int
    /// Changes when the widgets have to load.
    let loadKey: String
    let refresh: () async -> Void
    let isStale: (TimeInterval) -> Bool
    let uploaded: () -> Void
    let pathChanged: () -> Void
    let serverChanged: () -> Void
    let loadRest: () async -> Void

    @Environment(StatsConnection.self) private var connection
    @Environment(PlayRecorder.self) private var recorder
    @Environment(NetworkMonitor.self) private var network
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear
            // Numbers from another server are out of date at once.
            .onChange(of: [connection.homeAddress, connection.remoteAddress]) { _, _ in serverChanged() }
            .onChange(of: recorder.lastUpload) { _, _ in
                if navigation.tab == .stats { uploaded() }
            }
            .onChange(of: recorder.lastReset) { _, _ in StatsAnswers.forget() }
            .onChange(of: network.pathChanges) { _, _ in pathChanged() }
            .onChange(of: navigation.tab) { _, tab in
                if tab == .stats, isStale(120) { Task { await refresh() } }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, navigation.tab == .stats, isStale(120) { Task { await refresh() } }
            }
            // Tries again after a failed refresh: 5 s, then 10, 15, up to 30 s apart.
            .task(id: failures) {
                guard failures > 0 else { return }
                try? await Task.sleep(for: .seconds(min(5 * failures, 30)))
                // Only while Stats shows. Coming back to it, or to Musa, tries again.
                guard !Task.isCancelled, navigation.tab == .stats, scenePhase == .active else { return }
                await refresh()
            }
            .task(id: navigation.tab == .stats ? loadKey : "") {
                if navigation.tab == .stats { await loadRest() }
            }
    }
}

/// Tells the charts whether Stats is the open tab. A modifier, so a tab
/// switch doesn't redraw the page it is on.
private struct StatsPageVisibility: ViewModifier {
    @Environment(AppNavigation.self) private var navigation

    func body(content: Content) -> some View {
        content.environment(\.statsPageVisible, navigation.tab == .stats)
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
    /// Called when the numbers couldn't be loaded.
    var onUnreachable: ((Error) -> Void)?
    var onEdit: (() -> Void)?

    @Environment(StatsConnection.self) private var connection
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation

    /// The widget's own timespan, or the page's.
    private var shownPeriod: StatsPeriod { widget.period ?? period }

    private var loadKey: String { StatsResults.key(widget, period: period, token: token) }

    var body: some View {
        let entry = results.slot(for: widget.id).entry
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
                    Text(detail).font(.footnote).foregroundStyle(.secondary).opacity(isCurrent(entry) ? 1 : 0.4)
                }
            }
            if let result = entry?.result {
                if let message = result.emptyMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary).opacity(isCurrent(entry) ? 1 : 0.4)
                } else {
                    StatContentView(result: result, style: widget.style, token: entry?.version ?? 0, onTap: layout == nil ? { _ in } : open)
                        .equatable()
                        // Numbers of the period before, or kept ones, until the new ones come.
                        .opacity(isCurrent(entry) ? 1 : 0.4)
                }
                // The page itself says so when the server is out of reach.
                if !isUnreachable, entry?.isKept == true, let error = entry?.error {
                    Text("Couldn't load this: \(error)").font(.footnote).foregroundStyle(.secondary)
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
        .task(id: loadKey) {
            if let error = await results.load(widget, period: period, token: token, from: connection) { onUnreachable?(error) }
        }
    }

    private func isCurrent(_ entry: StatsResults.Entry?) -> Bool {
        guard let entry, !entry.isKept else { return false }
        return entry.key.hasSuffix("|\(shownPeriod.rawValue)|\(widget.dataKey)")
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

/// The closures aren't compared. They do the same for the same widget, and
/// comparing the rest keeps a redraw of the page away from the cards.
extension WidgetCard: Equatable {
    nonisolated static func == (a: WidgetCard, b: WidgetCard) -> Bool {
        a.widget == b.widget && a.period == b.period && a.token == b.token && a.results === b.results
            && a.isUnreachable == b.isUnreachable && a.layout === b.layout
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
