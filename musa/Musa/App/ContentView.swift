import SwiftUI

struct ContentView: View {
    @Environment(TidalAuth.self) private var auth

    var body: some View {
        if auth.isLoggedIn {
            MainTabView()
        } else {
            NavigationStack {
                LoginView().navigationTitle("Musa")
            }
        }
    }
}

/// Search, Library and Settings, with the mini player above the tab bar.
private struct MainTabView: View {
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            NavigationStack(path: $navigation.searchPath) {
                SearchView().musaDestinations()
            }
            .safeAreaInset(edge: .bottom) { MiniPlayerView() }
            .tabItem { Label("Search", systemImage: "magnifyingglass") }
            .tag(AppTab.search)

            NavigationStack(path: $navigation.libraryPath) {
                LibraryView().musaDestinations()
            }
            .safeAreaInset(edge: .bottom) { MiniPlayerView() }
            .tabItem { Label("Library", systemImage: "music.note.house") }
            .tag(AppTab.library)

            NavigationStack {
                SettingsView()
            }
            .safeAreaInset(edge: .bottom) { MiniPlayerView() }
            .tabItem { Label("Settings", systemImage: "gearshape") }
            .tag(AppTab.settings)
        }
        .sheet(isPresented: $navigation.showsNowPlaying) {
            NowPlayingView()
        }
    }
}

/// The current track above the tab bar. Tapping it opens Now Playing.
private struct MiniPlayerView: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        if let entry = player.current {
            HStack(spacing: 10) {
                ArtworkView(url: entry.track.coverURL(width: 160), size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.track.displayTitle)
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
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button {
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Next track")
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .bottom) {
                MiniProgressBar()
                    .padding(.horizontal, 12)
            }
            .contentShape(Rectangle())
            .onTapGesture { navigation.showsNowPlaying = true }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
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
                .fill(Color.primary.opacity(0.6))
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
        Form {
            Section {
                if let pending {
                    LabeledContent("Code", value: pending.userCode)
                        .font(.title2.monospaced())
                    if let url = pending.loginURL {
                        Button("Open link.tidal.com") { openURL(url) }
                    }
                    HStack {
                        ProgressView()
                        Text(auth.pollMessage.map { "Waiting for approval (\($0))" } ?? "Waiting for approval")
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel", role: .cancel) {
                        loginTask?.cancel()
                        self.pending = nil
                    }
                } else {
                    Button("Log in to Tidal", action: startLogin)
                }
            } footer: {
                Text("Musa shows a code. Approve it on link.tidal.com, then come back here.")
            }
            if let error {
                Section("Error") { Text(error).foregroundStyle(.red) }
            }
        }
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
