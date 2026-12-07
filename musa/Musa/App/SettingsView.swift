import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @Environment(PlayRecorder.self) private var recorder
    @Environment(SessionRecorder.self) private var sessionRecorder

    var body: some View {
        List {
            Section {
                RootHeader(title: "Settings")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            }
            .listSectionSpacing(4)
            Section {
                NavigationLink {
                    AccountSettingsView()
                } label: {
                    AccountCard()
                }
            }

            Section {
                NavigationLink {
                    AppearanceSettingsView()
                } label: {
                    SettingsRow(title: "Appearance", systemImage: "paintpalette.fill", color: .purple, detail: settings.theme.title)
                }
                NavigationLink {
                    PlaybackSettingsView()
                } label: {
                    SettingsRow(
                        title: "Playback",
                        systemImage: "play.circle.fill",
                        color: .blue,
                        detail: settings.quality(cellular: network.usesCellularQuality).title
                    )
                }
                NavigationLink {
                    ReportingSettingsView()
                } label: {
                    SettingsRow(
                        title: "Tidal reporting",
                        systemImage: "dot.radiowaves.up.forward",
                        color: .orange,
                        detail: settings.reportPlays ? "On" : "Off"
                    )
                }
            }

            Section {
                NavigationLink {
                    StorageView()
                } label: {
                    SettingsRow(title: "Storage", systemImage: "internaldrive.fill", color: .indigo, detail: nil)
                }
                NavigationLink {
                    StatsServerSettingsView()
                } label: {
                    SettingsRow(title: "Stats server", systemImage: "chart.bar.xaxis", color: .green, detail: recorder.pendingCount > 0 ? "\(recorder.pendingCount) waiting" : nil)
                }
            }

            Section {
                NavigationLink {
                    DeveloperSettingsView()
                } label: {
                    SettingsRow(
                        title: "Developer options",
                        systemImage: "hammer.fill",
                        color: .gray,
                        detail: sessionRecorder.isRecording ? "Recording" : nil
                    )
                }
                NavigationLink {
                    AboutView()
                } label: {
                    SettingsRow(title: "About Musa", systemImage: "info.circle.fill", color: .gray, detail: appVersion)
                }
            }
        }
        .rootTitle("Settings")
    }
}

/// An iOS Settings style row: a coloured rounded icon, a title and a value.
private struct SettingsRow: View {
    let title: String
    let systemImage: String
    let color: Color
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 8))
            Text(title)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// The logged-in Tidal account at the top of Settings: the name and the
/// email or username. Opens the account page.
private struct AccountCard: View {
    @Environment(LibraryState.self) private var library

    var body: some View {
        let account = library.account
        HStack(spacing: 14) {
            Group {
                if let initials = account?.initials, !initials.isEmpty {
                    Text(initials).font(.title2.weight(.semibold))
                } else {
                    Image(systemName: "person.fill").font(.title2)
                }
            }
            .foregroundStyle(.white)
            .frame(width: 56, height: 56)
            .background(.tint, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(account?.name ?? "Tidal account")
                    .font(.title3.bold())
                    .lineLimit(1)
                if let detail = account?.email ?? account?.username {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

private var appVersion: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "?"
    let build = info?["CFBundleVersion"] as? String ?? "?"
    return "\(version) (\(build))"
}

// MARK: - Appearance

private struct AppearanceSettingsView: View {
    @Environment(AppSettings.self) private var settings

    private let columns = [GridItem(.adaptive(minimum: 64), spacing: 16)]

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(AccentTheme.allCases) { theme in
                        Button {
                            withAnimation { settings.theme = theme }
                        } label: {
                            VStack(spacing: 6) {
                                ThemeSwatch(theme: theme, isSelected: settings.theme == theme)
                                Text(theme.title)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.title)
                        .accessibilityAddTraits(settings.theme == theme ? .isSelected : [])
                    }
                }
                .padding(.vertical, 8)
            } header: {
                Text("Accent colour")
            } footer: {
                Text("The colour of buttons, the playing track and artist names. \"From cover art\" takes it from the track that plays.")
            }

            Section {
                Picker("Mode", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Colours from cover art", isOn: $settings.tintsFromArtwork)
                Toggle("Spin the mini player cover", isOn: $settings.spinsMiniCover)
            } header: {
                Text("Look")
            } footer: {
                Text("Album, playlist and artist pages and the Home tiles take their background colour from the cover. Now Playing is always dark. The mini player's cover can turn like a CD while music plays.")
            }

            Section {
                Picker("Changing tabs", selection: $settings.tabHaptics) {
                    ForEach(TabHaptics.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Haptics")
            } footer: {
                Text("Once taps when the tab changes. Twice taps when your finger reaches the other tab or swipes onto the other page, and again when the page settles.")
            }
        }
        .navigationTitle("Appearance")
    }
}

private struct ThemeSwatch: View {
    let theme: AccentTheme
    let isSelected: Bool

    var body: some View {
        ZStack {
            if let color = theme.color {
                Circle().fill(color)
            } else {
                Circle().fill(AngularGradient(colors: [.purple, .blue, .teal, .green, .orange, .pink, .purple], center: .center))
                Image(systemName: "photo")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
            }
            if isSelected {
                Circle().strokeBorder(.primary, lineWidth: 3).padding(-5)
            }
        }
        .frame(width: 44, height: 44)
        .padding(5)
    }
}

// MARK: - Playback

private struct PlaybackSettingsView: View {
    @Environment(AppSettings.self) private var settings
    /// The lyric text size while the slider is dragged. Saved when it's let go.
    @State private var draggedTextScale: Double?
    @State private var diagnostics = LockScreenDiagnostics.current
    @Environment(NetworkMonitor.self) private var network
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        @Bindable var settings = settings
        let textScale = draggedTextScale ?? settings.lyricTextScale
        let textScaleBinding = Binding(get: { textScale }, set: { draggedTextScale = $0 })
        Form {
            Section {
                Picker("Wi-Fi", selection: $settings.wifiQuality) {
                    ForEach(StreamQuality.allCases) { Text($0.title).tag($0) }
                }
                Picker("Mobile data", selection: $settings.cellularQuality) {
                    ForEach(StreamQuality.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Streaming quality")
            } footer: {
                Text("Lossless FLAC uses about 450 MB an hour, and hi-res uses more. A change applies from the next track. A metered network, such as a phone hotspot, uses the mobile data setting.")
            }

            Section {
                Picker("Quality", selection: $settings.downloadQuality) {
                    ForEach(StreamQuality.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Download on mobile data", isOn: $settings.downloadsOnMobileData)
            } header: {
                Text("Downloads")
            } footer: {
                Text("A change of quality applies to new downloads. Downloaded tracks play from the phone at the quality they were saved in. Lossless takes about 30 MB for a 4-minute track.")
            }

            Section("Right now") {
                LabeledContent("Network", value: networkText)
                LabeledContent("Quality used", value: settings.quality(cellular: network.usesCellularQuality).title)
            }

            Section {
                Stepper(value: $settings.crossfadeSeconds, in: 0...12) {
                    LabeledContent("Crossfade", value: settings.crossfadeSeconds == 0 ? "Off" : "\(settings.crossfadeSeconds) s")
                }
                Toggle("Crossfade within albums", isOn: $settings.crossfadeWithinAlbums)
                    .disabled(settings.crossfadeSeconds == 0)
            } header: {
                Text("Between tracks")
            } footer: {
                Text("The end of one track plays over the start of the next. Skipping, seeking or pausing stops the fade. With the album switch off, tracks of the same album follow each other without a gap, as the album was made.")
            }

            Section {
                Toggle("Autoplay", isOn: $settings.autoplay)
            } footer: {
                Text("When the queue runs out, Musa keeps playing tracks from the last track's radio mix. Repeat turns it off.")
            }

            Section {
                Picker("Even out volume", selection: $settings.volumeLevelling) {
                    ForEach(VolumeLevelling.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Volume")
            } footer: {
                Text("Uses the ReplayGain values that Tidal sends with each track. Loud tracks play quieter, so all tracks are about as loud. iOS can't play louder than full volume, so quiet tracks stay as they are. Automatic uses the album's value when you play an album, so its quiet songs stay quiet. Tracks downloaded before Musa 0.8 play without it.")
            }

            if !diagnostics.blockers.isEmpty {
                Section {
                    ForEach(diagnostics.blockers, id: \.self) { blocker in
                        Label(blocker, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Nothing moves on the lock screen")
                } footer: {
                    Text("iOS shows still pictures instead of moving artwork while this is so. The Live Activity and still pictures still change.")
                }
            }

            Section {
                Picker("Lyrics", selection: $settings.lockScreenLyrics) {
                    ForEach(LockScreenLyricsStyle.allCases) { Text($0.title).tag($0) }
                }
                if settings.lockScreenLyrics == .artwork {
                    LyricStylePicker(selection: $settings.lyricArtworkStyle, textScale: textScale)
                        .listRowInsets(EdgeInsets())
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Text size")
                            Spacer()
                            Text("\(Int((textScale * 100).rounded())) %")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: textScaleBinding, in: AppSettings.lyricTextScaleRange, step: 0.05) {
                            Text("Text size")
                        } minimumValueLabel: {
                            Image(systemName: "textformat.size.smaller")
                        } maximumValueLabel: {
                            Image(systemName: "textformat.size.larger")
                        } onEditingChanged: { editing in
                            // Redraw the lock screen once the finger lets go,
                            // not on every step of the drag.
                            if !editing, let dragged = draggedTextScale {
                                settings.lyricTextScale = dragged
                                draggedTextScale = nil
                            }
                        }
                    }
                }
                Picker("Line change", selection: $settings.lyricTransition) {
                    ForEach(LyricTransition.allCases) { Text($0.title).tag($0) }
                }
                if settings.lyricTransition != .cut {
                    Picker("Speed", selection: $settings.lyricTransitionSeconds) {
                        ForEach(AppSettings.lyricTransitionSpeeds, id: \.seconds) { Text($0.title).tag($0.seconds) }
                    }
                    .pickerStyle(.segmented)
                }
                if settings.lockScreenLyrics == .artwork {
                    LyricTransitionPreview(
                        style: settings.lyricArtworkStyle, transition: settings.lyricTransition,
                        seconds: settings.lyricTransitionSeconds, textScale: textScale
                    )
                }
                Picker("Moving artwork", selection: $settings.lockScreenMotion) {
                    ForEach(LockScreenMotion.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Lyrics in a Live Activity", isOn: $settings.lyricsLiveActivity)
                NavigationLink("Lock screen log") { LockArtLogView() }
            } header: {
                Text("Lock screen")
            } footer: {
                Text("Lyrics are for tracks with synced lyrics. As the artwork, the line being sung moves across the whole lock screen in the style you pick. Under the title, the line takes the place of the artist names. Moving artwork plays when no lyrics show: the album's video cover, or on Wi-Fi a part of the music video that follows the song. The Live Activity shows the line on the lock screen and in the Dynamic Island. Line change is how a new line takes the old one's place, on the artwork and in the Live Activity. On the artwork, Poster, Record, Cassette, Messages and Polaroid always fade, and a line cuts in when its transition isn't ready yet, such as right after you turn the screen on. iOS shows a still picture instead of anything moving in Low Power Mode, and when Reduce Motion or Auto-Play Animated Images is off.")
            }

            if settings.lockScreenLyrics == .artwork {
                Section {
                    Picker("Lyrics as", selection: $settings.lockScreenEngine) {
                        ForEach(LockScreenEngine.allCases) { Text($0.title).tag($0) }
                    }
                    if settings.lockScreenEngine == .stills {
                        Picker("Line change", selection: $settings.stillAnimation) {
                            ForEach(StillAnimation.allCases) { Text($0.title).tag($0) }
                        }
                    } else {
                        Picker("Video format", selection: $settings.lockScreenCodec) {
                            ForEach(LockScreenCodec.allCases) { Text($0.title).tag($0) }
                        }
                        Toggle("Smaller clips", isOn: $settings.lightClips)
                        Toggle("Answer the lock screen at once", isOn: $settings.answersAtOnce)
                        if settings.lockScreenEngine == .timeline {
                            Picker("Clip length", selection: $settings.timelineClipLength) {
                                ForEach(TimelineClipLength.allCases) { Text($0.title).tag($0) }
                            }
                            Picker("Keep made clips", selection: $settings.lockScreenCacheMB) {
                                ForEach(AppSettings.lockScreenCacheSizes, id: \.self) { megabytes in
                                    Text(megabytes >= 1000 ? "\(megabytes / 1000) GB" : "\(megabytes) MB").tag(megabytes)
                                }
                            }
                            MadeClipsRow()
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Extra start delay")
                                    Spacer()
                                    Text(String(format: "%.1f s", settings.lockScreenDelay))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                Slider(value: $settings.lockScreenDelay, in: 0...1.5, step: 0.1)
                            }
                        }
                    }
                } header: {
                    Text("Lock screen artwork, to try")
                } footer: {
                    Text("Ways to get the lyric artwork moving, to compare. A clip for each line hands the lock screen a new clip as each line starts. Song timeline clips hold 15 seconds of the song each, with the line changes inside them, made ahead while Musa is open or the lock screen is on, so the clip changes seldom. Each new clip stands still for a moment while the lock screen loads it, so Musa joins the parts into one clip for the rest of the song, and starts it as late in the song as the lock screen takes to load it, which Musa measures. If the lines still run late, add extra start delay. Made clips are kept, so a song played before moves at once, even if iOS won't let Musa make clips in the background; a song takes about 60 MB. Clip length sets how much one clip may hold, in case the lock screen doesn't play long clips. Still pictures never move, but they work in Low Power Mode: in-between pictures send a few steps of the change quickly so iOS blends them, and an animated image is a try at whether iOS plays one. H.264 only and HEVC only never fall back to Motion JPEG, which iOS may not play there. Answer at once gives the lock screen a quick still clip while the real one is made.")
                }
            }

            if settings.lyricsLiveActivity {
                Section {
                    Picker("Karaoke", selection: $settings.liveActivityKaraoke) {
                        ForEach(LyricKaraoke.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Song progress", isOn: $settings.liveActivityProgress)
                } header: {
                    Text("Live Activity")
                } footer: {
                    Text("iOS moves these itself while the song plays, also when Musa can't update the activity: the line fills as it's sung, and the bar and times follow the song.")
                }
            }
        }
        .onAppear { diagnostics = LockScreenDiagnostics.current }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            // Posted on any thread.
            Task { @MainActor in diagnostics = LockScreenDiagnostics.current }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.reduceMotionStatusDidChangeNotification)) { _ in
            diagnostics = LockScreenDiagnostics.current
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.videoAutoplayStatusDidChangeNotification)) { _ in
            diagnostics = LockScreenDiagnostics.current
        }
        .navigationTitle("Playback")
        .onChange(of: settings.volumeLevelling) { _, _ in player.refreshVolume() }
    }

    private var networkText: String {
        var text = network.kind.title
        if network.isExpensive { text += ", metered" }
        return text
    }
}

// MARK: - Tidal reporting

private struct ReportingSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(TidalPlayReporter.self) private var reporter

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle("Report plays to Tidal", isOn: $settings.reportPlays)
            } footer: {
                Text("Tidal's own apps report every play. Tidal pays artists and builds recommendations from these reports.")
            }
            Section {
                NavigationLink {
                    ArtistOverridesView()
                } label: {
                    LabeledContent("Artist settings", value: "\(settings.artistOverrides.count)")
                }
                NavigationLink {
                    ReportLogView()
                } label: {
                    LabeledContent("Report log", value: reporter.pendingCount > 0 ? "\(reporter.pendingCount) waiting" : "")
                }
            } footer: {
                Text("An artist page can override the switch above. For a track with several artists, the first listed artist decides.")
            }
        }
        .navigationTitle("Tidal reporting")
    }
}

// MARK: - Stats server

private struct StatsServerSettingsView: View {
    @Environment(StatsConnection.self) private var connection
    @Environment(PlayRecorder.self) private var recorder
    @State private var testResult: String?
    @State private var isTesting = false
    @State private var confirmsReset = false
    @State private var isResetting = false
    @State private var resetResult: String?
    @State private var detailsCounts: [String: Int]?

    var body: some View {
        @Bindable var connection = connection
        Form {
            Section {
                TextField("Home address", text: $connection.homeAddress)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                TextField("Tailscale address", text: $connection.remoteAddress)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
            } header: {
                Text("Addresses")
            } footer: {
                Text("Musa tries the home address first, then the Tailscale address.")
            }

            Section {
                TextField("Token", text: $connection.token)
                    .font(.callout.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                if !connection.token.isEmpty {
                    LabeledContent("Length", value: "\(connection.token.count) characters")
                        .foregroundStyle(connection.token.count == 43 ? Color.secondary : Color.orange)
                }
                Button(isTesting ? "Testing" : "Test connection") {
                    Task {
                        isTesting = true
                        testResult = await connection.test()
                        isTesting = false
                    }
                }
                .disabled(isTesting)
                if let testResult {
                    Text(testResult).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Token")
            } footer: {
                Text("The token is in token.txt next to server.py on the macbook and has 43 characters. Musa needs it to send plays. Reading stats needs no token.")
            }

            Section {
                LabeledContent("Waiting to send", value: "\(recorder.pendingCount)")
                if let last = recorder.lastUpload {
                    LabeledContent("Last sent", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if let result = recorder.lastResult {
                    Text(result).font(.footnote).foregroundStyle(.secondary)
                }
                if let result = recorder.detailsResult {
                    Text(result).font(.footnote).foregroundStyle(.secondary)
                }
                if let counts = detailsCounts {
                    LabeledContent("Tracks with genres", value: "\(counts["complete", default: 0])")
                    LabeledContent("No genre on Tidal", value: "\(counts["no_genres", default: 0])")
                    LabeledContent("Not found on Tidal", value: "\(counts["not_found", default: 0])")
                    if counts["missing", default: 0] > 0 {
                        LabeledContent("Not looked up yet", value: "\(counts["missing", default: 0])")
                    }
                }
                Button(recorder.isUploading ? "Sending" : "Send now") { recorder.flush() }
                    .disabled(recorder.pendingCount == 0 || recorder.isUploading)
            } header: {
                Text("Plays")
            } footer: {
                Text("Musa keeps every play on the phone until the server confirms it, so nothing is lost while the server can't be reached. Each play carries the track's genres, moods, tempo and key, which Musa looks up on Tidal when the track starts. They're deleted from the phone once the play is sent, except for downloaded tracks.")
            }
            .task(id: recorder.lastUpload) {
                guard let data = try? await connection.data("api/tracks/details-status") else { return }
                detailsCounts = try? JSONDecoder().decode([String: Int].self, from: data)
            }

            Section {
                Button(isResetting ? "Resetting" : "Reset stats", role: .destructive) { confirmsReset = true }
                    .disabled(isResetting || connection.token.isEmpty)
                if let resetResult {
                    Text(resetResult).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Deletes every play on musa-stats and the plays waiting on this phone. The server saves a copy of its database in its backups folder first, so a reset can be undone on the macbook.")
            }
        }
        .navigationTitle("Stats server")
        .confirmationDialog("Reset all stats?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Delete all plays", role: .destructive) {
                Task { await reset() }
            }
        } message: {
            Text("Every play on musa-stats is deleted, and the \(recorder.pendingCount) plays waiting on this phone too. Stats start again from zero.")
        }
    }

    private func reset() async {
        isResetting = true
        defer { isResetting = false }
        do {
            let data = try await connection.data("api/reset", method: "POST", body: Data("{}".utf8))
            recorder.discardPending()
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let deleted = answer?["deleted"] as? Int ?? 0
            let backup = answer?["backup"] as? String ?? "the backups folder"
            resetResult = "Deleted \(deleted) plays. The copy is \(backup)."
        } catch {
            resetResult = error.localizedDescription
        }
    }
}

// MARK: - Account and about

/// Everything Musa knows about the Tidal account, and logging out.
private struct AccountSettingsView: View {
    @Environment(TidalAuth.self) private var auth
    @Environment(LibraryState.self) private var library
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        let account = library.account
        Form {
            Section("Profile") {
                if let account {
                    row("Name", [account.firstName, account.lastName].compactMap { $0 }.joined(separator: " "))
                    row("Username", account.username)
                    row("Email", account.email)
                    if let verified = account.emailVerified {
                        row("Email verified", verified ? "Yes" : "No")
                    }
                    row("Country", account.country.map(countryName))
                } else {
                    Text("Loading the profile from Tidal…").foregroundStyle(.secondary)
                }
            }
            if let plan = account?.subscription {
                Section("Subscription") {
                    row("Plan", TidalSubscription.readable(plan.type))
                    row("Status", TidalSubscription.readable(plan.status))
                    row("Best quality", TidalSubscription.readable(plan.highestSoundQuality))
                    row("Started", plan.startDate?.formatted(date: .long, time: .omitted))
                    row("Valid until", plan.validUntil?.formatted(date: .long, time: .omitted))
                    row("Payment", TidalSubscription.readable(plan.paymentType))
                }
            }
            if let session = auth.session {
                Section {
                    row("User ID", String(session.userId))
                    row("Stream country", countryName(session.countryCode))
                    row("Login renews", session.expiresAt.formatted(date: .abbreviated, time: .shortened))
                } header: {
                    Text("Login")
                } footer: {
                    Text("Musa renews the login by itself. The stream country decides which songs Tidal offers.")
                }
            }
            Section {
                Button("Log out", role: .destructive) {
                    player.stop()
                    auth.logout()
                }
            } footer: {
                Text("Logging out removes the Tidal login from this phone. Your settings stay.")
            }
        }
        .navigationTitle(account?.name ?? "Tidal account")
        .navigationBarTitleDisplayMode(.inline)
        .task { await library.refreshAccount() }
        .refreshable { await library.refreshAccount() }
    }

    /// A label and a selectable value. Left out when there is no value.
    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(title, value: value)
                .textSelection(.enabled)
        }
    }

    /// "FI" as "Finland (FI)".
    private func countryName(_ code: String) -> String {
        guard let name = Locale.current.localizedString(forRegionCode: code) else { return code }
        return "\(name) (\(code))"
    }
}

private struct AboutView: View {
    private let sourceURL = "https://raw.githubusercontent.com/Tobiazi/musa-releases/main/source.json"

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: appVersion)
            }
            Section {
                Text(sourceURL)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                Button("Copy source address") {
                    UIPasteboard.general.string = sourceURL
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("New versions come through this SideStore source. Refresh it in SideStore to see updates.")
            }
        }
        .navigationTitle("About Musa")
    }
}

/// Every artist with its own reporting setting.
private struct ArtistOverridesView: View {
    @Environment(AppSettings.self) private var settings

    private struct Row: Identifiable {
        let id: String
        let name: String
    }

    private var artists: [Row] {
        settings.artistOverrides
            .map { Row(id: $0.key, name: $0.value.name) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            if artists.isEmpty {
                Text("No artist has its own setting. Open an artist page to set one.")
                    .foregroundStyle(.secondary)
            }
            ForEach(artists) { artist in
                Picker(artist.name, selection: binding(for: artist.id, name: artist.name)) {
                    ForEach(ArtistReportSetting.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            }
            .onDelete { offsets in
                let ids = offsets.map { artists[$0].id }
                for id in ids { settings.removeOverride(artistID: id) }
            }
        }
        .navigationTitle("Artist settings")
    }

    private func binding(for id: String, name: String) -> Binding<ArtistReportSetting> {
        Binding(
            get: { settings.reportSetting(for: id) },
            set: { settings.setReportSetting($0, for: ArtistRef(id: id, name: name)) }
        )
    }
}

/// What Musa sent to Tidal and what Tidal answered, to check that reports arrive.
private struct ReportLogView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(TidalPlayReporter.self) private var reporter

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Endpoint", selection: $settings.reportEndpoint) {
                    ForEach(ReportEndpoint.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                LabeledContent("Waiting to send", value: "\(reporter.pendingCount)")
                Button(reporter.isSending ? "Sending" : "Send now") { reporter.flush() }
                    .disabled(reporter.pendingCount == 0 || reporter.isSending)
            } footer: {
                Text("Tidal's iOS SDK uses et.tidal.com by default. Musa sends a report when a track ends. To check, play a track, skip to the next one, and look for the first track in the listening history of Tidal's own app.")
            }

            Section("Recent reports") {
                if reporter.log.isEmpty {
                    Text("Nothing reported yet.").foregroundStyle(.secondary)
                }
                ForEach(reporter.log) { entry in
                    NavigationLink {
                        ReportDetailView(entry: entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.trackTitle).lineLimit(1)
                            Text("\(entry.artistName), \(entry.date.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(entry.httpStatus.map { "\(entry.outcome) (HTTP \($0))" } ?? entry.outcome)
                                .font(.caption)
                                .foregroundStyle(color(for: entry))
                        }
                    }
                }
            }

            if !reporter.log.isEmpty {
                Button("Clear log", role: .destructive) { reporter.clearLog() }
            }
        }
        .navigationTitle("Report log")
    }

    private func color(for entry: TidalPlayReporter.LogEntry) -> Color {
        guard let status = entry.httpStatus else { return .secondary }
        return (200..<300).contains(status) ? .green : .red
    }
}

private struct ReportDetailView: View {
    let entry: TidalPlayReporter.LogEntry

    var body: some View {
        Form {
            Section {
                LabeledContent("Track", value: entry.trackTitle)
                LabeledContent("Artist", value: entry.artistName)
                LabeledContent("Time", value: entry.date.formatted(date: .abbreviated, time: .standard))
                LabeledContent("Result", value: entry.outcome)
                if let endpoint = entry.endpoint { LabeledContent("Endpoint", value: endpoint) }
                if let status = entry.httpStatus { LabeledContent("HTTP status", value: String(status)) }
            }
            if let response = entry.response {
                Section("Tidal's answer") {
                    Text(response)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            if let payload = entry.payload {
                Section("Sent request, token removed") {
                    Text(payload)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Report")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The lyric artwork styles side by side, each drawn with the playing
/// track's cover, or a plain colour when nothing plays. Each preview shows
/// the part of the clip that a phone's lock screen shows.
private struct LyricStylePicker: View {
    @Binding var selection: LyricArtworkStyle
    var textScale: Double = 1

    @Environment(MusaPlayer.self) private var player
    @State private var previews: [LyricArtworkStyle: UIImage] = [:]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(LyricArtworkStyle.allCases) { style in
                    Button {
                        selection = style
                    } label: {
                        VStack(spacing: 6) {
                            Group {
                                if let image = previews[style] {
                                    Image(uiImage: image).resizable()
                                } else {
                                    Color.secondary.opacity(0.2)
                                }
                            }
                            .frame(width: 74, height: 160)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14)
                                    .strokeBorder(style == selection ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 3)
                            }
                            Text(style.title)
                                .font(.caption.weight(style == selection ? .semibold : .regular))
                                .foregroundStyle(style == selection ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(style == selection ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .task(id: PreviewKey(track: player.current?.track.id, textScale: textScale)) {
            // Waits a moment so dragging the size slider doesn't draw nine
            // previews for every step.
            if !previews.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            await drawPreviews()
        }
    }

    private struct PreviewKey: Equatable {
        var track: String?
        var textScale: Double
    }

    private func drawPreviews() async {
        let textScale = textScale
        let track = player.current?.track
        var look = LyricArtwork.Look.fallback
        if let url = track?.coverURL(width: 640), let cover = await ImageStore.shared.image(for: url) {
            look = await Task.detached(priority: .utility) { LyricArtwork.look(from: cover) }.value
        }
        let title = track?.displayTitle ?? "Title"
        let artist = track?.artistNames ?? "Artist"
        for style in LyricArtworkStyle.allCases {
            let image = await Task.detached(priority: .utility) { () -> UIImage in
                let content = LyricArtwork.Content(
                    previous: "The line before", current: "The line that's being sung right now",
                    next: "The next line", style: style, lineStart: 0.6, textScale: textScale
                )
                let full = LyricArtwork.preview(LyricArtwork.Scene(look: look, content: content, title: title, artist: artist))
                let visible = LyricArtwork.stage(for: CGRect(origin: .zero, size: full.size), tall: true).visible
                // Small copies, so nine full frames don't stay in memory.
                let size = CGSize(width: 222, height: 480)
                let scale = size.height / visible.height
                return LyricArtwork.image(size: size) { _ in
                    full.draw(in: CGRect(x: -visible.minX * scale, y: 0, width: full.size.width * scale, height: full.size.height * scale))
                }
            }.value
            previews[style] = image
        }
    }
}

/// The picked lyric style changing from one line to the next with the
/// picked transition, over and over, as the lock screen would show it.
private struct LyricTransitionPreview: View {
    let style: LyricArtworkStyle
    let transition: LyricTransition
    let seconds: Double
    let textScale: Double

    @Environment(MusaPlayer.self) private var player
    @State private var frames: [UIImage] = []

    private struct Key: Equatable {
        var track: String?
        var style: LyricArtworkStyle
        var transition: LyricTransition
        var seconds: Double
        var textScale: Double
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: frames.isEmpty)) { timeline in
            Group {
                if frames.isEmpty {
                    Color.secondary.opacity(0.2)
                } else {
                    let tick = Int(timeline.date.timeIntervalSinceReferenceDate * 30)
                    Image(uiImage: frames[tick % frames.count]).resizable()
                }
            }
        }
        .frame(width: 111, height: 240)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityLabel("Preview of the line change")
        .task(id: Key(track: player.current?.track.id, style: style, transition: transition, seconds: seconds, textScale: textScale)) {
            if !frames.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            await draw()
        }
    }

    private func draw() async {
        let track = player.current?.track
        var look = LyricArtwork.Look.fallback
        if let url = track?.coverURL(width: 640), let cover = await ImageStore.shared.image(for: url) {
            look = await Task.detached(priority: .utility) { LyricArtwork.look(from: cover) }.value
        }
        let title = track?.displayTitle ?? "Title"
        let artist = track?.artistNames ?? "Artist"
        let (style, transition, seconds, textScale) = (style, transition, seconds, textScale)
        let made = await Task.detached(priority: .utility) { () -> [UIImage] in
            let content = LyricArtwork.Content(
                previous: "The line before", current: "The line that's being sung right now",
                next: "The next line", style: style, lineStart: 0.6, textScale: textScale,
                transition: transition, transitionSeconds: seconds
            )
            let scene = LyricArtwork.Scene(look: look, content: content, title: title, artist: artist)
            var oldScene = scene
            oldScene.content = LyricArtwork.outgoing(content) ?? content
            let canvas = CGRect(origin: .zero, size: LyricArtwork.clipSize)
            let from = LyricArtwork.prepare(oldScene, canvas: canvas, tall: true)
            let to = LyricArtwork.prepare(scene, canvas: canvas, tall: true)
            // Drawn straight at the small size, cut to what a phone shows.
            let visible = to.stage.visible
            let size = CGSize(width: 222, height: 480)
            let scale = size.height / visible.height
            func frame(_ body: (CGContext) -> Void) -> UIImage {
                LyricArtwork.image(size: size) { context in
                    let cg = context.cgContext
                    cg.scaleBy(x: scale, y: scale)
                    cg.translateBy(x: -visible.minX, y: 0)
                    body(cg)
                }
            }
            let old = frame { LyricArtwork.drawFrame(from, time: 0.6, $0) }
            let new = frame { LyricArtwork.drawFrame(to, time: 0.6, $0) }
            var frames = Array(repeating: old, count: 30)
            if transition != .cut {
                let count = LyricArtwork.introFrames(content)
                for index in 0..<count {
                    frames.append(frame {
                        LyricArtwork.drawTransition(
                            from: from, to: to, progress: Double(index) / Double(count),
                            time: 0.6 + Double(index) / Double(LyricArtwork.transitionFPS), $0
                        )
                    })
                }
            }
            frames += Array(repeating: new, count: 45)
            return frames
        }.value
        guard !Task.isCancelled else { return }
        frames = made
    }
}

/// What the lock screen artwork did lately, newest first.
/// How much the kept lock screen clips take, with a button to remove them.
private struct MadeClipsRow: View {
    @State private var usage: (bytes: Int, songs: Int)?

    var body: some View {
        HStack {
            if let usage {
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(usage.bytes), countStyle: .file)), \(usage.songs) \(usage.songs == 1 ? "song" : "songs")")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove", role: .destructive) {
                Task {
                    await LockArtStore.shared.removeAll()
                    usage = await LockArtStore.shared.usage()
                }
            }
            .buttonStyle(.borderless)
        }
        .task { usage = await LockArtStore.shared.usage() }
    }
}

private struct LockArtLogView: View {
    @State private var entries = LockArtLog.recent

    var body: some View {
        List {
            if entries.isEmpty {
                Text("Nothing yet. Play a track and lock the phone.").foregroundStyle(.secondary)
            }
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                Text(entry).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle("Lock screen log")
        .refreshable { entries = LockArtLog.recent }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: entries.joined(separator: "\n")) { Image(systemName: "square.and.arrow.up") }
            }
        }
    }
}
