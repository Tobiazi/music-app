import SwiftUI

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
    @State private var scrolledTab: AppTab? = .home

    var body: some View {
        @Bindable var navigation = navigation
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(AppTab.allCases) { tab in
                    page(tab)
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                MiniPlayerView()
                MusaTabBar()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 2)
        }
        .overlay(alignment: .top) { ToastView() }
        .onChange(of: scrolledTab) { _, new in
            if let new, new != navigation.tab { navigation.tab = new }
        }
        .onChange(of: navigation.tab) { _, new in
            if scrolledTab != new {
                withAnimation(.snappy) { scrolledTab = new }
            }
        }
        .sheet(isPresented: $navigation.showsNowPlaying) {
            NowPlayingView()
                .musaTheme()
        }
        .sheet(item: $navigation.addToPlaylist) { request in
            AddToPlaylistView(request: request)
                .presentationDetents([.medium, .large])
                .musaTheme()
        }
        .task { await library.refresh() }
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
            NavigationStack {
                SettingsView().tabRoot(.settings)
            }
        }
    }
}

/// Five icons in a glass capsule. The selected one sits on a tinted pill.
private struct MusaTabBar: View {
    @Environment(AppNavigation.self) private var navigation
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                let isSelected = navigation.tab == tab
                Button {
                    if isSelected {
                        navigation.popToRoot(tab)
                    } else {
                        withAnimation(.snappy) { navigation.tab = tab }
                    }
                } label: {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(.tint.opacity(0.2))
                                    .matchedGeometryEffect(id: "selected", in: selection)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(5)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// The playing track in a glass bar above the tabs. Tap to open Now Playing,
/// swipe the title sideways to change track, tap the cover for the artist.
private struct MiniPlayerView: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        if let entry = player.current {
            HStack(spacing: 12) {
                Button {
                    if let artist = entry.track.artists.first { navigation.open(.artist(artist)) }
                } label: {
                    ArtworkView(url: entry.track.coverURL(width: 160), size: 48, circle: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(entry.track.artists.first?.name ?? "the artist")")

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.track.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    subtitle
                        .font(.caption)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(x: dragOffset)
                .opacity(1 - min(abs(dragOffset) / 160, 0.6))
                .contentShape(Rectangle())
                .onTapGesture { navigation.showsNowPlaying = true }
                .gesture(
                    DragGesture(minimumDistance: 12)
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
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragOffset = 0 }
                        }
                )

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
            .overlay(alignment: .bottom) {
                MiniProgressBar()
                    .padding(.horizontal, 22)
                    .padding(.bottom, 3)
            }
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24))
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
        if let error = player.errorMessage {
            Text(error).foregroundStyle(.red)
        } else if player.isLoading || player.isBuffering {
            Text("Loading").foregroundStyle(.secondary)
        } else {
            Text(player.current?.track.artistNames ?? "").foregroundStyle(.secondary)
        }
    }
}

/// A thin progress line, in its own view so only it redraws every half second.
private struct MiniProgressBar: View {
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        let fraction = player.duration > 0 ? min(max(player.elapsed / player.duration, 0), 1) : 0
        GeometryReader { proxy in
            Capsule()
                .fill(.tint)
                .frame(width: proxy.size.width * fraction, height: 2)
        }
        .frame(height: 2)
    }
}

/// A short message that slides in at the top, such as "Added to Road trip".
private struct ToastView: View {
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
        error = nil
        loginTask = Task {
            do {
                let authorization = try await auth.startLogin()
                pending = authorization
                if let url = authorization.loginURL { openURL(url) }
                try await auth.finishLogin(authorization)
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
            pending = nil
        }
    }
}
