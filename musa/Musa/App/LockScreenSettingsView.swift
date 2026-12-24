import SwiftUI
import UIKit

/// Everything about the lock screen: what Musa is doing for the playing
/// track, the lyrics and their look, the cover when no lyrics show, the
/// Live Activity, and the lyric clips made ahead.
struct LockScreenSettingsView: View {
    @Environment(AppSettings.self) private var settings
    /// The lyric text size while the slider is dragged. Saved when it's let go.
    @State private var draggedTextScale: Double?
    /// Filled when the page appears, before its first frame. A starting value
    /// would be worked out again each time the parent page redraws.
    @State private var diagnostics: LockScreenDiagnostics?

    private var blockers: [String] { diagnostics?.blockers ?? [] }

    var body: some View {
        @Bindable var settings = settings
        let textScale = draggedTextScale ?? settings.lyricTextScale
        let textScaleBinding = Binding(get: { textScale }, set: { draggedTextScale = $0 })
        MusaForm {
            Section {
                NowPlayingRows()
                ForEach(blockers, id: \.self) { blocker in
                    Label(blocker, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Now playing")
            } footer: {
                Text("Musa makes the song's lyrics in parts of 15 seconds, from where the song is, and joins the parts made into one clip as long as the clip length below. Until a clip is on, each line shows as a still.\(blockers.isEmpty ? "" : " Until the warnings above are gone, iOS shows a still picture instead of anything moving.")")
            }

            Section {
                Picker("Lyrics on the lock screen", selection: $settings.lockScreenLyrics) {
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
                            // Saved once the finger lets go, not on every step.
                            if !editing, let dragged = draggedTextScale {
                                settings.lyricTextScale = dragged
                                draggedTextScale = nil
                            }
                        }
                    }
                }
                // The Live Activity's lines change this way too.
                if settings.lockScreenLyrics == .artwork || settings.lyricsLiveActivity {
                    Picker("Next line comes in", selection: $settings.lyricTransition) {
                        ForEach(LyricTransition.allCases) { Text($0.title).tag($0) }
                    }
                    if settings.lockScreenLyrics == .artwork, settings.lyricTransition != .cut {
                        Picker("Speed", selection: $settings.lyricTransitionSeconds) {
                            ForEach(AppSettings.lyricTransitionSpeeds, id: \.seconds) { Text($0.title).tag($0.seconds) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                if settings.lockScreenLyrics == .artwork {
                    LyricTransitionPreview(
                        style: settings.lyricArtworkStyle, transition: settings.lyricTransition,
                        seconds: settings.lyricTransitionSeconds, textScale: textScale
                    )
                }
            } header: {
                Text("Lyrics")
            } footer: {
                Text("For tracks with synced lyrics. As the cover, the line being sung fills the lock screen in the style you pick, on the track's accent colour. In place of the artist, the line shows under the title instead of the artist's name.")
            }

            Section {
                Picker("Cover", selection: $settings.lockScreenMotion) {
                    ForEach(LockScreenMotion.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("When no lyrics show")
            } footer: {
                Text("Album covers that move are the album's video cover, for albums that have one. A music video plays a part of the track's video that follows the song, on Wi-Fi only, and the album's moving cover otherwise.")
            }

            Section {
                Toggle("Lyrics card", isOn: $settings.lyricsLiveActivity)
                if settings.lyricsLiveActivity {
                    Picker("Sung part of the line", selection: $settings.liveActivityKaraoke) {
                        ForEach(LyricKaraoke.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Song progress bar", isOn: $settings.liveActivityProgress)
                }
            } header: {
                Text("Live Activity")
            } footer: {
                Text("A card with the line being sung, on the lock screen and in the Dynamic Island. iOS moves the sung part and the progress bar itself, so they keep moving even when Musa can't update the card.")
            }

            Section {
                ForEach(LyricArtworkStyle.allCases) { style in
                    Toggle(style.title, isOn: Binding(
                        get: { settings.downloadLyricStyles.contains(style) },
                        set: { on in
                            if on { settings.downloadLyricStyles.insert(style) } else { settings.downloadLyricStyles.remove(style) }
                        }
                    ))
                }
                DownloadRows()
            } header: {
                Text("Downloaded songs")
            } footer: {
                Text("Downloaded songs get their lyric clips made ahead in these styles, and their lyrics are saved, so they move at once on the lock screen, also offline. Each style takes about 20 MB a song. They're made while Musa is open, after the playing song's.")
            }

            Section {
                Picker("Space for lyric clips", selection: $settings.lockScreenCacheMB) {
                    ForEach(AppSettings.lockScreenCacheSizes, id: \.self) { megabytes in
                        Text(megabytes >= 1000 ? "\(megabytes / 1000) GB" : "\(megabytes) MB").tag(megabytes)
                    }
                }
                MadeClipsRow()
                Picker("Clip length", selection: $settings.lockScreenClipLength) {
                    ForEach(LockScreenClipLength.allCases) { Text($0.title).tag($0) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Start clips later by")
                        Spacer()
                        Text(String(format: "%.1f s", settings.lockScreenDelay))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.lockScreenDelay, in: 0...1.5, step: 0.1)
                }
            } header: {
                Text("Saved lyric clips")
            } footer: {
                Text("Clips of songs played before are kept, newest first, so they move at once next time. Downloaded songs' clips are kept on top of this. Clip length is how much of the song the lock screen gets at a time. Each new clip stands still for a moment while it loads, so the whole song stops least. If the lines on the lock screen come late, start clips later.")
            }
        }
        .navigationTitle("Lock screen")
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
    }
}

/// What Musa does for the playing track. In a view of its own, as it
/// changes with every part made, and the whole page would be worked out
/// again each time.
private struct NowPlayingRows: View {
    @State private var status = LockArtStatus.shared

    var body: some View {
        if let title = status.trackTitle {
            LabeledContent("Track", value: title)
            LabeledContent("Lyrics", value: status.lyrics)
            LabeledContent("Showing", value: status.showing)
            if status.partsTotal > 0 {
                LabeledContent("Song made") {
                    HStack(spacing: 8) {
                        ProgressView(value: Double(status.partsMade), total: Double(max(status.partsTotal, 1)))
                            .frame(width: 70)
                        Text("\(status.partsMade) of \(status.partsTotal) parts").monospacedDigit()
                    }
                }
            }
            LabeledContent("Working on", value: status.making ?? "Nothing")
            if let load = status.loadSeconds {
                LabeledContent("A clip takes to start", value: String(format: "%.1f s", load))
            }
        } else {
            Text("Nothing is playing.").foregroundStyle(.secondary)
        }
    }
}

/// How far the downloaded songs' clips are, on their own for the same reason.
private struct DownloadRows: View {
    @State private var status = LockArtStatus.shared

    var body: some View {
        LabeledContent("Done", value: status.downloads)
        if let making = status.downloadsMaking {
            LabeledContent("Working on", value: making)
        }
    }
}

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
            // Waits a moment so dragging the size slider doesn't draw three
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
        // Side by side, each shown as soon as it's drawn.
        await withTaskGroup(of: (LyricArtworkStyle, UIImage).self) { group in
            for style in LyricArtworkStyle.allCases {
                let content = LyricArtwork.Content(
                    previous: "The line before", current: "The line that's being sung right now",
                    next: "The next line", style: style, lineStart: 0.6, textScale: textScale
                )
                let scene = LyricArtwork.Scene(look: look, content: content, title: title, artist: artist)
                group.addTask(priority: .utility) { (style, Self.preview(scene)) }
            }
            for await (style, image) in group {
                guard !Task.isCancelled else { return }
                previews[style] = image
            }
        }
    }

    /// The part of the frame a phone shows, as a small copy, so full frames
    /// don't stay in memory.
    nonisolated private static func preview(_ scene: LyricArtwork.Scene) -> UIImage {
        let full = LyricArtwork.preview(scene)
        let visible = LyricArtwork.stage(for: CGRect(origin: .zero, size: full.size), tall: true).visible
        let size = CGSize(width: 222, height: 480)
        let scale = size.height / visible.height
        return LyricArtwork.image(size: size) { _ in
            full.draw(in: CGRect(x: -visible.minX * scale, y: 0, width: full.size.width * scale, height: full.size.height * scale))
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

/// How much the kept lock screen clips take, with a button to remove them.
private struct MadeClipsRow: View {
    @State private var usage: (bytes: Int, songs: Int)?

    var body: some View {
        HStack {
            if let usage {
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(usage.bytes), countStyle: .file)), \(usage.songs) \(usage.songs == 1 ? "set of lyrics" : "sets of lyrics")")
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
