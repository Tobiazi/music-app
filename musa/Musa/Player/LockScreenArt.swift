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
        case .off: "Still"
        case .albumCovers: "Album's moving cover"
        case .musicVideos: "Music video"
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

    /// True when the lock screen asked for a clip or a still in the last
    /// 40 seconds, which means the screen is probably on. Timeline clips
    /// change only every 15 seconds, so asks come seldom.
    var screenRecentlyOn: Bool { Date().timeIntervalSince(lastRequest) < 40 }

    /// The lock screen asked for something, so its screen is on.
    func noteRequest() { lastRequest = Date() }

    /// Starts of file names that trimming leaves alone, such as the clips
    /// of the song playing, which are made ahead and needed later.
    private var pinned: [String] = []

    func pin(_ prefixes: [String]) { pinned = prefixes.map(Self.fileName) }

    /// Starts of file names kept whatever the limit: the downloaded songs'
    /// clips. Saved, so trimming after a restart keeps them too.
    private var kept: [String] = UserDefaults.standard.stringArray(forKey: "lockScreen.keptClips") ?? []

    func keep(_ prefixes: [String]) {
        kept = prefixes.map(Self.fileName)
        UserDefaults.standard.set(kept, forKey: "lockScreen.keptClips")
    }

    /// Whether the clip for `id` is made and waiting.
    func has(_ id: String) -> Bool { existing(id) != nil }

    /// The made clip for `id`, if there is one.
    func existing(_ id: String) -> URL? {
        let name = Self.fileName(id)
        return ["mp4", "mov"].lazy
            .map { self.directory.appendingPathComponent(name).appendingPathExtension($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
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

    /// How much made clips may take, set in Settings.
    static let limitKey = "lockScreen.cacheMB"
    static var limit: Int {
        let megabytes = UserDefaults.standard.integer(forKey: limitKey)
        return (megabytes > 0 ? megabytes : 1000) * 1_000_000
    }

    struct StoredFile: Equatable {
        var name: String
        var date: Date
        var size: Int
    }

    /// Joined clips are cut for one moment of one play, so only the newest
    /// two stay, and they don't push out the parts they were made from.
    /// The other clips stay, newest first, up to `limit`. The playing and
    /// next songs' parts always stay.
    static func toRemove(_ files: [StoredFile], limit: Int, pinned: [String]) -> [String] {
        var removed: [String] = []
        var total = 0
        var joined = 0
        for file in files.sorted(by: { $0.date > $1.date }) {
            if file.name.contains("-to-") {
                joined += 1
                if joined > 2 { removed.append(file.name) }
                continue
            }
            if pinned.contains(where: { file.name.hasPrefix($0) }) { continue }
            total += file.size
            if total > limit { removed.append(file.name) }
        }
        return removed
    }

    private func files() -> [StoredFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.map { file in
            let values = try? file.resourceValues(forKeys: Set(keys))
            return StoredFile(name: file.lastPathComponent, date: values?.contentModificationDate ?? .distantPast, size: values?.fileSize ?? 0)
        }
    }

    private func trim() {
        for name in Self.toRemove(files(), limit: Self.limit, pinned: pinned + kept) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// How much the made clips take now, and how many songs' worth.
    func usage() -> (bytes: Int, songs: Int) {
        let stored = files()
        let songs = Set(stored.compactMap { $0.name.hasPrefix("tl-") ? $0.name.split(separator: "-").dropFirst().first : nil })
        return (stored.reduce(0) { $0 + $1.size }, songs.count)
    }

    /// Removes every made clip, for Settings.
    func removeAll() {
        for file in files() where !running.keys.contains(where: { Self.fileName($0) == (file.name as NSString).deletingPathExtension }) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file.name))
        }
    }

    /// Trims at once, after the limit was lowered.
    func trimNow() { trim() }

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
    private var lineEngine: LineEngine?
    private var timeline: LyricTimeline?
    private var timelineOptions = ClipOptions(size: LyricArtwork.clipSize, codec: .automatic)
    private var timelineHasLook = false
    /// The timeline clip on show: the song time it starts at, when that
    /// was due to play, and the song time it ends at.
    private var clipClock: (start: Double, startedAt: Date, end: Double)?
    private var readyChunks: Set<String> = []
    private var aheadTask: Task<Void, Never>?
    private var catchUpTask: Task<Void, Never>?
    /// Seconds ahead that a catch-up copy starts, enough to cut it and
    /// draw its still. Grows when a copy comes too late.
    private var catchUpLead = 1.2
    private var lastDiagnostics: LockScreenDiagnostics?
    private var diagnosticsTrackID: String?
    private var testUntil: Date?
    private var albumCovers: [String: URL?] = [:]
    private var musicVideos: [String: (video: MusicVideo, playlist: URL)?] = [:]
    private var lookups: Set<String> = []
    private var loop: Task<Void, Never>?
    private let status = LockArtStatus.shared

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
        guard !isTesting else { return }
        if timeline != nil { stopTimeline() }
        showLine(content, upcoming: upcoming)
    }

    /// Which way the line on show was put on the lock screen.
    private enum LineEngine: Equatable {
        case stills(StillAnimation)
        case clips
    }

    private func showLine(_ content: LyricArtwork.Content?, upcoming: LyricArtwork.Content?) {
        if content != nil { noteDiagnostics() }
        // Phones without moving artwork get still pictures, with a few
        // in-between pictures sent quickly so iOS blends the change.
        let engine: LineEngine = Self.isSupported ? .clips : .stills(.burst)
        guard content != lyric || engine != lineEngine else { return }
        lineEngine = engine
        lyric = content
        intro = nil

        if case .stills(let animation) = engine {
            // A still shows only without moving artwork over it.
            lyricTask?.cancel()
            if content != nil, shownID != nil {
                shownID = nil
                player.setTallArtwork(nil, trackID: nil)
            }
            player.setLockScreenLyrics(content, animation: animation)
            if content != nil { status.showing = "Still pictures: this iPhone has no moving artwork" }
            if content == nil { refresh() }
            return
        }

        player.setLockScreenLyrics(nil)
        guard let content, let track = player.current?.track else {
            refresh()
            return
        }
        let scene = LyricArtwork.Scene(look: look ?? .fallback, content: content, title: track.displayTitle, artist: track.artistNames)
        let options = clipOptions
        let id = Self.lyricID(track: track.id, scene: scene, options: options)
        let next = upcoming.map { LyricArtwork.Scene(look: look ?? .fallback, content: $0, title: track.displayTitle, artist: track.artistNames) }
        lyricTask?.cancel()
        lyricTask = Task { [weak self] in
            // The clip that opens with the previous line giving way to this
            // one, if it's made already. Making it takes a few seconds, and
            // all that time the lock screen would show the old line, so a
            // line without one cuts in as before.
            var ready: String?
            if LyricArtwork.hasIntro(content) {
                let wanted = Self.introID(track: track.id, scene: scene, options: options)
                if await LockArtStore.shared.has(wanted) { ready = wanted }
            }
            let introID = ready
            let shown = introID ?? id
            let make: @Sendable (URL) async throws -> URL = { target in
                if introID == nil {
                    return try await Self.makeLyricClip(scene, options: options, at: target)
                }
                return try await Self.makeIntroClip(scene, options: options, at: target)
            }
            let preview = await Task.detached(priority: .userInitiated) {
                introID == nil ? LyricArtwork.preview(scene) : LyricArtwork.introPreview(scene)
            }.value
            guard let self, !Task.isCancelled, self.lyric == content else { return }

            // A quick clip of the line standing still, so the lock screen
            // has a clip at once, then the real one when it's made.
            if !(await LockArtStore.shared.has(shown)) {
                let quickID = "\(id)-quick"
                self.hand(id: quickID, preview: preview, trackID: track.id) { target in
                    try await Self.makeStillClip(preview, options: options, at: target)
                }
                _ = await LockArtStore.shared.clip(id: shown, requested: false, make: make)
                guard !Task.isCancelled, self.lyric == content else { return }
                LockArtLog.note("Quick clip of \(id) gives way to the real one")
            }
            self.hand(id: shown, preview: preview, trackID: track.id, make: make)
            if introID != nil {
                self.intro = (content, scene, id, content.lineStart + LyricArtwork.introSeconds(content))
            }
            // While the screen is on, the next line's clip is made ahead.
            if let next, await LockArtStore.shared.screenRecentlyOn {
                if LyricArtwork.hasIntro(next.content) {
                    _ = await LockArtStore.shared.clip(id: Self.introID(track: track.id, scene: next, options: options), requested: false) { target in
                        try await Self.makeIntroClip(next, options: options, at: target)
                    }
                } else {
                    _ = await LockArtStore.shared.clip(id: Self.lyricID(track: track.id, scene: next, options: options), requested: false) { target in
                        try await Self.makeLyricClip(next, options: options, at: target)
                    }
                }
            }
        }
    }

    /// Hands the lock screen a clip with this id, made by `make` when asked.
    private func hand(id: String, preview: UIImage?, trackID: String, make: @escaping @Sendable (URL) async throws -> URL) {
        let artwork = Self.makeArtwork(id: id, preview: preview) {
            await LockArtStore.shared.clip(id: id, make: make)
        }
        shownID = id
        player.setTallArtwork(artwork, trackID: trackID)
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
        let options = clipOptions
        lyricTask?.cancel()
        lyricTask = Task { [weak self] in
            let preview = await Task.detached(priority: .userInitiated) { LyricArtwork.preview(scene) }.value
            guard let self, !Task.isCancelled, self.lyric == content else { return }
            self.hand(id: id, preview: preview, trackID: track.id) { target in
                try await Self.makeLyricClip(scene, options: options, at: target)
            }
            LockArtLog.note("Intro of \(id) gave way to its loop")
        }
    }

    // MARK: - Song timeline

    /// Shows the lyrics as clips made ahead in parts of
    /// `LyricTimeline.chunkSeconds`. The lock screen stands still for a
    /// moment each time it gets a new clip, so the parts are joined into
    /// one clip for as much of the song as is made, cut to start where the
    /// song will be once the lock screen has loaded it. Joining and cutting
    /// copy the frames without encoding them again, so it's quick and works
    /// with the phone locked. Until a clip is on, the line's own clip shows.
    func showTimeline(_ timeline: LyricTimeline, elapsed: Double, isPlaying: Bool) {
        guard !isTesting else { return }
        guard Self.isSupported else {
            let index = timeline.index(at: elapsed + timeline.lead)
            showLyrics(index == nil ? nil : timeline.content(index), upcoming: timeline.upcoming(after: index))
            return
        }
        noteDiagnostics()
        let options = clipOptions
        if timeline != self.timeline || options != timelineOptions || (look != nil) != timelineHasLook {
            stopTimeline()
            self.timeline = timeline
            timelineOptions = options
            timelineHasLook = look != nil
            status.partsTotal = timeline.chunkCount
            status.partsMade = 0
            status.showing = "Line by line, until the song's clip is cut"
            renderAhead(from: Int(max(elapsed, 0) / LyricTimeline.chunkSeconds))
        }

        // The clip on show keeps time with the song while it plays.
        if let clock = clipClock {
            let expected = clock.start + Date().timeIntervalSince(clock.startedAt)
            if !isPlaying || abs(expected - elapsed) > 1.5 || elapsed > clock.end - 0.2 {
                let why = !isPlaying ? "paused" : elapsed > clock.end - 0.2 ? "ended" : "seek"
                LockArtLog.note("Timeline clip out of step (\(why)), lines show alone")
                clipClock = nil
                status.showing = "Line by line, until the next clip is cut (\(why))"
            } else {
                // The next clip is cut in time to take over as this one ends.
                if elapsed > clock.end - (catchUpLead + loadLead + 1.5), catchUpTask == nil, clock.end < timeline.duration - 1 {
                    catchUp(timeline)
                }
                return
            }
        }

        // No clip on: the line on its own, until one is cut.
        let index = timeline.index(at: elapsed + timeline.lead)
        showLine(timeline.content(index), upcoming: timeline.upcoming(after: index))
        if isPlaying, catchUpTask == nil { catchUp(timeline) }
    }

    /// Seconds from handing over a clip until it plays: what the lock
    /// screen took lately to ask for and get the clip, and the extra delay
    /// from Settings.
    private var loadLead: Double {
        Self.loadTimes.typical + settings.lockScreenDelay
    }

    /// Joins the made parts from a moment from now into one clip, waits for
    /// that moment and hands it over.
    private func catchUp(_ timeline: LyricTimeline) {
        let load = loadLead
        let start = player.elapsed + catchUpLead + load
        let first = Int(max(start, 0) / LyricTimeline.chunkSeconds)
        let offset = start - Double(first) * LyricTimeline.chunkSeconds
        guard offset >= 0, let track = player.current?.track, track.id == timeline.trackID else { return }

        // As many made parts in a row as there are, up to a minute.
        var wanted: [Int] = []
        // A minute at most: Motion JPEG parts are large.
        let most = 4
        var chunk = first
        while chunk < timeline.chunkCount, wanted.count < most, readyChunks.contains(chunkID(chunk)) {
            wanted.append(chunk)
            chunk += 1
        }
        guard !wanted.isEmpty, timeline.span(of: wanted[wanted.count - 1]).upperBound - start > 3 else { return }
        let wantedIDs = wanted.map { chunkID($0) }
        let look = self.look ?? .fallback
        let title = track.displayTitle, artist = track.artistNames
        catchUpTask = Task { [weak self] in
            defer { if let self, self.timeline == timeline { self.catchUpTask = nil } }
            let begun = Date()
            // Parts in one format only, since joining doesn't encode again.
            var urls: [URL] = []
            for id in wantedIDs {
                guard let url = await LockArtStore.shared.existing(id) else { break }
                if let format = urls.first?.pathExtension, url.pathExtension != format { break }
                urls.append(url)
            }
            let parts = Array(wanted.prefix(urls.count))
            guard let last = parts.last else { return }
            let end = timeline.span(of: last).upperBound
            guard end - start > 3 else { return }
            let sources: [(url: URL, from: Double, to: Double)] = parts.enumerated().map { index, part in
                // Each part to where the next begins; the last with its extra seconds.
                (urls[index], part == first ? offset : 0, part == last ? 100_000 : LyricTimeline.chunkSeconds)
            }
            let id = "\(wantedIDs[0])-to-\(last)-from-\(Int(offset * 10))"
            let make: @Sendable (URL) async throws -> URL = { file in try await ClipWriter.join(sources, to: file) }
            async let still = Task.detached(priority: .userInitiated) {
                LyricTimelinePainter(timeline: timeline, look: look, title: title, artist: artist, size: LyricArtwork.clipSize)
                    .image(at: start, size: CGSize(width: 810, height: 1080))
            }.value
            let made = await LockArtStore.shared.clip(id: id, requested: false, make: make)
            let preview = await still
            guard let self, !Task.isCancelled, self.timeline == timeline, made != nil, self.player.isPlaying else { return }
            // Hands it over `load` seconds before the song reaches its start.
            let wait = start - load - self.player.elapsed
            guard wait > -0.3 else {
                // Gives itself more time on the next try.
                self.catchUpLead = min(self.catchUpLead + 0.6, 4)
                LockArtLog.note("Timeline clip from \(String(format: "%.1f", start)) s was ready \(String(format: "%.2f", -wait)) s late, trying again")
                return
            }
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, self.timeline == timeline, self.player.isPlaying,
                  let current = self.player.current?.track, current.id == timeline.trackID else { return }
            let late = self.player.elapsed + load - start
            self.lyricTask?.cancel()
            self.lyric = nil
            self.intro = nil
            self.lineEngine = nil
            self.clipClock = (start, Date().addingTimeInterval(load - late), end)
            self.hand(id: id, preview: preview, trackID: current.id, make: make)
            self.status.showing = "One clip of \(parts.count * 15) s, \(LockArtStatus.time(start)) to \(LockArtStatus.time(end))"
            self.status.loadSeconds = load
            LockArtLog.note("Timeline clip \(String(format: "%.1f", start))–\(String(format: "%.1f", end)) s handed over (\(parts.count) parts, made in \(String(format: "%.1f", Date().timeIntervalSince(begun) - max(wait, 0))) s, expecting it to play in \(String(format: "%.1f", load)) s)")
        }
    }

    private func stopTimeline() {
        timeline = nil
        clipClock = nil
        aheadTask?.cancel()
        aheadTask = nil
        catchUpTask?.cancel()
        catchUpTask = nil
        readyChunks.removeAll()
        status.making = nil
    }

    private func chunkID(_ chunk: Int) -> String {
        guard let timeline else { return "" }
        return Self.chunkID(timeline, chunk, hasLook: timelineHasLook, options: timelineOptions)
    }

    nonisolated static func chunkID(_ timeline: LyricTimeline, _ chunk: Int, hasLook: Bool, options: ClipOptions) -> String {
        "\(timelinePrefix(timeline))-\(chunk)-\(hasLook ? "c" : "f")-\(options.tag)"
    }

    nonisolated static func timelinePrefix(_ timeline: LyricTimeline) -> String { "tl-\(timeline.key)" }

    /// Makes the timeline's clips in order from `first`, two at a time
    /// while Musa is in front, one at a time while only the lock screen is
    /// on. iOS gives the H.264 encoder to apps in the background only
    /// sometimes, so the more is made while Musa is open, the better. Clips
    /// made earlier are found at once. Then the next song's are made.
    private func renderAhead(from first: Int) {
        guard let timeline, let track = player.current?.track else { return }
        let look = self.look ?? .fallback
        let title = track.displayTitle, artist = track.artistNames
        let options = timelineOptions
        let hasLook = timelineHasLook
        let count = timeline.chunkCount
        let order = Array(min(first, count)..<count) + Array(0..<min(first, count))
        let pins = [Self.timelinePrefix(timeline)] + (upcoming.map { [Self.timelinePrefix($0.timeline)] } ?? [])
        aheadTask = Task { [weak self] in
            await LockArtStore.shared.pin(pins)
            let started = Date()
            var index = 0
            while index < order.count {
                guard let self, !Task.isCancelled, self.timeline == timeline else { return }
                let active = UIApplication.shared.applicationState == .active
                if !active, !(await LockArtStore.shared.screenRecentlyOn) {
                    self.status.making = "Waiting: Musa is in the background with the screen off"
                    try? await Task.sleep(for: .seconds(3))
                    continue
                }
                let batch = Array(order[index..<min(index + (active ? 2 : 1), order.count)])
                index += batch.count
                self.status.making = "Lyric clips of this song, \(index) of \(order.count)"
                await withTaskGroup(of: (String, Bool).self) { group in
                    for chunk in batch {
                        let id = Self.chunkID(timeline, chunk, hasLook: hasLook, options: options)
                        group.addTask {
                            let url = await LockArtStore.shared.clip(id: id, requested: false) { target in
                                try await LyricTimeline.makeClip(timeline, chunk: chunk, look: look, title: title, artist: artist,
                                                                 size: options.size, codec: options.codec, at: target)
                            }
                            return (id, url != nil)
                        }
                    }
                    for await (id, made) in group where made {
                        if self.timeline == timeline {
                            self.readyChunks.insert(id)
                            self.status.partsMade = self.readyChunks.count
                        }
                    }
                }
            }
            self?.status.making = nil
            LockArtLog.note("Timeline of \(title): \(order.count) clips ready in \(String(format: "%.0f", Date().timeIntervalSince(started))) s")
            self?.renderUpcoming()
        }
    }

    /// The next song's timeline, to make its clips while Musa is open.
    private var upcoming: (timeline: LyricTimeline, track: Track)?

    /// Set by the lyrics with the next song in the queue and its lyrics.
    func prepareUpcoming(_ timeline: LyricTimeline?, track: Track?) {
        guard let timeline, let track else {
            upcoming = nil
            return
        }
        guard upcoming?.timeline != timeline else { return }
        upcoming = (timeline, track)
        if let current = self.timeline {
            Task { await LockArtStore.shared.pin([Self.timelinePrefix(current), Self.timelinePrefix(timeline)]) }
        }
    }

    /// Makes the next song's clips with its own colours, only while Musa is
    /// in front, after the playing song's are done.
    private func renderUpcoming() {
        guard let upcoming, UIApplication.shared.applicationState == .active,
              let url = upcoming.track.coverURL(width: 640) else { return }
        let options = timelineOptions
        let (timeline, track) = upcoming
        aheadTask = Task { [weak self] in
            guard let cover = await ImageStore.shared.image(for: url) else { return }
            let look = await Task.detached(priority: .utility) { LyricArtwork.look(from: cover) }.value
            let started = Date()
            var made = 0
            for chunk in 0..<timeline.chunkCount {
                guard let self else { return }
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active, self.upcoming?.timeline == timeline else {
                    if self.status.making?.hasPrefix("Lyric clips of the next") == true { self.status.making = nil }
                    return
                }
                let id = Self.chunkID(timeline, chunk, hasLook: true, options: options)
                self.status.making = "Lyric clips of the next song, \(chunk + 1) of \(timeline.chunkCount)"
                let url = await LockArtStore.shared.clip(id: id, requested: false) { target in
                    try await LyricTimeline.makeClip(timeline, chunk: chunk, look: look, title: track.displayTitle,
                                                     artist: track.artistNames, size: options.size, codec: options.codec, at: target)
                }
                if url != nil { made += 1 }
            }
            self?.status.making = nil
            LockArtLog.note("Next song \(track.displayTitle): \(made) clips made ahead in \(String(format: "%.0f", Date().timeIntervalSince(started))) s")
        }
    }

    // MARK: - Clips

    /// The size and format of lyric clips, from Settings.
    struct ClipOptions: Equatable, Sendable {
        var size: CGSize
        var codec: LockScreenCodec

        var tag: String { "\(Int(size.width))-\(codec.rawValue)" }
    }

    /// 720 by 960, quick to make, in H.264 or Motion JPEG when iOS won't
    /// encode H.264 in the background.
    nonisolated static let standardOptions = ClipOptions(size: CGSize(width: 720, height: 960), codec: .automatic)

    private var clipOptions: ClipOptions { Self.standardOptions }

    private static func lyricID(track: String, scene: LyricArtwork.Scene, options: ClipOptions) -> String {
        var hasher = Hasher()
        hasher.combine(scene.content.current)
        hasher.combine(scene.content.previous)
        hasher.combine(scene.content.next)
        hasher.combine(scene.content.textScale)
        hasher.combine(scene.look.color.description)
        let key = String(UInt(bitPattern: hasher.finalize()), radix: 36)
        // Hasher is seeded per launch, so the start time and style keep ids apart too.
        return "lyric-\(track)-\(scene.content.style.rawValue)-\(Int(scene.content.lineStart * 10))-\(key)-\(options.tag)"
    }

    private static func introID(track: String, scene: LyricArtwork.Scene, options: ClipOptions) -> String {
        let content = scene.content
        let end = content.lineEnd.map { Int($0 * 10) } ?? -1
        return "\(lyricID(track: track, scene: scene, options: options))-in-\(content.transition.rawValue)-\(Int(content.transitionSeconds * 100))-\(end)"
    }

    nonisolated static func makeLyricClip(_ scene: LyricArtwork.Scene, options: ClipOptions, at target: URL) async throws -> URL {
        let prepared = LyricArtwork.prepare(scene, canvas: CGRect(origin: .zero, size: options.size), tall: true)
        let style = scene.content.style
        let fps = style.framesPerSecond
        let frames = Int((style.loopSeconds * Double(fps)).rounded())
        let start = scene.content.lineStart
        return try await ClipWriter.write(
            to: target, size: options.size, fps: fps, preferring: options.codec.codec, fallback: options.codec.allowsJPEG
        ) { frame, context in
            guard frame < frames else { return false }
            LyricArtwork.drawFrame(prepared, time: start + Double(frame) / Double(fps), context)
            return true
        }.url
    }

    /// A clip that opens with the previous line giving way to this one, at
    /// `LyricArtwork.transitionFPS`, and goes on at the style's own rate
    /// to the end of the line. It plays once.
    nonisolated static func makeIntroClip(
        _ scene: LyricArtwork.Scene, options: ClipOptions = ClipOptions(size: LyricArtwork.clipSize, codec: .automatic), at target: URL
    ) async throws -> URL {
        let canvas = CGRect(origin: .zero, size: options.size)
        let content = scene.content
        let to = LyricArtwork.prepare(scene, canvas: canvas, tall: true)
        var oldScene = scene
        oldScene.content = LyricArtwork.outgoing(content) ?? content
        let from = LyricArtwork.prepare(oldScene, canvas: canvas, tall: true)
        let plan = LyricIntroPlan(content)
        let start = content.lineStart
        return try await ClipWriter.write(
            to: target, size: options.size, fps: max(plan.fps, LyricArtwork.transitionFPS),
            preferring: options.codec.codec, fallback: options.codec.allowsJPEG,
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

    /// One second of a still picture, which is quick to make.
    nonisolated static func makeStillClip(_ still: UIImage, options: ClipOptions, at target: URL) async throws -> URL {
        let size = CGSize(width: 720, height: 960)
        return try await ClipWriter.write(
            to: target, size: size, fps: 2, preferring: options.codec.codec, fallback: options.codec.allowsJPEG
        ) { frame, _ in
            guard frame < 2 else { return false }
            still.draw(in: CGRect(origin: .zero, size: size))
            return true
        }.url
    }

    // MARK: - Diagnostics and the test clip

    /// Logs the phone settings that stop moving artwork, for each track
    /// and whenever they change.
    private func noteDiagnostics() {
        let now = LockScreenDiagnostics.current
        let track = player.current?.track.id
        guard now != lastDiagnostics || track != diagnosticsTrackID else { return }
        lastDiagnostics = now
        diagnosticsTrackID = track
        LockArtLog.note("Lyrics on the lock screen: \(now.summary)")
        for blocker in now.blockers { LockArtLog.note("Blocks moving artwork: \(blocker)") }
    }

    private var isTesting: Bool {
        guard let testUntil else { return false }
        return testUntil > Date()
    }

    /// Shows a test clip of bright colours for 60 seconds instead of the
    /// lyrics, to see whether the lock screen plays clips at all. Returns
    /// what to do next, for Settings.
    func runAnimationTest() async -> String {
        let diagnostics = LockScreenDiagnostics.current
        LockArtLog.note("Test clip: \(diagnostics.summary)")
        guard Self.isSupported else { return "This iPhone doesn't show moving artwork on the lock screen." }
        guard let track = player.current?.track else { return "Play a track first, then run the test." }
        let id = "test-clip-v1"
        let made = await LockArtStore.shared.clip(id: id, requested: false) { target in
            try await LockScreenTestClip.make(at: target)
        }
        guard made != nil else { return "Musa couldn't make the test clip. The lock screen log says why." }
        lyricTask?.cancel()
        stopTimeline()
        lyric = nil
        intro = nil
        lineEngine = nil
        testUntil = Date().addingTimeInterval(60)
        hand(id: id, preview: LockScreenTestClip.preview(), trackID: track.id) { target in
            try await LockScreenTestClip.make(at: target)
        }
        var text = "Lock the phone now. For 60 seconds the lock screen should show colours changing, a turning bar and a counting number. If it stays grey, the lock screen shows only still pictures. The lock screen log shows when iOS asked for the clip."
        if !diagnostics.blockers.isEmpty {
            text += "\n\nExpect grey: " + diagnostics.blockers.joined(separator: " ")
        }
        return text
    }

    private func endTestIfDue() {
        guard let testUntil, testUntil <= Date() else { return }
        self.testUntil = nil
        shownID = nil
        player.setTallArtwork(nil, trackID: nil)
        LockArtLog.note("Test clip done")
    }

    // MARK: - Track changes and moving covers

    private func tick() {
        if testUntil != nil {
            endTestIfDue()
            if isTesting { return }
        }
        let track = player.current?.track
        if track?.id != trackID {
            trackID = track?.id
            look = nil
            lyric = nil
            intro = nil
            lineEngine = nil
            shownID = nil
            stopTimeline()
            lyricTask?.cancel()
            player.setTallArtwork(nil, trackID: nil)
            status.trackChanged(track?.displayTitle)
            if let track { loadLook(for: track) }
        }
        if lyric == nil, timeline == nil { refresh() } else { endIntroIfDue() }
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
            // A timeline starts over with them on its next update.
            if let content = self.lyric, self.timeline == nil {
                self.lyric = nil
                self.showLyrics(content, upcoming: nil)
            } else if self.timeline == nil {
                self.shownID = nil
                self.refresh()
            }
        }
    }

    /// Shows the moving cover or music video when no lyric clip shows.
    private func refresh() {
        guard Self.isSupported, lyric == nil, timeline == nil, !isTesting, let track = player.current?.track else { return }
        let motion = settings.lockScreenMotion
        status.showing = "The cover"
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
            status.showing = "The album's moving cover"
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
        status.showing = "The music video"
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
        let handed = Date()
        let short = id.count > 44 ? "…" + id.suffix(43) : id
        return MPMediaItemAnimatedArtwork(
            artworkID: id,
            previewImageRequestHandler: { size in
                Task { await LockArtStore.shared.noteRequest() }
                LockArtLog.note("Still of \(short) asked \(Self.seconds(since: handed)) after hand-over, \(Int(size.width))×\(Int(size.height))\(still.image == nil ? ", none" : "")")
                return still.image
            },
            videoAssetFileURLRequestHandler: { _ in
                let asked = Date()
                let url = await video()
                // Only clips that were ready count, not ones made when asked.
                if url != nil, Date().timeIntervalSince(asked) < 0.3 { Self.loadTimes.add(Date().timeIntervalSince(handed)) }
                LockArtLog.note("Clip of \(short) asked \(Self.seconds(since: handed)) after hand-over, answered in \(Self.seconds(since: asked)): \(url.map { $0.pathExtension } ?? "none")")
                return url
            }
        )
    }

    /// How long the lock screen took lately from getting new artwork to
    /// having its clip. It plays the clip about then.
    nonisolated static let loadTimes = LoadTimes()

    final class LoadTimes: @unchecked Sendable {
        private let lock = NSLock()
        private var recent: [Double] = []

        func add(_ seconds: Double) {
            guard seconds.isFinite, seconds >= 0, seconds < 30 else { return }
            lock.lock()
            recent.append(seconds)
            if recent.count > 9 { recent.removeFirst() }
            lock.unlock()
        }

        /// The median of the recent ones and a little more, 1.8 seconds
        /// before there are any, as measured from a screen recording.
        var typical: Double {
            lock.lock()
            defer { lock.unlock() }
            guard !recent.isEmpty else { return 1.8 }
            let sorted = recent.sorted()
            return min(sorted[sorted.count / 2] + 0.3, 5)
        }
    }

    nonisolated private static func seconds(since date: Date) -> String {
        String(format: "%.2f s", Date().timeIntervalSince(date))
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
