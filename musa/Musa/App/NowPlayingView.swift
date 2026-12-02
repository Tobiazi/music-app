import AVKit
import SwiftUI

struct NowPlayingView: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @State private var showsQueue = false

    var body: some View {
        NavigationStack {
            Group {
                if let entry = player.current {
                    content(entry.track)
                } else {
                    ContentUnavailableView("Nothing is playing", systemImage: "music.note")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .accessibilityLabel("Close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsQueue = true
                    } label: {
                        Image(systemName: "list.bullet")
                    }
                    .accessibilityLabel("Queue")
                }
            }
            .sheet(isPresented: $showsQueue) {
                QueueView()
            }
        }
    }

    private func content(_ track: Track) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            ArtworkView(url: track.coverURL(width: 1080))
                .shadow(radius: 12, y: 6)
                .padding(.horizontal, 8)

            VStack(spacing: 6) {
                Text(track.displayTitle)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                Menu {
                    ForEach(track.artists) { artist in
                        Button("Go to \(artist.name)") { navigation.open(.artist(artist)) }
                    }
                } label: {
                    Text(track.artistNames)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                // An empty line stands in for a missing album, so the controls don't move.
                Group {
                    if let album = track.album {
                        Button(album.title) { navigation.open(.album(album)) }
                    } else {
                        Text(" ")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Scrubber()

            Controls()

            HStack {
                QualityBadge()
                Spacer()
                Text(player.outputRoute.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                RoutePicker()
                    .frame(width: 32, height: 32)
            }

            StatusLine()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }
}

/// Elapsed time slider. Seeks when the finger lifts.
private struct Scrubber: View {
    @Environment(MusaPlayer.self) private var player
    @State private var position: Double?

    var body: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(
                    get: { position ?? min(player.elapsed, max(player.duration, 1)) },
                    set: { position = $0 }
                ),
                in: 0...max(player.duration, 1)
            ) { editing in
                if !editing, let target = position {
                    player.seek(to: target)
                    position = nil
                }
            }
            HStack {
                Text(formatTime(position ?? player.elapsed))
                Spacer()
                Text("-" + formatTime(max(player.duration - (position ?? player.elapsed), 0)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

private struct Controls: View {
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        HStack {
            Button {
                player.setShuffle(!player.shuffle)
            } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.shuffle ? Color.accentColor : Color.secondary)
            }
            .accessibilityLabel(player.shuffle ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.fill").font(.title)
            }
            .accessibilityLabel("Previous track")
            Spacer()
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 64))
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill").font(.title)
            }
            .accessibilityLabel("Next track")
            Spacer()
            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? Color.secondary : Color.accentColor)
            }
            .accessibilityLabel(repeatLabel)
        }
        .buttonStyle(.plain)
    }

    private var repeatLabel: String {
        switch player.repeatMode {
        case .off: "Repeat off"
        case .all: "Repeat all"
        case .one: "Repeat once"
        }
    }
}

/// The format Tidal sent, such as FLAC or Hi-res FLAC, and the requested quality.
private struct QualityBadge: View {
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        if let stream = player.stream {
            HStack(spacing: 6) {
                Text(stream.formatLabel)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                Text("Asked for \(stream.requestedQuality.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct StatusLine: View {
    @Environment(MusaPlayer.self) private var player

    /// Always two lines high, empty or not, so a message appearing or going
    /// away doesn't move the rest of Now Playing.
    var body: some View {
        let (message, color) = status
        Text(message ?? " ")
            .font(.footnote)
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .lineLimit(2, reservesSpace: true)
    }

    private var status: (String?, Color) {
        if let error = player.errorMessage { return (error, .red) }
        if player.isLoading { return ("Loading the stream", .secondary) }
        if player.isBuffering { return ("Buffering", .secondary) }
        if let stream = player.stream, stream.presentation == "PREVIEW" {
            return ("Tidal sent a 30-second preview (\(stream.previewReason ?? "no reason given")).", .orange)
        }
        return (nil, .secondary)
    }
}

/// The system AirPlay and Bluetooth output picker.
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct QueueView: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let current = player.current {
                    Section("Now playing") {
                        QueueRow(entry: current)
                    }
                }
                Section {
                    ForEach(player.queue.upNext) { entry in
                        Button {
                            player.jump(to: entry.id)
                        } label: {
                            QueueRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                    .onMove { source, destination in
                        player.moveUpNext(fromOffsets: source, toOffset: destination)
                    }
                    .onDelete { offsets in
                        player.removeUpNext(atOffsets: offsets)
                    }
                } header: {
                    Text("Next up")
                } footer: {
                    if player.queue.upNext.isEmpty {
                        Text(player.repeatMode == .all ? "Repeat all starts the queue again." : "Nothing is queued after this track.")
                    }
                }
            }
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Clear next up", role: .destructive) { player.clearUpNext() }
                        .disabled(player.queue.upNext.isEmpty)
                }
            }
        }
    }
}

private struct QueueRow: View {
    let entry: QueueEntry

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: entry.track.coverURL(width: 160), size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.track.displayTitle).lineLimit(1)
                Text(entry.track.artistNames)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if entry.isUserQueued {
                Text("Queued")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .layoutPriority(1)
            }
        }
        .contentShape(Rectangle())
    }
}
