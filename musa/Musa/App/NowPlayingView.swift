import AVKit
import SwiftUI

/// The full player: the cover (or the lyrics) over a blurred copy of itself,
/// then the title, scrubber and controls near the bottom. Always dark.
struct NowPlayingView: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @Environment(LibraryState.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var showsQueue = false
    @State private var showsLyrics = false
    @State private var showsSyncControls = false
    @State private var syncHaptic = 0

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
            NowPlayingBackground(
                url: player.current?.track.coverURL(width: 640),
                colorURL: player.current?.track.coverURL(width: 160)
            )
        }
        .background { NextCovers() }
        .environment(\.colorScheme, .dark)
        // The main view's own messages are behind this sheet.
        .overlay(alignment: .top) { ToastView() }
        .sheet(isPresented: $showsQueue) {
            QueueView()
                .presentationDetents([.medium, .large])
                .musaTheme()
        }
        .addToPlaylistSheet(Bindable(navigation).addToPlaylist)
        .creditsSheet(Bindable(navigation).credits)
    }

    private func content(_ entry: QueueEntry) -> some View {
        let track = entry.track
        return VStack(spacing: 0) {
            HStack(alignment: .center) {
                GlassIconButton(systemImage: "chevron.down", label: "Close") { dismiss() }
                Spacer(minLength: 12)
                VStack(spacing: 2) {
                    Text(playingFrom(entry.context))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(entry.context.name ?? "Queue")
                        .font(.caption.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                GlassIconButton(systemImage: "list.bullet", label: "Queue") { showsQueue = true }
            }

            if showsLyrics {
                // The lyrics fill the space down to the title, with no gap.
                LyricsPanel(showsSyncControls: showsSyncControls)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
            } else {
                // The player and the background have loaded the smaller one.
                ArtworkView(url: track.coverURL(width: 1080), standIn: track.coverURL(width: 640))
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                    .scaleEffect(player.isPlaying ? 1 : 0.9)
                    .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 22)

                Spacer(minLength: 12)
            }

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.displayTitle)
                        .font(.title2.bold())
                        .lineLimit(1)
                    Button {
                        if let artist = track.artists.first { navigation.open(.artist(artist)) }
                    } label: {
                        Text(track.artistNames)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.tint)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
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
                Button {
                    Task {
                        if let message = await library.toggleLike(track) { navigation.showToast(message) }
                    }
                } label: {
                    Image(systemName: library.isLiked(track.id) ? "heart.fill" : "heart")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(library.isLiked(track.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(library.isLiked(track.id) ? "Remove from Liked tracks" : "Like")
                Menu {
                    TrackMenuItems(track: track, context: entry.context)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("More")
            }

            Scrubber()
                .padding(.top, 14)

            Controls()
                .padding(.top, 6)

            HStack(spacing: 10) {
                if settings.showsTrackBadges {
                    QualityBadge()
                    TempoKeyBadge(trackID: track.id)
                }
                SleepBadge()
                Spacer(minLength: 4)
                // Tap shows or hides the lyrics. A long press shows them with
                // the sync buttons, or hides the sync buttons again.
                Image(systemName: "quote.bubble.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(showsLyrics ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .onTapGesture {
                        withAnimation(.snappy) {
                            showsLyrics.toggle()
                            if !showsLyrics { showsSyncControls = false }
                        }
                    }
                    .onLongPressGesture(minimumDuration: 0.4) {
                        withAnimation(.snappy) {
                            showsSyncControls = !(showsLyrics && showsSyncControls)
                            showsLyrics = true
                        }
                        syncHaptic += 1
                    }
                    .sensoryFeedback(.impact(weight: .medium), trigger: syncHaptic)
                    .accessibilityElement()
                    .accessibilityLabel(showsLyrics ? "Hide lyrics" : "Show lyrics")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { withAnimation(.snappy) { showsLyrics.toggle() } }
                    .accessibilityAction(named: showsSyncControls ? "Hide sync buttons" : "Show sync buttons") {
                        withAnimation(.snappy) {
                            showsSyncControls.toggle()
                            showsLyrics = true
                        }
                    }
                RoutePicker()
                    .frame(width: 32, height: 32)
            }
            .padding(.top, 8)

            StatusLine()
                .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        // The bottom row reaches into the home indicator's safe area, which
        // moves the controls about 20 points lower than the safe area allows.
        .padding(.bottom, 18)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func playingFrom(_ context: PlayContext) -> String {
        switch context.kind {
        case .album: "Playing from album"
        case .playlist: "Playing from playlist"
        case .artist: "Playing from artist"
        case .search: "Playing from search"
        case .favorites: "Playing from Liked tracks"
        case .queue: "Playing from queue"
        case .radio: "Autoplay"
        }
    }
}

/// Loads the next track's covers while Now Playing is open, so a skip shows
/// them at once. In a view of its own, since it reads the queue: the page
/// would redraw for each change of it.
private struct NextCovers: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(NetworkMonitor.self) private var network

    var body: some View {
        let next = player.queue.upNext.first?.track
        Color.clear
            .task(id: next?.id) {
                guard let next, !network.isConstrained else { return }
                // Not for the tracks that quick skips pass.
                try? await Task.sleep(for: .seconds(1))
                for width in [640, 1080] {
                    guard !Task.isCancelled else { return }
                    if let url = next.coverURL(width: width) { _ = await ImageStore.shared.image(for: url, inLine: true) }
                }
            }
    }
}

/// Synced lyrics that follow the song, with buttons to shift them when they're off.
private struct LyricsPanel: View {
    /// The sync buttons show after a long press on the lyrics button.
    let showsSyncControls: Bool

    @Environment(LyricsController.self) private var lyrics
    @Environment(MusaPlayer.self) private var player
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 10) {
            switch lyrics.state {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .idle, .none:
                Text("No lyrics for this track.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded:
                if let found = lyrics.lyrics, found.isSynced {
                    synced(found)
                    if showsSyncControls {
                        offsetControls
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                } else {
                    ScrollView {
                        Text(lyrics.lyrics?.text ?? "")
                            .font(lineFont)
                            .lineSpacing(6)
                            .multilineTextAlignment(settings.centersLyrics ? .center : .leading)
                            .frame(maxWidth: .infinity, alignment: settings.centersLyrics ? .center : .leading)
                    }
                }
                if showsSyncControls || lyrics.lyrics?.isSynced != true, let provider = lyrics.lyrics?.provider {
                    Text("Lyrics from \(provider.capitalized)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var lineFont: Font { .system(size: settings.lyricsTextSize.points, weight: .bold) }

    private func synced(_ found: Lyrics) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(found.lines) { line in
                        LyricLineText(
                            text: line.text, isCurrent: line.id == lyrics.currentIndex,
                            size: settings.lyricsTextSize.points, isCentered: settings.centersLyrics
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { player.seek(to: lyrics.position(of: line)) }
                        .id(line.id)
                    }
                }
                .padding(.vertical, 40)
                .animation(.easeInOut(duration: 0.25), value: lyrics.currentIndex)
            }
            .scrollIndicators(.hidden)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.12),
                        .init(color: .black, location: 0.88),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .onChange(of: lyrics.currentIndex) { _, index in
                // Before the first line, such as when a song starts, back to the top.
                withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(index ?? 0, anchor: .center) }
            }
            .onAppear {
                if let index = lyrics.currentIndex { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    /// Shifts the lyrics in half-second steps. The value is kept per track.
    private var offsetControls: some View {
        HStack(spacing: 10) {
            Button {
                lyrics.adjustOffset(by: -0.5)
            } label: {
                Label("Later", systemImage: "minus").font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            Button {
                lyrics.resetOffset()
            } label: {
                Text(lyrics.offset == 0 ? "In sync" : String(format: "%+.1f s", lyrics.offset))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(lyrics.offset == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .frame(minWidth: 70)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Resets the lyrics offset")
            Button {
                lyrics.adjustOffset(by: 0.5)
            } label: {
                Label("Earlier", systemImage: "plus").font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}

/// One line of the synced lyrics. In a view of its own, so only the two
/// lines that change are drawn again when the song moves on.
private struct LyricLineText: View {
    let text: String
    let isCurrent: Bool
    let size: CGFloat
    let isCentered: Bool

    var body: some View {
        // Plain bold system text that only changes brightness, since scaling
        // text makes it look soft.
        Text(text.isEmpty ? "♪" : text)
            .font(.system(size: size, weight: .bold))
            .lineSpacing(2)
            .multilineTextAlignment(isCentered ? .center : .leading)
            .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.32))
            .frame(maxWidth: .infinity, alignment: isCentered ? .center : .leading)
    }
}

/// What's behind Now Playing, as picked in Settings: the cover blurred, its
/// colour, the page colour or black. Dark enough for white text.
private struct NowPlayingBackground: View {
    let url: URL?
    /// The small cover, whose colour the mini player and pages use too.
    let colorURL: URL?

    @Environment(AppSettings.self) private var settings
    @Environment(ArtworkColors.self) private var colors
    @Environment(\.musaPalette) private var palette

    var body: some View {
        Group {
            switch settings.nowPlayingBackdrop {
            case .blur:
                blurredCover
            case .cover:
                LinearGradient(colors: [coverColor, .black], startPoint: .top, endPoint: .bottom)
                    .animation(.easeInOut(duration: 0.6), value: coverColor)
            case .page:
                palette?.darkPage.color ?? Color.black
            case .black:
                Color.black
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: url)
        .task(id: "\(settings.nowPlayingBackdrop.rawValue) \(colorURL?.absoluteString ?? "")") {
            if settings.nowPlayingBackdrop == .cover { await colors.load(colorURL) }
        }
    }

    private var coverColor: Color {
        colors.backdrop(for: colorURL, scheme: .dark) ?? Color(white: 0.12)
    }

    private var blurredCover: some View {
        // The image fills an overlay of a plain colour and is clipped to it,
        // so its scaled-to-fill size stays inside the screen.
        Color.black
            .overlay {
                GeometryReader { proxy in
                    BlurredCoverView(url: url, area: proxy.size)
                }
                .saturation(1.4)
                .opacity(0.9)
            }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
            }
            .clipped()
    }
}

/// The time bar. Like the lock screen's, it can be grabbed anywhere and
/// moves relative to where the finger started. Seeks when the finger lifts.
private struct Scrubber: View {
    @Environment(MusaPlayer.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var dragStart: Double?
    /// The queue entry the drag started on.
    @State private var dragEntry: UUID?
    @State private var position: Double?
    @GestureState private var isDragging = false

    var body: some View {
        let duration = max(player.duration, 1)
        let shown = position ?? min(player.elapsed, duration)
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule()
                        .fill(settings.tintsScrubber ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.white))
                        .frame(width: width * CGFloat(shown / duration))
                }
                .frame(height: position == nil ? 6 : 12)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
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
                        .onEnded { value in
                            if abs(value.translation.width) > 2, let target = position {
                                player.seek(to: target)
                            }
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
            .frame(height: 30)
            HStack {
                Text(formatTime(shown))
                Spacer()
                Text("-" + formatTime(max(duration - shown, 0)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(position == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(formatTime(shown)) of \(formatTime(duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.seek(to: min(player.elapsed + 10, duration))
            case .decrement: player.seek(to: max(player.elapsed - 10, 0))
            @unknown default: break
            }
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
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(player.shuffle ? "Shuffle on" : "Shuffle off")
            Spacer()
            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30))
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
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
                    .contentShape(Rectangle())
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
                    .contentShape(Rectangle())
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
            Label(stream.formatLabel, systemImage: stream.isDownloaded ? "arrow.down.circle.fill" : "dot.radiowaves.left.and.right")
                .labelStyle(BadgeLabelStyle(showsIcon: stream.isDownloaded))
                .font(.caption.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                .accessibilityLabel("Format \(stream.formatLabel), asked for \(stream.requestedQuality.title)")
        }
    }
}

/// The tempo and key of the track, such as "116 BPM · F♯ minor", when
/// Tidal has them. Hidden otherwise.
private struct TempoKeyBadge: View {
    let trackID: String

    @Environment(TrackDetailsStore.self) private var store

    var body: some View {
        let details = store.cached(trackID)
        let parts = [details?.tempoText, details?.keyName].compactMap { $0 }
        Group {
            if !parts.isEmpty {
                Text(parts.joined(separator: " · "))
                    .font(.caption.bold())
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .accessibilityLabel(parts.joined(separator: ", "))
            }
        }
        .animation(.smooth, value: parts)
        // The player looks the track up when it starts. This covers a track
        // that started before the app last quit.
        .task(id: trackID) { store.prefetch([trackID]) }
    }
}

/// The format, with an arrow when the track plays from a download.
private struct BadgeLabelStyle: LabelStyle {
    let showsIcon: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            if showsIcon { configuration.icon }
            configuration.title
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

    /// Always one line high, empty or not, so a message appearing or going
    /// away doesn't move the rest of Now Playing.
    var body: some View {
        let (message, color) = status
        Text(message ?? " ")
            .font(.footnote)
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .lineLimit(1, reservesSpace: true)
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
