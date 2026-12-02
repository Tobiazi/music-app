import SwiftUI

struct ContentView: View {
    @Environment(TidalAuth.self) private var auth

    var body: some View {
        Group {
            if auth.isLoggedIn {
                MainTabView()
            } else {
                LoginView()
            }
        }
        .musaTheme()
    }
}

/// Home, Search, Library and Settings in a floating glass tab bar, with the
/// mini player floating above it.
private struct MainTabView: View {
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                NavigationStack(path: $navigation.homePath) {
                    HomeView().musaDestinations()
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search) {
                NavigationStack(path: $navigation.searchPath) {
                    SearchView().musaDestinations()
                }
            }
            Tab("Library", systemImage: "books.vertical.fill", value: AppTab.library) {
                NavigationStack(path: $navigation.libraryPath) {
                    LibraryView().musaDestinations()
                }
            }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) {
                NavigationStack {
                    SettingsView()
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView()
        }
        .sheet(isPresented: $navigation.showsNowPlaying) {
            NowPlayingView()
                .musaTheme()
        }
    }
}

/// The current track in the glass bar above the tabs. Tapping it opens Now Playing.
private struct MiniPlayerView: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        HStack(spacing: 10) {
            ArtworkView(url: player.current?.track.coverURL(width: 160), size: 34, circle: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(player.current?.track.displayTitle ?? "Not playing")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                subtitle
                    .font(.caption)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .disabled(player.current == nil)
            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Next track")
            .disabled(player.current == nil)
        }
        .buttonStyle(.plain)
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .overlay(alignment: .bottom) {
            MiniProgressBar()
                .padding(.horizontal, 18)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if player.current != nil { navigation.showsNowPlaying = true }
        }
    }

    @ViewBuilder private var subtitle: some View {
        if let error = player.errorMessage {
            Text(error).foregroundStyle(.red)
        } else if player.isLoading || player.isBuffering {
            Text("Loading").foregroundStyle(.secondary)
        } else {
            Text(player.current?.track.artistNames ?? "Pick something in Home or Search").foregroundStyle(.secondary)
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
