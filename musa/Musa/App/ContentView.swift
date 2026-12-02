import SwiftUI

/// Phase 2 test screen: log in to Tidal and play one track by id.
struct ContentView: View {
    @Environment(TidalAuth.self) private var auth

    var body: some View {
        NavigationStack {
            Group {
                if auth.isLoggedIn {
                    PlayTestView()
                } else {
                    LoginView()
                }
            }
            .navigationTitle("Musa")
        }
    }
}

private struct LoginView: View {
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

private struct PlayTestView: View {
    @Environment(TidalAuth.self) private var auth
    @Environment(MusaPlayer.self) private var player
    @State private var trackID = "20115564"
    @State private var quality: StreamQuality = .lossless
    @State private var error: String?
    @State private var loading = false
    @State private var scrubPosition: Double?

    var body: some View {
        Form {
            Section("Track") {
                TextField("Tidal track id", text: $trackID)
                    .keyboardType(.numberPad)
                Picker("Quality", selection: $quality) {
                    ForEach(StreamQuality.allCases) { Text($0.rawValue).tag($0) }
                }
                Button(loading ? "Loading…" : "Play") { Task { await play() } }
                    .disabled(loading || trackID.isEmpty)
            }

            if let track = player.track {
                Section("Now playing") {
                    HStack(alignment: .top, spacing: 12) {
                        AsyncImage(url: track.coverURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.displayTitle).font(.headline)
                            Text(track.artists.joined(separator: ", ")).foregroundStyle(.secondary)
                            if let album = track.album {
                                Text(album).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Slider(
                        value: Binding(
                            get: { scrubPosition ?? player.elapsed },
                            set: { scrubPosition = $0 }
                        ),
                        in: 0...max(player.duration, 1)
                    ) { editing in
                        if !editing, let position = scrubPosition {
                            player.seek(to: position)
                            scrubPosition = nil
                        }
                    }
                    HStack {
                        Text(timeText(scrubPosition ?? player.elapsed))
                        Spacer()
                        Button {
                            player.togglePlayPause()
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title)
                        }
                        .buttonStyle(.borderless)
                        Spacer()
                        Text(timeText(player.duration))
                    }
                    .font(.footnote.monospacedDigit())
                    LabeledContent("Status", value: player.status)
                }

                if let stream = player.stream {
                    Section("Stream") {
                        LabeledContent("Format", value: stream.formats.joined(separator: ", "))
                        LabeledContent("Presentation", value: stream.presentation)
                        if let reason = stream.previewReason {
                            LabeledContent("Preview reason", value: reason)
                        }
                        LabeledContent("DRM", value: stream.hasDRM ? "yes" : "no")
                        if let isrc = track.isrc { LabeledContent("ISRC", value: isrc) }
                    }
                }
            }

            if let error {
                Section("Error") { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }

            Section("Tidal account") {
                if let session = auth.session {
                    LabeledContent("User", value: String(session.userId))
                    LabeledContent("Country", value: session.countryCode)
                }
                Button("Log out", role: .destructive) {
                    player.pause()
                    auth.logout()
                }
            }
        }
    }

    private func play() async {
        error = nil
        loading = true
        defer { loading = false }
        let id = trackID.trimmingCharacters(in: .whitespaces)
        do {
            let token = try await auth.validAccessToken()
            guard let country = auth.session?.countryCode else { throw TidalError.notLoggedIn }
            async let track = TidalAPI.track(id: id, token: token, countryCode: country)
            async let stream = TidalAPI.stream(id: id, quality: quality, token: token)
            player.load(track: try await track, stream: try await stream)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
