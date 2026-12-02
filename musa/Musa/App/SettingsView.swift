import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @Environment(TidalAuth.self) private var auth
    @Environment(MusaPlayer.self) private var player
    @Environment(TidalPlayReporter.self) private var reporter

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Wi-Fi", selection: $settings.wifiQuality) {
                    ForEach(StreamQuality.allCases) { Text($0.title).tag($0) }
                }
                Picker("Cellular", selection: $settings.cellularQuality) {
                    ForEach(StreamQuality.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("Network now", value: networkText)
            } header: {
                Text("Streaming quality")
            } footer: {
                Text("Lossless FLAC uses about 450 MB an hour, and hi-res uses more. A change applies from the next track. A metered network, such as a phone hotspot, uses the cellular setting.")
            }

            Section {
                Toggle("Report plays to Tidal", isOn: $settings.reportPlays)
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
            } header: {
                Text("Tidal reporting")
            } footer: {
                Text("Tidal's own apps report every play. Tidal pays artists and builds recommendations from these reports. An artist page can override this switch. For a track with several artists, the first listed artist decides.")
            }

            Section("Tidal account") {
                if let session = auth.session {
                    LabeledContent("User", value: String(session.userId))
                    LabeledContent("Country", value: session.countryCode)
                }
                Button("Log out", role: .destructive) {
                    player.stop()
                    auth.logout()
                }
            }

            Section("About") {
                LabeledContent("Version", value: appVersion)
            }
        }
        .navigationTitle("Settings")
    }

    private var networkText: String {
        var text = network.kind.title
        if network.isExpensive { text += ", metered" }
        let quality = settings.quality(cellular: network.usesCellularQuality)
        return "\(text), \(quality.title)"
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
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
