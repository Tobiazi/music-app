import AVKit
import SwiftUI

/// The full player: the cover over a blurred copy of itself, then the
/// title, scrubber and controls. Always dark, so it reads well on any cover.
struct NowPlayingView: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @State private var showsQueue = false

    var body: some View {
        Group {
            if let entry = player.current {
                content(entry)
            } else {
                ContentUnavailableView("Nothing is playing", systemImage: "music.note")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A background never changes the layout, so the oversized blurred cover
        // can't widen the screen's content.
        .background {
            NowPlayingBackground(url: player.current?.track.coverURL(width: 640))
        }
        .environment(\.colorScheme, .dark)
        .sheet(isPresented: $showsQueue) {
            QueueView()
                .presentationDetents([.medium, .large])
                .musaTheme()
        }
    }

    private func content(_ entry: QueueEntry) -> some View {
        let track = entry.track
        return VStack(spacing: 20) {
            HStack {
                GlassIconButton(systemImage: "chevron.down", label: "Close") { dismiss() }
                Spacer()
                VStack(spacing: 1) {
                    Text("Playing from")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(entry.context.name ?? "Queue")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                Spacer()
                GlassIconButton(systemImage: "list.bullet", label: "Queue") { showsQueue = true }
            }

            Spacer(minLength: 0)

            ArtworkView(url: track.coverURL(width: 1080))
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                .scaleEffect(player.isPlaying ? 1 : 0.88)
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)

            Spacer(minLength: 0)

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.displayTitle)
                        .font(.title2.bold())
                        .lineLimit(1)
                    Menu {
                        ForEach(track.artists) { artist in
                            Button("Go to \(artist.name)") { navigation.open(.artist(artist)) }
                        }
                    } label: {
                        Text(track.artistNames)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.tint)
                            .lineLimit(1)
                    }
                    // An empty line stands in for a missing album, so the controls don't move.
                    Group {
                        if let album = track.album {
                            Button(album.title) { navigation.open(.album(album)) }
                                .buttonStyle(.plain)
                        } else {
                            Text(" ")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                Menu {
                    TrackMenuItems(track: track, context: entry.context)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("More")
            }

            Scrubber()

            Controls()

            HStack(spacing: 10) {
                QualityBadge()
                SleepBadge()
                Spacer()
                Text(player.outputRoute.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                RoutePicker()
                    .frame(width: 32, height: 32)
            }

            StatusLine()
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
}

/// The cover blurred behind Now Playing, darkened so white text reads well.
private struct NowPlayingBackground: View {
    let url: URL?

    var body: some View {
        // The image fills an overlay of a plain colour and is clipped to it,
        // so its scaled-to-fill size stays inside the screen.
        Color.black
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
                .blur(radius: 70)
                .saturation(1.4)
                .opacity(0.9)
            }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: url)
    }
}

/// Elapsed time slider. Seeks when the finger lifts.
private struct Scrubber: View {
    @Environment(MusaPlayer.self) private var player
    @State private var position: Double?

    var body: some View {
        VStack(spacing: 4) {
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
            .tint(.white)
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
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(player.shuffle ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(player.shuffle ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30))
                    .frame(width: 56, height: 56)
            }
            .accessibilityLabel("Previous track")
            Spacer()
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 38))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 80, height: 80)
                    .contentShape(Circle())
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30))
                    .frame(width: 56, height: 56)
            }
            .accessibilityLabel("Next track")
            Spacer()
            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(player.repeatMode == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(repeatLabel(player.repeatMode))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }
}

func repeatLabel(_ mode: RepeatMode) -> String {
    switch mode {
    case .off: "Repeat off"
    case .all: "Repeat all"
    case .one: "Repeat once"
    }
}

/// The format Tidal sent, such as FLAC or Hi-res FLAC.
private struct QualityBadge: View {
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        if let stream = player.stream {
            Text(stream.formatLabel)
                .font(.caption.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                .accessibilityLabel("Format \(stream.formatLabel), asked for \(stream.requestedQuality.title)")
        }
    }
}

/// Shows that a sleep timer is set.
private struct SleepBadge: View {
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        if player.sleepTimerEnd != nil || player.sleepsAtEndOfTrack {
            Image(systemName: "moon.zzz.fill")
                .font(.caption.bold())
                .foregroundStyle(.tint)
                .padding(6)
                .glassEffect(.regular, in: .circle)
                .accessibilityLabel("Sleep timer on")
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
        view.tintColor = .white
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Queue

struct QueueView: View {
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        NavigationStack {
            List {
                if let current = player.current {
                    Section {
                        HStack(spacing: 12) {
                            QueueRow(entry: current, isCurrent: true)
                            Button {
                                player.togglePlayPause()
                            } label: {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.body.weight(.semibold))
                                    .contentTransition(.symbolEffect(.replace))
                                    .frame(width: 40, height: 40)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                        }
                    } header: {
                        Text("Playing \(current.context.name ?? "the queue")")
                    }
                }
                Section {
                    ForEach(player.queue.upNext) { entry in
                        Button {
                            player.jump(to: entry.id)
                        } label: {
                            QueueRow(entry: entry, isCurrent: false)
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
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear", role: .destructive) { player.clearUpNext() }
                        .disabled(player.queue.upNext.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
            }
            .safeAreaInset(edge: .bottom) {
                QueueControls()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
    }
}

/// Shuffle, repeat and the sleep timer as three glass tiles.
private struct QueueControls: View {
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    player.setShuffle(!player.shuffle)
                } label: {
                    GlassTileLabel(title: "Shuffle", systemImage: "shuffle", isOn: player.shuffle)
                }
                .buttonStyle(.plain)

                Button {
                    player.cycleRepeatMode()
                } label: {
                    GlassTileLabel(
                        title: repeatLabel(player.repeatMode),
                        systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                        isOn: player.repeatMode != .off
                    )
                }
                .buttonStyle(.plain)

                Menu {
                    Button("15 minutes") { player.setSleepTimer(minutes: 15) }
                    Button("30 minutes") { player.setSleepTimer(minutes: 30) }
                    Button("45 minutes") { player.setSleepTimer(minutes: 45) }
                    Button("1 hour") { player.setSleepTimer(minutes: 60) }
                    Button("End of track") { player.setSleepAtEndOfTrack() }
                    if player.sleepTimerEnd != nil || player.sleepsAtEndOfTrack {
                        Button("Turn off timer", role: .destructive) { player.cancelSleepTimer() }
                    }
                } label: {
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        GlassTileLabel(
                            title: timerTitle(now: context.date),
                            systemImage: "timer",
                            isOn: player.sleepTimerEnd != nil || player.sleepsAtEndOfTrack
                        )
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func timerTitle(now: Date) -> String {
        if player.sleepsAtEndOfTrack { return "End of track" }
        guard let end = player.sleepTimerEnd else { return "Timer" }
        let minutes = max(Int((end.timeIntervalSince(now) / 60).rounded(.up)), 1)
        return "\(minutes) min"
    }
}

private struct QueueRow: View {
    let entry: QueueEntry
    let isCurrent: Bool

    @Environment(MusaPlayer.self) private var player

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: entry.track.coverURL(width: 160), size: 48)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isCurrent {
                        Image(systemName: "waveform")
                            .font(.caption.bold())
                            .foregroundStyle(.tint)
                            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                    }
                    Text(entry.track.displayTitle)
                        .lineLimit(1)
                        .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                }
                HStack(spacing: 5) {
                    if entry.track.explicit { ExplicitBadge() }
                    Text(entry.track.artistNames)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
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
