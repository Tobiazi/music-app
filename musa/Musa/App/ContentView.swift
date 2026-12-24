import Combine
import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(TidalAuth.self) private var auth

    var body: some View {
        Group {
            if auth.isLoggedIn {
                MainView()
            } else {
                LoginView()
            }
        }
        .musaTheme()
    }
}

/// Five pages side by side that swipe like a pager, with the mini player and
/// a glass tab bar floating over them. Home is the first page and opens first,
/// so the pager and the tab bar agree before the pager has laid out.
private struct MainView: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(LibraryState.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(SessionRecorder.self) private var sessionRecorder
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.scenePhase) private var scenePhase
    /// Counters that trigger the tab haptics. See `TabHaptics`.
    @State private var swipeTick = 0
    @State private var landTick = 0
    @State private var landedTab: AppTab = .home
    @State private var scrolledTab: AppTab? = .home
    /// The height of the mini player and tab bar. Every page's scroll views
    /// get this much room at the bottom, so nothing ends up behind them.
    @State private var dockHeight: CGFloat = 140
    /// The tabs whose pages are built. Only Home is there in the first frame,
    /// so the launch doesn't wait for the other four. They follow in the next
    /// moments, or at once when a tab opens. A built page is never taken away.
    @State private var built: Set<AppTab> = [.home]

    var body: some View {
        @Bindable var navigation = navigation
        ZStack(alignment: .bottom) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(AppTab.allCases) { tab in
                        Group {
                            if built.contains(tab) {
                                page(tab).transition(.identity)
                            } else {
                                UnbuiltPage()
                            }
                        }
                        .contentMargins(.bottom, dockHeight + 8, for: .scrollContent)
                        .contentMargins(.bottom, dockHeight, for: .scrollIndicators)
                        .containerRelativeFrame(.horizontal)
                        .id(tab)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrolledTab)
            .scrollIndicators(.hidden)
            .scrollDisabled(!navigation.canSwipeTabs)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollPhaseChange { _, phase in
                // Every page can come into view while it moves.
                if phase != .idle { $built.build(AppTab.allCases) }
                if phase == .idle, navigation.tab != landedTab {
                    landedTab = navigation.tab
                    landTick += 1
                }
            }

            // The dock stays where it is and the keyboard slides over it. Its
            // layer fills the screen and ignores the keyboard's safe area, so
            // the keyboard never pushes it up.
            // No spacing: the space above the tab bar belongs to the mini
            // player, which scrubs there too.
            VStack(spacing: 0) {
                if let selection = navigation.activeSelection {
                    SelectionBar(selection: selection)
                        .padding(.bottom, MiniScrubber.gap)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    MiniPlayerView()
                }
                MusaTabBar(built: $built)
            }
            .animation(.snappy, value: navigation.activeSelection == nil)
            .padding(.horizontal, 12)
            // Reaches 10 points into the home indicator's safe area, where the
            // system tab bar of other apps sits.
            .padding(.bottom, -10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .background(KeyboardDismissal())
        .background(TouchRecording())
        .onChange(of: navigation.screenDescription, initial: true) { _, screen in
            sessionRecorder.screenChanged(to: screen)
        }
        // A small red dot under the notch while a session is recorded.
        .overlay(alignment: .top) {
            if sessionRecorder.isRecording {
                Circle()
                    .fill(.red)
                    .frame(width: 7, height: 7)
                    .padding(.top, 36)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityLabel("Recording a session")
            }
        }
        .overlay(alignment: .top) { ToastView() }
        // In the replay test, the screen's name for the test to read, so it
        // can tell when the replay went somewhere the recording didn't.
        .overlay(alignment: .topLeading) {
            if TestMode.isOn {
                Text(navigation.screenDescription)
                    .font(.system(size: 1))
                    .opacity(0.02)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityLabel(navigation.screenDescription)
                    .accessibilityIdentifier("musa.screen")
            }
        }
        .onChange(of: scrolledTab) { _, new in
            if let new, new != navigation.tab {
                $built.build([new])
                navigation.tab = new
                swipeTick += 1
            }
        }
        .sensoryFeedback(.selection, trigger: navigation.tab) { _, _ in settings.tabHaptics == .once }
        .sensoryFeedback(.selection, trigger: swipeTick) { _, _ in settings.tabHaptics == .twice }
        .sensoryFeedback(.selection, trigger: landTick) { _, _ in settings.tabHaptics == .twice }
        .onChange(of: navigation.tab) { _, new in
            $built.build([new])
            if scrolledTab != new {
                withAnimation(.snappy) { scrolledTab = new }
            }
        }
        .sheet(isPresented: $navigation.showsNowPlaying) {
            NowPlayingView()
                .musaTheme()
        }
        // While Now Playing is open it presents the sheet itself. From here
        // the sheet would wait until Now Playing closed.
        .addToPlaylistSheet(Binding(
            get: { navigation.showsNowPlaying ? nil : navigation.addToPlaylist },
            set: { navigation.addToPlaylist = $0 }
        ))
        .creditsSheet(Binding(
            get: { navigation.showsNowPlaying ? nil : navigation.credits },
            set: { navigation.credits = $0 }
        ))
        // musa://album/123, or musa://open?url=<a Tidal link> from a shortcut
        // in the share sheet.
        .onOpenURL { url in
            if let link = TidalLink(url: url) {
                Task { await navigation.open(link, catalog: catalog, player: player) }
            } else {
                navigation.showToast("Musa can't open that link.")
            }
        }
        // A new login starts on Home, wherever the last one was logged out.
        .onAppear {
            navigation.tab = .home
            LaunchTime.firstPageAppeared()
        }
        .task { await library.refresh() }
        // One page at a time, so none of them holds up a frame for long.
        .task {
            try? await Task.sleep(for: .milliseconds(150))
            for tab in AppTab.allCases where tab != .home {
                guard !Task.isCancelled else { return }
                $built.build([tab])
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await library.refreshIfStale() } }
        }
        .onChange(of: network.kind) { old, new in
            if old == .offline, new != .offline { Task { await library.refreshIfStale() } }
        }
    }

    @ViewBuilder private func page(_ tab: AppTab) -> some View {
        @Bindable var navigation = navigation
        switch tab {
        case .stats:
            NavigationStack(path: $navigation.statsPath) {
                StatsView().tabRoot(.stats).musaDestinations()
            }
        case .library:
            NavigationStack(path: $navigation.libraryPath) {
                LibraryView().tabRoot(.library).musaDestinations()
            }
        case .home:
            NavigationStack(path: $navigation.homePath) {
                HomeView().tabRoot(.home).musaDestinations()
            }
        case .search:
            NavigationStack(path: $navigation.searchPath) {
                SearchView().tabRoot(.search).musaDestinations()
            }
        case .settings:
            // Settings' pages open with plain navigation links, so going back
            // to its first screen builds the stack anew.
            NavigationStack {
                SettingsView().tabRoot(.settings)
            }
            .id(navigation.settingsRootID)
        }
    }
}

/// In place of a tab that isn't built yet, in the pages' colour.
private struct UnbuiltPage: View {
    @Environment(\.musaPalette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        (palette?.page(scheme) ?? Color(.systemBackground)).ignoresSafeArea()
    }
}

private extension Binding where Value == Set<AppTab> {
    /// Adds tabs to the built ones without an animation, or a page would
    /// fade in when the tab bar opens it.
    func build(_ tabs: [AppTab]) {
        guard !wrappedValue.isSuperset(of: tabs) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { wrappedValue.formUnion(tabs) }
    }
}

/// Five icons in a glass capsule. The selected one sits on a tinted pill.
/// Like the system tab bar, pressing grows the bar a little, and sliding the
/// finger along it moves the pill; letting go opens the tab under the finger.
/// Tapping the open tab again goes back to its first screen.
private struct MusaTabBar: View {
    /// The tabs whose pages are built. The one that opens is added first.
    @Binding var built: Set<AppTab>

    @Environment(AppNavigation.self) private var navigation
    @Environment(AppSettings.self) private var settings
    @Namespace private var selection
    /// The tab under the finger while the bar is pressed.
    @State private var pressed: AppTab?
    /// Ends also when iOS cancels the drag, which never reaches `onEnded`.
    @GestureState private var isDragging = false
    @State private var width: CGFloat = 1

    private let inset: CGFloat = 5

    var body: some View {
        let highlighted = pressed ?? navigation.tab
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                tabLabel(tab)
                    .foregroundStyle(highlighted == tab ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background {
                        if highlighted == tab {
                            Capsule()
                                .fill(.tint.opacity(pressed == nil ? 0.2 : 0.3))
                                .matchedGeometryEffect(id: "selected", in: selection)
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel(tab.title)
                    .accessibilityIdentifier("tab.\(tab.rawValue)")
                    .accessibilityAddTraits(navigation.tab == tab ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { open(tab) }
            }
        }
        .padding(inset)
        .contentShape(Capsule())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isDragging) { _, dragging, _ in dragging = true }
                .onChanged { value in
                    let tab = tab(at: value.location.x)
                    if pressed != tab {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { pressed = tab }
                    }
                }
                .onEnded { value in
                    let tab = tab(at: value.location.x)
                    let slid = tab != self.tab(at: value.startLocation.x)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { pressed = nil }
                    if tab == navigation.tab {
                        if !slid { navigation.reselect(tab) }
                    } else {
                        open(tab)
                    }
                }
        )
        .onDragCancelled(isDragging, value: $pressed) {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { pressed = nil }
        }
        .scaleEffect(pressed == nil ? 1 : 1.04)
        .animation(.spring(response: 0.3, dampingFraction: 0.65), value: pressed == nil)
        .glassEffect(.regular.interactive(), in: .capsule)
        // Only for "Twice": a tap when the finger reaches another tab.
        .sensoryFeedback(.selection, trigger: pressed) { _, new in
            settings.tabHaptics == .twice && new != nil && new != navigation.tab
        }
    }

    private func tabLabel(_ tab: AppTab) -> some View {
        VStack(spacing: 3) {
            Image(systemName: tab.systemImage)
                .font(.system(size: settings.showsTabNames ? 17 : 19, weight: .semibold))
                // The same height for every icon, so the names line up.
                .frame(height: 22)
            if settings.showsTabNames {
                Text(tab.title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    private func tab(at x: CGFloat) -> AppTab {
        let tabs = AppTab.allCases
        let slot = (width - inset * 2) / CGFloat(tabs.count)
        let index = Int(((x - inset) / max(slot, 1)).rounded(.down))
        return tabs[min(max(index, 0), tabs.count - 1)]
    }

    private func open(_ tab: AppTab) {
        $built.build([tab])
        withAnimation(.snappy) { navigation.tab = tab }
    }
}

/// The playing track in a glass bar above the tabs. Tap to open Now Playing,
/// swipe the title sideways to change track, tap the cover for the artist.
private struct MiniPlayerView: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    /// How far the title is pulled sideways. Nil when it isn't.
    @State private var dragOffset: CGFloat?
    @GestureState private var isDragging = false
    /// The position while the bottom strip is dragged. Nil when not scrubbing.
    @State private var scrubPosition: Double?

    var body: some View {
        if let entry = player.current {
            HStack(spacing: 12) {
                Button {
                    if let artist = entry.track.artists.first { navigation.open(.artist(artist)) }
                } label: {
                    SpinningCover(url: entry.track.coverURL(width: 160), isPlaying: player.isPlaying && !player.isBuffering)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(entry.track.artists.first?.name ?? "the artist")")
                // The title slides under the cover when swiped right.
                .zIndex(1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.track.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    subtitle
                        .font(.caption)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(x: dragOffset ?? 0)
                .opacity(1 - min(abs(dragOffset ?? 0) / 160, 0.6))
                .contentShape(Rectangle())
                .onTapGesture { navigation.showsNowPlaying = true }
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .updating($isDragging) { _, dragging, _ in dragging = true }
                        .onChanged { value in
                            dragOffset = value.translation.width * 0.6
                        }
                        .onEnded { value in
                            let width = value.translation.width
                            if width < -60 {
                                player.next()
                            } else if width > 60 {
                                player.skipToPrevious()
                            }
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragOffset = nil }
                        }
                )
                .onDragCancelled(isDragging, value: $dragOffset) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragOffset = nil }
                }

                HStack(spacing: 0) {
                    controlButton("backward.fill", label: "Previous or restart") { player.previous() }
                    controlButton(player.isPlaying ? "pause.fill" : "play.fill", label: player.isPlaying ? "Pause" : "Play", size: 22) {
                        player.togglePlayPause()
                    }
                    controlButton("forward.fill", label: "Next track") { player.next() }
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(height: 66)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24))
            // The strip lies over the glass and the gap under it. Inside the
            // glass it got no touches in the gap, which is outside its shape.
            .padding(.bottom, MiniScrubber.gap)
            .overlay(alignment: .bottom) {
                MiniScrubber(position: $scrubPosition)
            }
            .sensoryFeedback(.selection, trigger: entry.id)
        }
    }

    private func controlButton(_ symbol: String, label: String, size: CGFloat = 18, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 42, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var subtitle: some View {
        if let scrubPosition {
            Text("\(formatTime(scrubPosition)) / \(formatTime(player.duration))")
                .monospacedDigit()
                .foregroundStyle(.primary)
        } else if let error = player.errorMessage {
            Text(error).foregroundStyle(.red)
        } else if player.isLoading || player.isBuffering {
            Text("Loading").foregroundStyle(.secondary)
        } else {
            Text(player.current?.track.artistNames ?? "").foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// Runs `reset` when a drag ended without `onEnded`, as when iOS cancels
    /// it for a call or a second finger. `value` is what `onEnded` sets back
    /// to nil. `isDragging` comes from the drag's `GestureState`, which also
    /// ends then.
    func onDragCancelled<Value: Equatable>(_ isDragging: Bool, value: Binding<Value?>, reset: @escaping () -> Void) -> some View {
        onChange(of: isDragging) { _, dragging in
            guard !dragging, let left = value.wrappedValue else { return }
            Task { @MainActor in
                // `onEnded` comes first, or a moment later.
                try? await Task.sleep(for: .milliseconds(100))
                if value.wrappedValue == left { reset() }
            }
        }
    }
}

/// A thin progress line along the bottom of the mini player. Dragging
/// sideways along the bottom edge scrubs, the same way as in Now Playing:
/// the position moves with the finger from where it was, wherever the drag starts.
/// In its own view so only it redraws every half second.
private struct MiniScrubber: View {
    /// The space between the mini player and the tab bar. The strip
    /// covers it, so it's easier to hit.
    static let gap: CGFloat = 8
    /// How far the line stays from the mini player's sides, clear of its
    /// round corners. The strip itself is as wide as the player.
    private static let lineInset: CGFloat = 22

    @Environment(MusaPlayer.self) private var player
    @Binding var position: Double?
    @State private var dragStart: Double?
    /// The queue entry the drag started on.
    @State private var dragEntry: UUID?
    @GestureState private var isDragging = false

    var body: some View {
        let duration = max(player.duration, 1)
        let shown = position ?? min(player.elapsed, duration)
        GeometryReader { proxy in
            let width = max(proxy.size.width - Self.lineInset * 2, 1)
            ZStack(alignment: .leading) {
                if position != nil {
                    Capsule().fill(Color.primary.opacity(0.18))
                }
                Capsule()
                    .fill(.tint)
                    .frame(width: width * CGFloat(shown / duration))
            }
            .frame(height: position == nil ? 2 : 5)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, (position == nil ? 3 : 2) + Self.gap)
            .frame(width: width, alignment: .leading)
            .padding(.horizontal, Self.lineInset)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6)
                    .updating($isDragging) { _, dragging, _ in dragging = true }
                    .onChanged { value in
                        let start = dragStart ?? shown
                        let entry = player.current?.id
                        if dragStart == nil {
                            dragStart = start
                            dragEntry = entry
                        } else if dragEntry != entry {
                            // Another track plays now, so this drag no longer counts.
                            position = nil
                            return
                        }
                        let delta = Double(value.translation.width / width) * duration
                        position = min(max(start + delta, 0), duration)
                    }
                    .onEnded { _ in
                        if let target = position { player.seek(to: target) }
                        position = nil
                        dragStart = nil
                    }
            )
            .onChange(of: player.current?.id) { _, _ in position = nil }
            .onDragCancelled(isDragging, value: $dragStart) {
                position = nil
                dragStart = nil
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: position == nil)
        }
        // The player's bottom edge and the gap under it. It covers the
        // lowest 7 points of the buttons, so it's easier to hit.
        .frame(height: 16 + Self.gap)
        .sensoryFeedback(.selection, trigger: position == nil)
    }
}

/// The mini player's round cover. With the setting on, it turns like a CD
/// while music plays, stops where it is on pause and goes on from there.
private struct SpinningCover: View {
    let url: URL?
    let isPlaying: Bool

    @Environment(AppSettings.self) private var settings
    /// The angle at the last pause, and when the current turn started.
    @State private var restingAngle: Double = 0
    @State private var spinningSince: Date?

    /// One turn every 8 seconds.
    private let degreesPerSecond = 45.0

    var body: some View {
        let spins = settings.spinsMiniCover
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !(spins && isPlaying))) { context in
            ArtworkView(url: url, size: 48, circle: true)
                .overlay {
                    if spins {
                        // The hole in the middle of a CD.
                        Circle()
                            .fill(.black.opacity(0.55))
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                    }
                }
                .rotationEffect(.degrees(spins ? angle(at: context.date) : 0))
        }
        .onChange(of: isPlaying && spins, initial: true) { _, turning in
            let now = Date()
            if turning {
                spinningSince = now
            } else {
                restingAngle = angle(at: now)
                spinningSince = nil
            }
        }
    }

    private func angle(at date: Date) -> Double {
        guard let spinningSince else { return restingAngle }
        return (restingAngle + date.timeIntervalSince(spinningSince) * degreesPerSecond)
            .truncatingRemainder(dividingBy: 360)
    }
}

/// A short message that slides in at the top, such as "Added to Road trip".
struct ToastView: View {
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        Group {
            if let toast = navigation.toast {
                Text(toast)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.horizontal, 24)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: navigation.toast)
    }
}

struct LoginView: View {
    @Environment(TidalAuth.self) private var auth
    @Environment(\.openURL) private var openURL
    @State private var pending: DeviceAuthorization?
    @State private var error: String?
    @State private var loginTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "waveform")
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative, isActive: pending != nil)
            VStack(spacing: 8) {
                Text("Musa").font(.largeTitle.bold())
                Text("Your Tidal, with your own listening stats.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let pending {
                VStack(spacing: 14) {
                    Text(pending.userCode)
                        .font(.system(.largeTitle, design: .monospaced).bold())
                        .textSelection(.enabled)
                    Text(auth.pollMessage.map { "Waiting for approval (\($0))" } ?? "Approve this code on link.tidal.com")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        if let url = pending.loginURL {
                            Button("Open link.tidal.com") { openURL(url) }
                                .buttonStyle(.glassProminent)
                        }
                        Button("Cancel") {
                            loginTask?.cancel()
                            self.pending = nil
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(24)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28))
            } else {
                Button(action: startLogin) {
                    Text("Log in with Tidal")
                        .font(.headline)
                        .frame(maxWidth: 260)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
            }

            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Spacer()
            Text("Musa shows a code. Approve it on link.tidal.com, then come back here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private func startLogin() {
        // A second tap while the first login starts would poll twice.
        loginTask?.cancel()
        error = nil
        loginTask = Task {
            do {
                let authorization = try await auth.startLogin()
                try Task.checkCancellation()
                pending = authorization
                if let url = authorization.loginURL { openURL(url) }
                try await auth.finishLogin(authorization)
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { pending = nil }
        }
    }
}

extension View {
    /// Closes the keyboard when Search is pressed in this page's search bar.
    func closesKeyboardOnSearch() -> some View {
        onSubmit(of: .search) {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
}

/// Closes the keyboard when anything other than a text field or search bar is
/// tapped. The tap still reaches what was tapped, so a button works on the
/// same tap that closes the keyboard.
///
/// Return also closes the keyboard in every one-line text field and search
/// bar, even an empty one. Multi-line fields keep Return for a new line.
private struct KeyboardDismissal: UIViewRepresentable {
    func makeUIView(context: Context) -> InstallerView { InstallerView() }
    func updateUIView(_ uiView: InstallerView, context: Context) {}

    final class InstallerView: UIView, UIGestureRecognizerDelegate {
        private lazy var tap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            return tap
        }()
        private var observesFields = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tap.view?.removeGestureRecognizer(tap)
            window?.addGestureRecognizer(tap)
            if window != nil, !observesFields {
                observesFields = true
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(fieldBeganEditing(_:)),
                    name: UITextField.textDidBeginEditingNotification,
                    object: nil
                )
            }
        }

        @objc private func tapped() {
            window?.endEditing(true)
        }

        /// Makes Return work and close the keyboard in the field being edited.
        @objc private func fieldBeganEditing(_ note: Notification) {
            guard let field = note.object as? UITextField, field.window === window else { return }
            // A search bar greys out its Search key while it's empty, so
            // Return did nothing there.
            if field.enablesReturnKeyAutomatically {
                field.enablesReturnKeyAutomatically = false
                field.reloadInputViews()
            }
            // UIKit ignores a target and action it already has.
            field.addTarget(self, action: #selector(returnPressed), for: .editingDidEndOnExit)
        }

        @objc private func returnPressed() {
            window?.endEditing(true)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UISearchBar { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
