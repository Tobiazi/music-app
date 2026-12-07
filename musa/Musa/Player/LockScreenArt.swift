import CoreMedia
import Foundation
import MediaPlayer
import UIKit

/// What moves on the lock screen when no lyric clip shows.
enum LockScreenMotion: String, CaseIterable, Identifiable {
    case off
    /// The album's video cover, for albums that have one.
    case albumCovers
    /// A part of the track's music video that follows the song, on Wi-Fi.
    /// Albums with a video cover show it when there's no music video.
    case musicVideos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .albumCovers: "Album video covers"
        case .musicVideos: "Music videos"
        }
    }
}

/// Makes and keeps the clips that the lock screen plays. The system asks
/// for a clip only while the lock screen is on, so clips are made then.
actor LockArtStore {
    static let shared = LockArtStore()

    private var running: [String: Task<URL?, Never>] = [:]
    private var lastRequest = Date.distantPast
    private let directory: URL
    /// Clips are written here and moved into `directory` once complete, so
    /// a clip cut off halfway is never handed to the lock screen.
    private let partial: URL

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("LockArt", isDirectory: true)
        partial = caches.appendingPathComponent("LockArtPartial", isDirectory: true)
        try? FileManager.default.removeItem(at: partial)
        for folder in [directory, partial] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    /// True when the lock screen asked for a clip in the last 20 seconds,
    /// which means the screen is probably on.
    var screenRecentlyOn: Bool { Date().timeIntervalSince(lastRequest) < 20 }

    /// Whether the clip for `id` is made and waiting.
    func has(_ id: String) -> Bool {
        let name = Self.fileName(id)
        return ["mp4", "mov"].contains { ext in
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).appendingPathExtension(ext).path)
        }
    }

    /// The clip for `id`, made by `make` the first time.
    func clip(id: String, requested: Bool = true, make: @escaping @Sendable (URL) async throws -> URL) async -> URL? {
        if requested { lastRequest = Date() }
        let name = Self.fileName(id)
        for ext in ["mp4", "mov"] {
            let file = directory.appendingPathComponent(name).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                return file
            }
        }
        if let task = running[id] { return await task.value }
        let target = partial.appendingPathComponent(name)
        let finished = directory.appendingPathComponent(name)
        let task = Task<URL?, Never>(priority: .userInitiated) {
            let started = Date()
            do {
                let made = try await make(target)
                let url = finished.appendingPathExtension(made.pathExtension)
                try? FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: made, to: url)
                LockArtLog.note("Made \(id) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s as \(url.pathExtension)")
                return url
            } catch {
                LockArtLog.note("Couldn't make \(id): \(error)")
                return nil
            }
        }
        running[id] = task
        let url = await task.value
        running[id] = nil
        trim()
        return url
    }

    /// Keeps the folder under 300 MB, newest first.
    private func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        let dated = files.map { file -> (URL, Date, Int) in
            let values = try? file.resourceValues(forKeys: Set(keys))
            return (file, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var total = 0
        for (file, _, size) in dated {
            total += size
            // The newest few stay, since the lock screen may be playing them.
            if total > 300_000_000 { try? FileManager.default.removeItem(at: file) }
        }
    }

    private static func fileName(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }.prefix(120))
    }
}

/// Decides what moves on the lock screen and hands it to the player: the
/// lyric clip of the line being sung, the album's video cover, or a part
/// of the music video.
@MainActor
final class LockScreenArt {
    private let player: MusaPlayer
    private let catalog: TidalCatalog
    private let settings: AppSettings
    private let network: NetworkMonitor

    private var trackID: String?
    private var look: LyricArtwork.Look?
    private var lyric: LyricArtwork.Content?
    private var shownID: String?
    private var lyricTask: Task<Void, Never>?
    /// The line whose intro clip shows, until it gives way to its loop.
    private var intro: (content: LyricArtwork.Content, scene: LyricArtwork.Scene, loopID: String, ends: Double)?
    private var albumCovers: [String: URL?] = [:]
    private var musicVideos: [String: (video: MusicVideo, playlist: URL)?] = [:]
    private var lookups: Set<String> = []
    private var loop: Task<Void, Never>?

    /// Seconds of music video in one clip.
    nonisolated private static let chunkSeconds = 12.0

    /// Whether this iPhone shows 3:4 moving artwork on the lock screen.
    static var isSupported: Bool {
        MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork)
    }

    init(player: MusaPlayer, catalog: TidalCatalog, settings: AppSettings, network: NetworkMonitor) {
        self.player = player
        self.catalog = catalog
        self.settings = settings
        self.network = network
        LockArtLog.note("Moving artwork keys: \(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)")
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            ClipWriter.setH264Refused(false)
        }
    }

    // MARK: - Lyrics

    /// The line being sung, or nil between lines and without synced lyrics.
    /// `upcoming` is the next line's content, made ahead while the screen is on.
    func showLyrics(_ content: LyricArtwork.Content?, upcoming: LyricArtwork.Content?) {
        guard Self.isSupported else {
            player.setLockScreenLyrics(content)
            return
        }
        player.setLockScreenLyrics(nil)
        guard content != lyric else { return }
        lyric = content
        intro = nil
        guard let content, let track = player.current?.track else {
            refresh()
            return
        }
        let scene = LyricArtwork.Scene(look: look ?? .fallback, content: content, title: track.displayTitle, artist: track.artistNames)
        let id = Self.lyricID(track: track.id, scene: scene)
        let next = upcoming.map { LyricArtwork.Scene(look: look ?? .fallback, content: $0, title: track.displayTitle, artist: track.artistNames) }
        lyricTask?.cancel()
        lyricTask = Task { [weak self] in
            // The clip that opens with the previous line giving way to this
            // one, if it's made already. Making it takes a few seconds, and
            // all that time the lock screen would show the old line, so a
            // line without one cuts in as before.
            var ready: String?
            if LyricArtwork.hasIntro(content) {
                let wanted = Self.introID(track: track.id, scene: scene)
                if await LockArtStore.shared.has(wanted) { ready = wanted }
            }
            let introID = ready
            let shown = introID ?? id
            let preview = await Task.detached(priority: .userInitiated) {
                introID == nil ? LyricArtwork.preview(scene) : LyricArtwork.introPreview(scene)
            }.value
            guard let self, !Task.isCancelled, self.lyric == content else { return }
            let artwork = Self.makeArtwork(id: shown, preview: preview) {
                await LockArtStore.shared.clip(id: shown) { target in
                    if introID == nil {
                        return try await Self.makeLyricClip(scene, at: target)
                    }
                    return try await Self.makeIntroClip(scene, at: target)
                }
            }
            self.shownID = shown
            self.player.setTallArtwork(artwork, trackID: track.id)
            if introID != nil {
                self.intro = (content, scene, id, content.lineStart + LyricArtwork.introSeconds(content))
            }
            // While the screen is on, the next line's clip is made ahead.
            if let next, await LockArtStore.shared.screenRecentlyOn {
                if LyricArtwork.hasIntro(next.content) {
                    _ = await LockArtStore.shared.clip(id: Self.introID(track: track.id, scene: next), requested: false) { target in
                        try await Self.makeIntroClip(next, at: target)
                    }
                } else {
                    _ = await LockArtStore.shared.clip(id: Self.lyricID(track: track.id, scene: next), requested: false) { target in
                        try await Self.makeLyricClip(next, at: target)
                    }
                }
            }
        }
    }

    /// An intro clip plays once and would start over if left looping, so
    /// near its end, or when playback stops partway through the line, the
    /// line's looping clip takes over. Both show the same line.
    private func endIntroIfDue() {
        guard let intro, lyric == intro.content, let track = player.current?.track else {
            self.intro = nil
            return
        }
        let elapsed = player.elapsed
        let content = intro.content
        let transitionDone = elapsed > content.lineStart + content.transitionSeconds + 0.5
        let due = elapsed > intro.ends - 1.5 || elapsed < content.lineStart - 1 || (!player.isPlaying && transitionDone)
        guard due else { return }
        self.intro = nil
        let scene = intro.scene
        let id = intro.loopID
        lyricTask?.cancel()
        lyricTask = Task { [weak self] in
            let preview = await Task.detached(priority: .userInitiated) { LyricArtwork.preview(scene) }.value
            guard let self, !Task.isCancelled, self.lyric == content else { return }
            let artwork = Self.makeArtwork(id: id, preview: preview) {
                await LockArtStore.shared.clip(id: id) { target in try await Self.makeLyricClip(scene, at: target) }
            }
            self.shownID = id
            self.player.setTallArtwork(artwork, trackID: track.id)
            LockArtLog.note("Intro of \(id) gave way to its loop")
        }
    }

    private static func lyricID(track: String, scene: LyricArtwork.Scene) -> String {
        var hasher = Hasher()
        hasher.combine(scene.content.current)
        hasher.combine(scene.content.previous)
        hasher.combine(scene.content.next)
        hasher.combine(scene.content.textScale)
        hasher.combine(scene.look.color.description)
        let key = String(UInt(bitPattern: hasher.finalize()), radix: 36)
        // Hasher is seeded per launch, so the start time and style keep ids apart too.
        return "lyric-\(track)-\(scene.content.style.rawValue)-\(Int(scene.content.lineStart * 10))-\(key)"
    }

    private static func introID(track: String, scene: LyricArtwork.Scene) -> String {
        let content = scene.content
        let end = content.lineEnd.map { Int($0 * 10) } ?? -1
        return "\(lyricID(track: track, scene: scene))-in-\(content.transition.rawValue)-\(Int(content.transitionSeconds * 100))-\(end)"
    }

    nonisolated private static func makeLyricClip(_ scene: LyricArtwork.Scene, at target: URL) async throws -> URL {
        let prepared = LyricArtwork.prepare(scene, canvas: CGRect(origin: .zero, size: LyricArtwork.clipSize), tall: true)
        let style = scene.content.style
        let fps = style.framesPerSecond
        let frames = Int((style.loopSeconds * Double(fps)).rounded())
        let start = scene.content.lineStart
        return try await ClipWriter.write(to: target, size: LyricArtwork.clipSize, fps: fps) { frame, context in
            guard frame < frames else { return false }
            LyricArtwork.drawFrame(prepared, time: start + Double(frame) / Double(fps), context)
            return true
        }.url
    }

    /// A clip that opens with the previous line giving way to this one, at
    /// `LyricArtwork.transitionFPS`, and goes on at the style's own rate
    /// to the end of the line. It plays once.
    nonisolated static func makeIntroClip(_ scene: LyricArtwork.Scene, at target: URL) async throws -> URL {
        let canvas = CGRect(origin: .zero, size: LyricArtwork.clipSize)
        let content = scene.content
        let to = LyricArtwork.prepare(scene, canvas: canvas, tall: true)
        var oldScene = scene
        oldScene.content = LyricArtwork.outgoing(content) ?? content
        let from = LyricArtwork.prepare(oldScene, canvas: canvas, tall: true)
        let plan = LyricIntroPlan(content)
        let start = content.lineStart
        return try await ClipWriter.write(
            to: target, size: LyricArtwork.clipSize, fps: max(plan.fps, LyricArtwork.transitionFPS),
            frameTime: { CMTime(value: CMTimeValue((plan.seconds(at: $0) * 600).rounded()), timescale: 600) }
        ) { frame, context in
            guard frame < plan.frames else { return false }
            let time = start + plan.seconds(at: frame)
            if frame < plan.transitionFrames {
                LyricArtwork.drawTransition(
                    from: from, to: to, progress: Double(frame) / Double(plan.transitionFrames), time: time, context
                )
            } else {
                LyricArtwork.drawFrame(to, time: time, context)
            }
            return true
        }.url
    }

    // MARK: - Track changes and moving covers

    private func tick() {
        let track = player.current?.track
        if track?.id != trackID {
            trackID = track?.id
            look = nil
            lyric = nil
            intro = nil
            shownID = nil
            lyricTask?.cancel()
            player.setTallArtwork(nil, trackID: nil)
            if let track { loadLook(for: track) }
        }
        if lyric == nil { refresh() } else { endIntroIfDue() }
    }

    private func loadLook(for track: Track) {
        guard let url = track.coverURL(width: 640) else { return }
        let id = track.id
        Task { [weak self] in
            guard let cover = await ImageStore.shared.image(for: url) else { return }
            let look = await Task.detached(priority: .utility) { LyricArtwork.look(from: cover) }.value
            guard let self, self.trackID == id else { return }
            self.look = look
            // A line that showed before the colours were ready gets them now.
            if let content = self.lyric {
                self.lyric = nil
                self.showLyrics(content, upcoming: nil)
            } else {
                self.shownID = nil
                self.refresh()
            }
        }
    }

    /// Shows the moving cover or music video when no lyric clip shows.
    private func refresh() {
        guard Self.isSupported, lyric == nil, let track = player.current?.track else { return }
        let motion = settings.lockScreenMotion
        guard motion != .off else {
            if shownID != nil {
                shownID = nil
                player.setTallArtwork(nil, trackID: nil)
            }
            return
        }

        if motion == .musicVideos, network.kind == .wifi, !network.isExpensive {
            if let found = musicVideos[track.id] {
                if let found {
                    showMusicVideo(found.video, playlist: found.playlist, track: track)
                    return
                }
            } else {
                lookUpMusicVideo(for: track)
            }
        }

        guard let albumID = track.album?.id else { return }
        if let cover = albumCovers[albumID] {
            guard let cover else {
                if shownID != nil, shownID?.hasPrefix("mv-") == false {
                    shownID = nil
                    player.setTallArtwork(nil, trackID: nil)
                }
                return
            }
            let id = "cover-\(albumID)"
            guard shownID != id else { return }
            shownID = id
            let preview = look?.cover.map(Self.tallPreview)
            let artwork = Self.makeArtwork(id: id, preview: preview) {
                await LockArtStore.shared.clip(id: id) { target in
                    let (data, _) = try await URLSession.shared.data(from: cover)
                    let source = target.appendingPathExtension("source.mp4")
                    try data.write(to: source)
                    defer { try? FileManager.default.removeItem(at: source) }
                    return try await VideoClips.cropToTall(source, to: target)
                }
            }
            player.setTallArtwork(artwork, trackID: track.id)
        } else {
            lookUpAlbumCover(albumID)
        }
    }

    private func showMusicVideo(_ video: MusicVideo, playlist: URL, track: Track) {
        // Music videos often start with an intro the track doesn't have.
        let intro = min(max(video.duration - track.duration, 0), 45)
        let position = player.elapsed + intro
        let chunk = Int(position / Self.chunkSeconds)
        let id = "mv-\(video.id)-\(chunk)"
        guard shownID != id else { return }
        shownID = id
        let preview = look?.cover.map(Self.tallPreview)
        let artwork = Self.makeArtwork(id: id, preview: preview) {
            await Self.musicVideoChunk(video, chunk, playlist: playlist, requested: true)
        }
        player.setTallArtwork(artwork, trackID: track.id)
        // While the screen is on, the next chunk is made before it's needed.
        Task {
            guard await LockArtStore.shared.screenRecentlyOn else { return }
            _ = await Self.musicVideoChunk(video, chunk + 1, playlist: playlist, requested: false)
        }
    }

    nonisolated private static func musicVideoChunk(_ video: MusicVideo, _ chunk: Int, playlist: URL, requested: Bool) async -> URL? {
        let start = Double(chunk) * chunkSeconds
        guard start < video.duration else { return nil }
        return await LockArtStore.shared.clip(id: "mv-\(video.id)-\(chunk)", requested: requested) { target in
            try await VideoClips.musicVideoClip(playlist: playlist, start: start, seconds: chunkSeconds, to: target)
        }
    }

    private func lookUpAlbumCover(_ albumID: String) {
        let key = "album-\(albumID)"
        guard !lookups.contains(key) else { return }
        lookups.insert(key)
        Task { [weak self] in
            let url = try? await self?.catalog.albumVideoCover(albumID: albumID)
            guard let self else { return }
            self.lookups.remove(key)
            self.albumCovers.updateValue(url, forKey: albumID)
            if let url { LockArtLog.note("Album \(albumID) has a video cover: \(url.lastPathComponent)") }
            self.refresh()
        }
    }

    private func lookUpMusicVideo(for track: Track) {
        let key = "video-\(track.id)"
        guard !lookups.contains(key) else { return }
        lookups.insert(key)
        Task { [weak self] in
            guard let self else { return }
            var found: (video: MusicVideo, playlist: URL)?
            do {
                if let video = try await self.catalog.musicVideo(for: track) {
                    found = (video, try await self.catalog.musicVideoPlaylist(videoID: video.id))
                    LockArtLog.note("Music video for \(track.title): \(video.id)")
                }
            } catch {
                LockArtLog.note("No music video for \(track.title): \(error)")
            }
            self.lookups.remove(key)
            self.musicVideos.updateValue(found, forKey: track.id)
            self.refresh()
        }
    }

    // MARK: - Artwork objects

    /// The cover filling a 3:4 frame, shown while a clip loads.
    nonisolated private static func tallPreview(_ cover: UIImage) -> UIImage {
        let size = CGSize(width: 810, height: 1080)
        return LyricArtwork.image(size: size) { _ in
            let side = size.height
            cover.draw(in: CGRect(x: (size.width - side) / 2, y: 0, width: side, height: side))
        }
    }

    /// Built outside the main actor, because the system calls the handlers
    /// on its own queues, and a closure made on the main actor would stop
    /// the app there.
    nonisolated private static func makeArtwork(
        id: String, preview: UIImage?, video: @escaping @Sendable () async -> URL?
    ) -> MPMediaItemAnimatedArtwork {
        let still = UncheckedImage(image: preview)
        return MPMediaItemAnimatedArtwork(
            artworkID: id,
            previewImageRequestHandler: { _ in still.image },
            videoAssetFileURLRequestHandler: { _ in
                let url = await video()
                LockArtLog.note("Lock screen asked for \(id): \(url == nil ? "none" : "ready")")
                return url
            }
        )
    }

    private struct UncheckedImage: @unchecked Sendable {
        let image: UIImage?
    }
}

/// When each frame of an intro clip comes. Times are whole 600ths of
/// a second, which every frame rate used here divides evenly.
struct LyricIntroPlan: Sendable {
    let transitionFrames: Int
    let fps: Int
    let transitionEnd: Double
    let length: Double
    let frames: Int

    init(_ content: LyricArtwork.Content) {
        transitionFrames = LyricArtwork.introFrames(content)
        fps = content.style.framesPerSecond
        transitionEnd = Double(transitionFrames) / Double(LyricArtwork.transitionFPS)
        length = LyricArtwork.introSeconds(content)
        frames = transitionFrames + max(Int(((length - transitionEnd) * Double(fps)).rounded(.up)), 1)
    }

    /// Seconds into the clip of `frame`. Past the last frame, where the clip ends.
    func seconds(at frame: Int) -> Double {
        if frame < transitionFrames { return Double(frame) / Double(LyricArtwork.transitionFPS) }
        if frame >= frames { return length }
        return transitionEnd + Double(frame - transitionFrames) / Double(fps)
    }
}
