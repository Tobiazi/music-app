import SwiftUI

/// Settings, Developer options: records a session for the replay test.
struct DeveloperSettingsView: View {
    @Environment(SessionRecorder.self) private var recorder
    @State private var status = SessionLog.shared.status
    @State private var confirmsDelete = false
    @Environment(LyricsController.self) private var lyrics
    @State private var testing = false
    @State private var testResult: String?

    var body: some View {
        Form {
            Section {
                Button {
                    testing = true
                    Task {
                        testResult = await lyrics.runLockScreenTest()
                        testing = false
                    }
                } label: {
                    HStack {
                        Text("Lock screen animation test")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(testing)
                if let testResult {
                    Text(testResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                NavigationLink("Lock screen log") { LockScreenLogList() }
            } footer: {
                Text("Plays a clip of changing colours with a counter on the lock screen for 60 seconds, instead of the lyrics. If the lock screen shows it moving, moving artwork works on this phone. Play a track first.")
            }

            Section {
                Toggle("Record session", isOn: Binding(
                    get: { recorder.isRecording },
                    set: { isOn in
                        if isOn {
                            recorder.start()
                        } else {
                            Task { await recorder.stopAndSend() }
                        }
                        status = SessionLog.shared.status
                    }
                ))
                .disabled(recorder.isSending)
                if let started = status.started {
                    LabeledContent("Started", value: started.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Entries", value: "\(status.lines)")
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(status.bytes), countStyle: .file))
                }
            } footer: {
                Text("While this is on, Musa records what it gets from Tidal, where you tap and swipe, what you type outside Settings, and which screen is open. Your Tidal login isn't recorded. A red dot under the notch shows that recording is on. Turning it off sends the recording to musa-stats, where a test plays it back in the iOS Simulator and takes screenshots.")
            }

            Section {
                Button {
                    Task { await recorder.send() }
                } label: {
                    HStack {
                        Text("Send recording now")
                        Spacer()
                        if recorder.isSending { ProgressView() }
                    }
                }
                .disabled(recorder.isSending || status.id == nil)
                Button("Delete recording", role: .destructive) {
                    confirmsDelete = true
                }
                .disabled(recorder.isSending || status.id == nil)
                if let result = recorder.lastResult {
                    Text(result)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Sending doesn't stop the recording. Sending it again replaces the copy on the server.")
            }
        }
        .navigationTitle("Developer options")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete the recording on this phone?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete recording", role: .destructive) {
                recorder.discard()
                status = SessionLog.shared.status
            }
        } message: {
            Text("A copy that was already sent stays on musa-stats.")
        }
        .task {
            while !Task.isCancelled {
                status = SessionLog.shared.status
                recorder.refreshStatus()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// What the lock screen artwork did lately, newest first, to read after
/// the test.
private struct LockScreenLogList: View {
    @State private var entries = LockArtLog.recent

    var body: some View {
        List(Array(entries.enumerated()), id: \.offset) { _, entry in
            Text(entry).font(.caption.monospaced())
        }
        .refreshable { entries = LockArtLog.recent }
        .navigationTitle("Lock screen log")
        .navigationBarTitleDisplayMode(.inline)
    }
}
