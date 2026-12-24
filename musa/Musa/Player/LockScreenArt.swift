import CoreMedia
import Foundation
import MediaPlayer
import UIKit
import notify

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
    /// Which making `running` holds for an id, so an old one ending can't
    /// take a newer one's place out.
    private var runningTokens: [String: UUID] = [:]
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

    /// The clips last handed to the lock screen, which it may be playing
    /// or ask for again. Never removed, or the clip on show would stop.
    private var shown: [String] = []

    func noteShown(_ id: String) {
        shown.append(Self.fileName(id))
        // The lock screen asks again for clips it had, such as after the
        // screen was off, so a few more than the one on show stay.
        if shown.count > 8 { shown.removeFirst(shown.count - 8) }
    }

    /// Starts of file names kept whatever the limit: the downloaded songs'
    /// clips. Saved, so trimming after a restart keeps them too.
    private var kept: [String] = UserDefaults.standard.stringArray(forKey: "lockScreen.keptClips") ?? []

    func keep(_ prefixes: [String]) {
        let names = prefixes.map(Self.fileName)
        // Mostly the same as last time.
        guard names != kept else { return }
        kept = names
        UserDefaults.standard.set(kept, forKey: "lockScreen.keptClips")
    }

    /// Whether the clip for `id` is made and waiting.
    func has(_ id: String) -> Bool { existing(id) != nil }

    /// The ids of `ids` whose clips are made, from one look into the folder.
    /// Not on the actor: with many downloaded songs it takes a while, and
    /// the lock screen would wait for its clip.
    nonisolated func made(of ids: [String]) async -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        // Both endings are four letters, and names have no other dots.
        let names = Set(files.filter { $0.hasSuffix(".mp4") || $0.hasSuffix(".mov") }.map { String($0.dropLast(4)) })
        return Set(ids.filter { names.contains(Self.fileName($0)) })
    }

    /// How often `removeAll` ran, which makes an answer of `made(of:)` old.
    private(set) var removals = 0

    /// The made clip for `id`, if there is one.
    func existing(_ id: String) -> URL? {
        let name = Self.fileName(id)
        return ["mp4", "mov"].lazy
            .map { self.directory.appendingPathComponent(name).appendingPathExtension($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The clip for `id`, made by `make` the first time.
    func clip(id: String, requested: Bool = true, priority: TaskPriority = .medium,
              make: @escaping @Sendable (URL) async throws -> URL) async -> URL? {
        if requested { lastRequest = Date() }
        let name = Self.fileName(id)
        var still: URL?
        for ext in ["mp4", "mov"] {
            let file = directory.appendingPathComponent(name).appendingPathExtension(ext)
            // A cover or video made as Motion JPEG, which stands still, is
            // made again once H.264 works. It's used until then.
            if ext == "mov", id.hasPrefix("cover-") || id.hasPrefix("mv-"), !ClipWriter.h264Refused,
               FileManager.default.fileExists(atPath: file.path) {
                still = file
                continue
            }
            if FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                return file
            }
        }
        if let task = running[id] { return await wait(for: task, id: id) ?? still }
        // Its own name each time: an old try that is cancelled late deletes its file.
        let token = UUID()
        let target = partial.appendingPathComponent("\(name)-\(token.uuidString)")
        let finished = directory.appendingPathComponent(name)
        // Clips made ahead give way to the app's own work, so it stays smooth.
        // The task runs on this actor, and only `make` leaves it.
        let task = Task<URL?, Never>(priority: requested ? .userInitiated : priority) {
            let started = Date()
            let url: URL?
            do {
                let output = try await make(target)
                let final = finished.appendingPathExtension(output.pathExtension)
                try? FileManager.default.removeItem(at: final)
                try FileManager.default.moveItem(at: output, to: final)
                LockArtLog.note("Made \(id) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s as \(final.pathExtension)")
                url = final
            } catch is CancellationError {
                url = nil
            } catch {
                LockArtLog.note("Couldn't make \(id): \(error)")
                url = nil
            }
            if self.runningTokens[id] == token {
                self.running[id] = nil
                self.runningTokens[id] = nil
            }
            self.scheduleTrim()
            return url
        }
        running[id] = task
        runningTokens[id] = token
        return await wait(for: task, id: id) ?? still
    }

    /// Who waits for each clip being made. When the last one stops
    /// waiting, such as after a track change, its making stops too, rather
    /// than running on beside the parts that are wanted now.
    private var waiters: [String: Set<UUID>] = [:]

    private func wait(for task: Task<URL?, Never>, id: String) async -> URL? {
        let me = UUID()
        waiters[id, default: []].insert(me)
        let url = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(id, me, task) }
        }
        waiters[id]?.remove(me)
        if waiters[id]?.isEmpty == true { waiters[id] = nil }
        return url
    }

    private func leave(_ id: String, _ me: UUID, _ task: Task<URL?, Never>) {
        guard waiters[id]?.remove(me) != nil else { return }
        if waiters[id]?.isEmpty ?? true {
            waiters[id] = nil
            // A request that comes while it stops starts a new one.
            if running[id] == task {
                running[id] = nil
                runningTokens[id] = nil
            }
            task.cancel()
        }
    }

    private var trimTask: Task<Void, Never>?

    /// Trims a moment after the last clip was made, not in the way of the
    /// lock screen's request, which waited for it before.
    private func scheduleTrim() {
        trimTask?.cancel()
        trimTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self.trim()
        }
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
    static func toRemove(_ files: [StoredFile], limit: Int, pinned: [String], shown: [String] = []) -> [String] {
        var removed: [String] = []
        var total = 0
        var joined = 0
        for file in files.sorted(by: { $0.date > $1.date }) {
            if shown.contains((file.name as NSString).deletingPathExtension) { continue }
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
        trimTask = nil
        for name in Self.toRemove(files(), limit: Self.limit, pinned: pinned + kept, shown: shown) {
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
    /// The playing and next songs' parts stay: the timeline counts them as
    /// made and wouldn't make them again.
    func removeAll() {
        removals += 1
        for file in files() where !running.keys.contains(where: { Self.fileName($0) == (file.name as NSString).deletingPathExtension })
            && !shown.contains((file.name as NSString).deletingPathExtension)
            && !pinned.contains(where: { file.name.hasPrefix($0) }) {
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
    /// The playing track's colours. Nil until they're worked out.
    private var look: LyricArtwork.Look?
    private var lookFromCover = false
    private var lyric: LyricArtwork.Content?
    private var shownID: String? {
        didSet { Self.latest.set(shownID) }
    }
    private var lyricTask: Task<Void, Never>?
    private var lineEngine: LineEngine?
    private var timeline: LyricTimeline? {
        didSet { partPrefix = timeline.map(Self.timelinePrefix) ?? "" }
    }
    /// The start of the ids of `timeline`'s parts. Kept, as it's asked for
    /// again for every part while the song plays.
    private var partPrefix = ""
    private var timelineOptions = LockScreenArt.standardOptions
    private var timelineHasLook = false
    /// The timeline clip on show: the song time it starts at, when that
    /// was due to play, and the song time it ends at.
    private var clipClock: (start: Double, startedAt: Date, end: Double)?
    /// When the song and the clip on show first differed, if they do.
    private var driftSince: Date?
    private var readyChunks: Set<String> = []
    private var aheadTask: Task<Void, Never>?
    private var catchUpTask: Task<Void, Never>? {
        didSet { if catchUpTask == nil { clipDueAt = nil } }
    }
    /// When the clip being cut is handed over.
    private var clipDueAt: Date?
    /// Seconds before a new clip in which no still is handed over. The lock
    /// screen asks for a still's own clip up to a second later, and one that
    /// came after the new clip would stay on top of it.
    private static let quietBeforeClip = 1.5
    private var clipIsNear: Bool {
        clipDueAt.map { $0.timeIntervalSinceNow < Self.quietBeforeClip } ?? false
    }
    /// After a failed or late catch-up, the next waits this long, doubling
    /// up to 30 s, rather than trying again five times a second.
    private var catchUpRetryAt: Date?
    private var catchUpBackoff = 3.0
    /// True once the playing song's parts are all made, so a new next
    /// song can start being made at once.
    private var currentDone = false
    /// Seconds ahead that a catch-up copy starts, enough to cut it and
    /// draw its still. Grows when a copy comes too late.
    private var catchUpLead = 1.2
    private var lastDiagnostics: LockScreenDiagnostics?
    private var diagnosticsTrackID: String?
    private var albumCovers: [String: URL?] = [:]
    private var musicVideos: [String: (video: MusicVideo, playlist: URL)?] = [:]
    /// When each music video was found. Its address may last only an hour.
    private var videoFoundAt: [String: Date] = [:]
    private var lookups: Set<String> = []
    private var loop: Task<Void, Never>?
    private var notifyTokens: [Int32] = []
    private var lockToken: Int32?
    /// Whether the screen is off, and whether the phone is locked. The lock
    /// screen shows only when it's locked with the screen on.
    private var screenDark = false
    private var locked = false
    private var lockScreenShows: Bool { locked && !screenDark }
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
        // The lock screen pauses a clip while it's hidden, with the screen
        // dark or the phone unlocked, and goes on from there when it shows
        // again, behind the song. So while it's hidden the lines show as
        // stills, which are right whenever it shows, also in Notification
        // Center, and a clip is handed over once it shows.
        watch("com.apple.springboard.hasBlankedScreen") { [weak self] dark in
            guard let self else { return }
            self.screenDark = dark
            if dark {
                // The screen goes dark as the phone locks.
                self.locked = true
            } else if let token = self.lockToken {
                // Not every blank locks, such as a call held to the ear.
                var value: UInt64 = 0
                notify_get_state(token, &value)
                self.locked = value != 0
            }
            self.visibilityChanged()
        }
        lockToken = watch("com.apple.springboard.lockstate") { [weak self] locked in
            self?.locked = locked
            self?.visibilityChanged()
        }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.locked = false
                self?.visibilityChanged()
            }
        }
    }

    /// Calls `changed` with a system state now and each time it changes.
    @discardableResult
    private func watch(_ name: String, _ changed: @escaping @MainActor (Bool) -> Void) -> Int32 {
        var token: Int32 = 0
        let state = { (token: Int32) -> Bool in
            var value: UInt64 = 0
            notify_get_state(token, &value)
            return value != 0
        }
        notify_register_dispatch(name, &token, .main) { token in
            MainActor.assumeIsolated { changed(state(token)) }
        }
        notifyTokens.append(token)
        changed(state(token))
        return token
    }

    private var shownVisibility: Bool?

    private func visibilityChanged() {
        let shows = lockScreenShows
        guard shows != shownVisibility else { return }
        shownVisibility = shows
        LockArtLog.note(shows ? "Lock screen shows: a clip is handed over, in step with the song"
                              : "Lock screen hidden (\(screenDark ? "screen off" : "unlocked")): lines show as stills")
        clipClock = nil
        driftSince = nil
        catchUpTask?.cancel()
        catchUpTask = nil
    }

    // MARK: - Lyrics

    /// The line being sung, or nil between lines and without synced lyrics.
    /// `upcoming` is the next line's content, made ahead while the screen is on.
    func showLyrics(_ content: LyricArtwork.Content?, upcoming: LyricArtwork.Content?) {
        if timeline != nil { stopTimeline() }
        showLine(content)
    }

    /// Which way the line on show was put on the lock screen.
    private enum LineEngine: Equatable {
        case stills(StillAnimation)
        case clips
    }

    private func showLine(_ content: LyricArtwork.Content?) {
        if content != nil { noteDiagnostics() }
        // Phones without moving artwork get still pictures, with a few
        // in-between pictures sent quickly so iOS blends the change.
        let engine: LineEngine = Self.isSupported ? .clips : .stills(.burst)
        guard content != lyric || engine != lineEngine else { return }
        lineEngine = engine
        lyric = content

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
        // Until the song's clip is on: the line as a still clip, one per
        // line. Each new clip stands still while it loads, so a moving one
        // after it would only stop it again, and making one would slow
        // down making the song's clips.
        let scene = LyricArtwork.Scene(look: look ?? .fallback, content: content, title: track.displayTitle, artist: track.artistNames)
        let options = clipOptions
        let id = "\(Self.lyricID(track: track.id, scene: scene, options: options))-still"
        lyricTask?.cancel()
        lyricTask = Task { [weak self] in
            let preview = await Task.detached(priority: .userInitiated) { LyricArtwork.preview(scene) }.value
            guard let self, !Task.isCancelled, self.lyric == content else { return }
            if self.clipIsNear {
                self.lyric = nil
                return
            }
            self.hand(id: id, preview: preview, trackID: track.id) { target in
                try await Self.makeStillClip(preview, options: options, at: target)
            }
        }
    }

    /// Hands the lock screen a clip with this id, made by `make` when asked.
    private func hand(id: String, preview: UIImage?, trackID: String, make: @escaping @Sendable (URL) async throws -> URL) {
        Task { await LockArtStore.shared.noteShown(id) }
        // With the lock screen hidden, iOS asks only once someone looks,
        // which says nothing about how long loading takes.
        let artwork = Self.makeArtwork(id: id, preview: preview, timed: lockScreenShows, onLate: { [weak self] in
            await self?.stillCameLate(id)
        }) {
            await LockArtStore.shared.clip(id: id, make: make)
        }
        shownID = id
        player.setTallArtwork(artwork, trackID: trackID)
    }

    /// A still handed over before the song's clip was asked for after it,
    /// so it may cover that clip. A new clip is cut, once for each still.
    private func stillCameLate(_ id: String) {
        guard clipClock != nil, recutFor != id else { return }
        recutFor = id
        LockArtLog.note("A line's still came after the song's clip: cut again")
        clipClock = nil
        driftSince = nil
    }

    private var recutFor: String?

    // MARK: - Song timeline

    /// Shows the lyrics as clips made ahead in parts of
    /// `LyricTimeline.chunkSeconds`. The lock screen stands still for a
    /// moment each time it gets a new clip, so the parts are joined into
    /// one clip for as much of the song as is made, cut to start where the
    /// song will be once the lock screen has loaded it. Joining and cutting
    /// copy the frames without encoding them again, so it's quick and works
    /// with the phone locked. Until a clip is on, the line's own clip shows.
    func showTimeline(_ timeline: LyricTimeline, elapsed: Double, isPlaying: Bool) {
        syncTrack()
        guard Self.isSupported else {
            let index = timeline.index(at: elapsed + timeline.lead)
            showLyrics(index == nil ? nil : timeline.content(index), upcoming: timeline.upcoming(after: index))
            return
        }
        noteDiagnostics()
        // Clips are made in the song's colours only, which take a moment
        // to work out when it starts. The cover shows meanwhile.
        guard look != nil, timeline.trackID == trackID else { return }
        let options = clipOptions
        // Mostly the same as last time, which is quick to tell.
        let changed = timeline != self.timeline || options != timelineOptions || lookFromCover != timelineHasLook
        // A new length can add a part, which must be made too.
        let partsChanged = timeline.chunkCount != self.timeline?.chunkCount
        if changed, timeline.key != self.timeline?.key || partsChanged || options != timelineOptions || lookFromCover != timelineHasLook {
            stopTimeline()
            self.timeline = timeline
            timelineOptions = options
            timelineHasLook = lookFromCover
            status.partsTotal = timeline.chunkCount
            status.partsMade = 0
            status.showing = "Line by line, until the song's clip is cut"
            renderAhead()
        } else if changed {
            // The player's length came in. The clips stay the same.
            self.timeline = timeline
            status.partsTotal = timeline.chunkCount
        }

        guard lockScreenShows else {
            setShowing("Line by line, while the lock screen is hidden")
            showLine(timeline.content(timeline.index(at: elapsed + timeline.lead)))
            return
        }

        // The clip on show keeps time with the song while it plays.
        if let clock = clipClock {
            let expected = clock.start + Date().timeIntervalSince(clock.startedAt)
            // A clip that runs to the song's end plays out.
            let ended = elapsed > clock.end - 0.2 && clock.end < timeline.duration - 1
            // Out of step only if it stays so for a second, not for one
            // late reading of the position.
            let drifted = abs(expected - elapsed) > 1.5
            if drifted, driftSince == nil { driftSince = Date() }
            if !drifted { driftSince = nil }
            let lost = drifted && Date().timeIntervalSince(driftSince ?? Date()) >= 1
            if !isPlaying || lost || ended {
                driftSince = nil
                if lost {
                    LockArtLog.note("Timeline clip out of step: song at \(String(format: "%.1f", elapsed)) s, clip at \(String(format: "%.1f", expected)) s")
                    // One cut for before the seek would be out of step too.
                    catchUpTask?.cancel()
                    catchUpTask = nil
                }
                let why = !isPlaying ? "paused" : ended ? "ended" : "seek"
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

        // No clip on: one is cut from the made parts. Until it's on, the
        // line shows as a still, except right after the song starts, when
        // the cover shows and a still would be one more change.
        if isPlaying, catchUpTask == nil { catchUp(timeline) }
        let showsLyrics = shownID.map { $0.hasPrefix("tl-") || $0.hasSuffix("-still") } ?? false
        if catchUpTask != nil, !showsLyrics { return }
        if clipIsNear { return }
        let index = timeline.index(at: elapsed + timeline.lead)
        showLine(timeline.content(index))
    }

    /// Parts joined into one clip at most, from Settings.
    private var mostParts: Int { settings.lockScreenClipLength.parts }

    /// Seconds from handing over a clip until it plays: what the lock
    /// screen took lately to ask for and get the clip, and the extra delay
    /// from Settings.
    private var loadLead: Double {
        Self.loadTimes.typical + settings.lockScreenDelay
    }

    /// Joins the made parts from a moment from now into one clip, waits for
    /// that moment and hands it over.
    private func catchUp(_ timeline: LyricTimeline) {
        if let catchUpRetryAt, Date() < catchUpRetryAt { return }
        let load = loadLead
        let start = player.livePosition + catchUpLead + load
        let first = Int(max(start, 0) / LyricTimeline.chunkSeconds)
        let offset = start - Double(first) * LyricTimeline.chunkSeconds
        guard offset >= 0, let track = player.current?.track, track.id == timeline.trackID else { return }

        // As many made parts in a row as there are, up to the clip length
        // set in Settings.
        let most = mostParts
        var wanted: [Int] = []
        var chunk = first
        while chunk < timeline.chunkCount, wanted.count < most, readyChunks.contains(chunkID(chunk)) {
            wanted.append(chunk)
            chunk += 1
        }
        guard !wanted.isEmpty, timeline.span(of: wanted[wanted.count - 1]).upperBound - start > 3 else { return }
        let wantedIDs = wanted.map { chunkID($0) }
        let look = self.look ?? .fallback
        let title = track.displayTitle, artist = track.artistNames
        clipDueAt = Date().addingTimeInterval(catchUpLead)
        catchUpTask = Task { [weak self] in
            // A cancelled one was already let go, maybe for a newer one.
            defer { if let self, !Task.isCancelled, self.timeline?.key == timeline.key { self.catchUpTask = nil } }
            let begun = Date()
            // Parts in one format only, since joining doesn't encode again.
            var urls: [URL] = []
            for id in wantedIDs {
                guard let url = await LockArtStore.shared.existing(id) else { break }
                if let format = urls.first?.pathExtension, url.pathExtension != format { break }
                if urls.count >= most { break }
                urls.append(url)
            }
            let parts = Array(wanted.prefix(urls.count))
            guard let last = parts.last else {
                // The first part is gone, such as removed in Settings: made again.
                if let self, !Task.isCancelled, self.timeline?.key == timeline.key, let gone = wantedIDs.first {
                    self.readyChunks.remove(gone)
                    self.status.partsMade = self.readyChunks.count
                    self.aheadTask?.cancel()
                    self.renderAhead()
                }
                return
            }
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
            guard let self, !Task.isCancelled, self.timeline?.key == timeline.key, self.player.isPlaying else { return }
            guard made != nil else {
                self.backOffCatchUp()
                return
            }
            // Hands it over `load` seconds before the song reaches its start.
            let wait = start - load - self.player.livePosition
            guard wait > -0.3 else {
                // Gives itself more time on the next try.
                self.catchUpLead = min(self.catchUpLead + 0.6, 4)
                self.backOffCatchUp()
                LockArtLog.note("Timeline clip from \(String(format: "%.1f", start)) s was ready \(String(format: "%.2f", -wait)) s late, trying again")
                return
            }
            // Far ahead means the song went back meanwhile: a new cut fits better.
            guard wait < self.catchUpLead + 1.5 else { return }
            // Time to spare: the next one can start sooner.
            if wait > 1 { self.catchUpLead = max(self.catchUpLead - 0.2, 1.2) }
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, self.timeline?.key == timeline.key, self.player.isPlaying, self.lockScreenShows,
                  let current = self.player.current?.track, current.id == timeline.trackID else { return }
            let late = self.player.livePosition + load - start
            // A seek during the wait, or a sleep that ran long, would put the
            // clip out of step for its whole length, and nothing would notice.
            guard abs(late) < 0.4 else {
                LockArtLog.note("Timeline clip from \(String(format: "%.1f", start)) s is \(String(format: "%.1f", late)) s off after the wait, cut again")
                return
            }
            self.catchUpRetryAt = nil
            self.catchUpBackoff = 3
            self.lyricTask?.cancel()
            self.lyric = nil
            self.lineEngine = nil
            self.clipClock = (start, Date().addingTimeInterval(load - late), end)
            self.hand(id: id, preview: preview, trackID: current.id, make: make)
            let toEnd = end >= timeline.duration - 1 ? ", the rest of the song" : ""
            self.status.showing = "One clip, \(LockArtStatus.time(start)) to \(LockArtStatus.time(min(end, timeline.duration)))\(toEnd)"
            self.status.loadSeconds = load
            LockArtLog.note("Timeline clip \(String(format: "%.1f", start))–\(String(format: "%.1f", end)) s handed over (\(parts.count) parts, made in \(String(format: "%.1f", Date().timeIntervalSince(begun) - max(wait, 0))) s, expecting it to play in \(String(format: "%.1f", load)) s)")
        }
    }

    /// Sets the status line only when it changes, since each set redraws
    /// the Lock screen page.
    private func setShowing(_ text: String) {
        if status.showing != text { status.showing = text }
    }

    private func backOffCatchUp() {
        catchUpRetryAt = Date().addingTimeInterval(catchUpBackoff)
        catchUpBackoff = min(catchUpBackoff * 2, 30)
    }

    private func stopTimeline() {
        timeline = nil
        clipClock = nil
        catchUpRetryAt = nil
        catchUpBackoff = 3
        currentDone = false
        aheadTask?.cancel()
        aheadTask = nil
        catchUpTask?.cancel()
        catchUpTask = nil
        readyChunks.removeAll()
        status.making = nil
    }

    private func chunkID(_ chunk: Int) -> String {
        guard timeline != nil else { return "" }
        return Self.chunkID(prefix: partPrefix, chunk, hasLook: timelineHasLook, options: timelineOptions)
    }

    nonisolated static func chunkID(_ timeline: LyricTimeline, _ chunk: Int, hasLook: Bool, options: ClipOptions) -> String {
        chunkID(prefix: timelinePrefix(timeline), chunk, hasLook: hasLook, options: options)
    }

    /// The same from the `timelinePrefix`, which goes through all the lines,
    /// so it's worked out once for the parts of one timeline.
    nonisolated static func chunkID(prefix: String, _ chunk: Int, hasLook: Bool, options: ClipOptions) -> String {
        "\(prefix)-\(chunk)-\(hasLook ? "c" : "f")-\(options.tag)"
    }

    nonisolated static func timelinePrefix(_ timeline: LyricTimeline) -> String { "tl-\(timeline.key)" }

    /// Seconds a round of new parts took lately to make, with Musa open and
    /// in the background, where it's one part and slower. Kept from song to
    /// song, so each one starts with the part that's needed first.
    private var makeTime: [Bool: Double] = [:]

    /// The parts in the order they're made: from where the song will be
    /// once the first is done, so after a seek, or when making is slower
    /// than the song, each part made is still to come. Then the rest.
    nonisolated static func order(position: Double, makeTime: Double, count: Int) -> [Int] {
        let now = min(max(Int((position + 4 + makeTime) / LyricTimeline.chunkSeconds), 0), count - 1)
        return Array(now..<count) + Array(0..<now)
    }

    /// Makes all the timeline's clips, also with the phone locked, from
    /// where the song will be when they're done, so they're there before
    /// they're needed. Clips made earlier are found at once. Then the next
    /// song's are made.
    private func renderAhead() {
        guard let timeline, let track = player.current?.track else { return }
        currentDone = false
        let look = self.look ?? .fallback
        let title = track.displayTitle, artist = track.artistNames
        let options = timelineOptions
        let hasLook = timelineHasLook
        let count = timeline.chunkCount
        let prefix = Self.timelinePrefix(timeline)
        let pins = [prefix] + (upcoming.map { [Self.timelinePrefix($0.timeline)] } ?? [])
        aheadTask = Task { [weak self] in
            await LockArtStore.shared.pin(pins)
            let started = Date()
            var done: Set<Int> = []
            var pause = 3.0
            while true {
                guard let self, !Task.isCancelled, self.timeline?.key == timeline.key else { return }
                if await self.waitToMake() { continue }
                let active = UIApplication.shared.applicationState == .active
                // A first guess that is too low costs one part, and then the
                // measured time counts.
                let order = Self.order(position: self.player.livePosition, makeTime: self.makeTime[active] ?? (active ? 3 : 5), count: count)
                // Three at a time while Musa is open, below its own work so
                // it stays smooth. In the background one, as iOS stops an app
                // that keeps the processor busy for long, and the music too.
                let batch = Array(order.filter { !done.contains($0) }.prefix(active ? 3 : 1))
                // In the background one at full speed, so it's ready soon
                // after the screen turns on. The rests keep the processor
                // time iOS allows, however fast each part is made.
                let priority: TaskPriority = active ? .medium : .userInitiated
                if batch.isEmpty { break }
                done.formUnion(batch)
                let roundStarted = Date()
                self.status.making = "Lyric clips of this song, \(min(done.count, count)) of \(count)"
                var failed = false
                // Whether the round made a part, rather than finding them all.
                var madeNew = false
                await withTaskGroup(of: (String, Bool, Bool).self) { group in
                    for chunk in batch {
                        let id = Self.chunkID(prefix: prefix, chunk, hasLook: hasLook, options: options)
                        group.addTask {
                            let isNew = await !LockArtStore.shared.has(id)
                            let url = await LockArtStore.shared.clip(id: id, requested: false, priority: priority) { target in
                                try await LyricTimeline.makeClip(timeline, chunk: chunk, look: look, title: title, artist: artist,
                                                                 size: options.size, at: target)
                            }
                            return (id, url != nil, isNew)
                        }
                    }
                    for await (id, made, isNew) in group {
                        guard self.timeline?.key == timeline.key else { continue }
                        if made {
                            if isNew { madeNew = true }
                            self.readyChunks.insert(id)
                            self.status.partsMade = self.readyChunks.count
                        } else if let chunk = batch.first(where: { Self.chunkID(prefix: prefix, $0, hasLook: hasLook, options: options) == id }) {
                            // Tried again in a moment.
                            done.remove(chunk)
                            failed = true
                        }
                    }
                }
                if failed {
                    self.status.making = "Waiting for iOS to allow making video, trying again in \(Int(pause)) s"
                    try? await Task.sleep(for: .seconds(pause))
                    pause = min(pause * 2, 12)
                } else {
                    pause = 3
                    // Not parts found made, nor a round that went on after
                    // Musa was opened or closed.
                    if madeNew, (UIApplication.shared.applicationState == .active) == active {
                        let took = min(Date().timeIntervalSince(roundStarted), 25)
                        self.makeTime[active] = self.makeTime[active].map { ($0 + took) / 2 } ?? took
                    }
                }
            }
            self?.status.making = nil
            LockArtLog.note("Timeline of \(title): \(count) clips ready in \(String(format: "%.0f", Date().timeIntervalSince(started))) s")
            self?.currentDone = true
            self?.renderUpcoming()
        }
    }

    /// Waits a moment, and returns true, while Musa shouldn't make clips
    /// in the background: with the screen off, when iOS holds back the
    /// video encoder, and while Musa used more than its share of the
    /// processor lately.
    private func waitToMake() async -> Bool {
        guard UIApplication.shared.applicationState != .active else { return false }
        if screenDark {
            status.making = "Waiting for the screen to turn on, as iOS makes no video while it's off"
        } else if CPUBudget.shared.isOver() {
            status.making = "Resting, so iOS lets Musa keep playing in the background"
        } else {
            return false
        }
        try? await Task.sleep(for: .seconds(3))
        return true
    }

    /// The next song's timeline, to make its clips once the playing song's are done.
    private var upcoming: (timeline: LyricTimeline, track: Track)?

    /// The next song's colours and cover from making its clips. In the
    /// background covers aren't kept in memory, so they would be read and
    /// worked out again when the song starts, and its lyrics wait for them.
    private var nextLook: (url: URL, look: LyricArtwork.Look)?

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
        // The playing song's parts are done, so nothing else would start
        // the new next song's, as after a queue change or a quick replay.
        if currentDone, track.id != trackID {
            aheadTask?.cancel()
            renderUpcoming()
        }
    }

    /// Makes the next song's clips with its own colours, after the playing
    /// song's are done.
    private func renderUpcoming() {
        guard let upcoming, let url = upcoming.track.coverURL(width: 640) else { return }
        let options = timelineOptions
        let (timeline, track) = upcoming
        aheadTask = Task { [weak self] in
            guard let cover = await ImageStore.shared.image(for: url) else {
                if !Task.isCancelled { self?.status.making = nil }
                return
            }
            let look = await Task.detached(priority: .utility) { LyricArtwork.look(from: cover) }.value
            if !Task.isCancelled { self?.nextLook = (url, look) }
            let started = Date()
            let count = timeline.chunkCount
            let prefix = Self.timelinePrefix(timeline)
            var made = 0
            var left = Array(0..<count)
            while !left.isEmpty {
                guard let self else { return }
                guard !Task.isCancelled, self.upcoming?.timeline == timeline else {
                    if self.status.making?.hasPrefix("Lyric clips of the next") == true { self.status.making = nil }
                    return
                }
                while await self.waitToMake() {
                    guard !Task.isCancelled else { return }
                }
                // The queue may have changed while it waited.
                guard !Task.isCancelled, self.upcoming?.timeline == timeline else {
                    if !Task.isCancelled { self.status.making = nil }
                    return
                }
                // Three at a time while Musa is open, as for the playing song.
                let batch = Array(left.prefix(UIApplication.shared.applicationState == .active ? 3 : 1))
                left.removeFirst(batch.count)
                self.status.making = "Lyric clips of the next song, \(count - left.count) of \(count)"
                await withTaskGroup(of: Bool.self) { group in
                    for chunk in batch {
                        let id = Self.chunkID(prefix: prefix, chunk, hasLook: true, options: options)
                        group.addTask {
                            let url = await LockArtStore.shared.clip(id: id, requested: false) { target in
                                try await LyricTimeline.makeClip(timeline, chunk: chunk, look: look, title: track.displayTitle,
                                                                 artist: track.artistNames, size: options.size, at: target)
                            }
                            return url != nil
                        }
                    }
                    for await isMade in group where isMade { made += 1 }
                }
            }
            self?.status.making = nil
            LockArtLog.note("Next song \(track.displayTitle): \(made) clips made ahead in \(String(format: "%.0f", Date().timeIntervalSince(started))) s")
        }
    }

    // MARK: - Clips

    /// The size and format of lyric clips.
    struct ClipOptions: Equatable, Sendable {
        var size: CGSize
        var codec: ClipWriter.Codec

        var tag: String { "\(Int(size.width))-\(codec.rawValue)" }
    }

    /// 720 by 960, quick to make, in H.264 only: the lock screen plays
    /// H.264 clips, and Motion JPEG ones stood still. A part iOS won't
    /// encode with the phone locked is tried again a little later.
    nonisolated static let standardOptions = ClipOptions(size: CGSize(width: 720, height: 960), codec: .h264)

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

    /// One second of a still picture, which is quick to make.
    nonisolated static func makeStillClip(_ still: UIImage, options: ClipOptions, at target: URL) async throws -> URL {
        let size = CGSize(width: 720, height: 960)
        return try await ClipWriter.write(
            to: target, size: size, fps: 2, preferring: options.codec, fallback: false
        ) { frame, _ in
            guard frame < 2 else { return false }
            still.draw(in: CGRect(origin: .zero, size: size))
            return true
        }.url
    }

    // MARK: - Diagnostics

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

    // MARK: - Track changes and moving covers

    private func tick() {
        syncTrack()
        if lyric == nil, timeline == nil { refresh() }
    }

    /// Starts over when the track changes. Called by the lyrics too, so a
    /// new song's lyrics never meet the last song's colours.
    private func syncTrack() {
        let track = player.current?.track
        if track?.id != trackID {
            trackID = track?.id
            look = nil
            lookFromCover = false
            lyric = nil
            lineEngine = nil
            shownID = nil
            stopTimeline()
            lyricTask?.cancel()
            player.setTallArtwork(nil, trackID: nil)
            status.trackChanged(track?.displayTitle)
            if let track { loadLook(for: track) }
        }
    }

    private func loadLook(for track: Track) {
        let url = track.coverURL(width: 640)
        let id = track.id
        let ready = nextLook.flatMap { $0.url == url ? $0.look : nil }
        Task { [weak self] in
            let look: LyricArtwork.Look
            let fromCover: Bool
            if let ready {
                look = ready
                fromCover = true
            } else {
                let cover: UIImage? = if let url { await ImageStore.shared.image(for: url) } else { nil }
                look = if let cover {
                    await Task.detached(priority: .utility) { LyricArtwork.look(from: cover) }.value
                } else {
                    LyricArtwork.Look.fallback
                }
                fromCover = cover != nil
            }
            guard let self, self.trackID == id else { return }
            // Without a cover, the lyrics go on the fallback colours.
            self.look = look
            self.lookFromCover = fromCover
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
        // Until `syncTrack` has seen the track, `look` is the last one's.
        guard Self.isSupported, lyric == nil, timeline == nil, let track = player.current?.track, track.id == trackID else { return }
        // No lyrics now, so their clip goes at once, whatever the cover's lookup says.
        if let id = shownID, id.hasPrefix("tl-") || id.hasPrefix("lyric-") {
            shownID = nil
            player.setTallArtwork(nil, trackID: nil)
        }
        let motion = settings.lockScreenMotion
        guard motion != .off else {
            setShowing("The cover")
            if shownID != nil {
                shownID = nil
                player.setTallArtwork(nil, trackID: nil)
            }
            return
        }

        if motion == .musicVideos, network.kind == .wifi, !network.isExpensive {
            if let found = musicVideos[track.id],
               found == nil || Date().timeIntervalSince(videoFoundAt[track.id] ?? .distantPast) < 3000 {
                // After a video shorter than the song, the album's cover shows.
                if let found, player.livePosition < found.video.duration {
                    showMusicVideo(found.video, playlist: found.playlist, track: track)
                    return
                }
            } else {
                lookUpMusicVideo(for: track)
            }
        }

        guard let albumID = track.album?.id else { return setShowing("The cover") }
        if let cover = albumCovers[albumID] {
            guard let cover else {
                setShowing("The cover")
                // A music video stays only while its lookup is still going:
                // without Wi-Fi it would loop out of step.
                let videoPending = motion == .musicVideos && network.kind == .wifi && !network.isExpensive
                    && musicVideos[track.id] == nil
                if shownID != nil, !(videoPending && shownID?.hasPrefix("mv-") == true) {
                    shownID = nil
                    player.setTallArtwork(nil, trackID: nil)
                }
                return
            }
            let id = "cover-\(albumID)"
            setShowing("The album's moving cover")
            guard shownID != id else { return }
            shownID = id
            // Kept by trimming while it's on the lock screen.
            Task { await LockArtStore.shared.noteShown(id) }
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
            setShowing("The cover")
            lookUpAlbumCover(albumID)
        }
    }

    private func showMusicVideo(_ video: MusicVideo, playlist: URL, track: Track) {
        // Music videos often start with an intro the track doesn't have.
        let intro = min(max(video.duration - track.duration, 0), 45)
        let position = player.livePosition + intro
        let chunk = Int(position / Self.chunkSeconds)
        let id = "mv-\(video.id)-\(chunk)"
        setShowing("The music video")
        guard shownID != id else { return }
        shownID = id
        Task { await LockArtStore.shared.noteShown(id) }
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

    /// When a lookup last failed, such as without a connection. It's tried
    /// again a minute later, not remembered as having nothing.
    private var failedLookups: [String: Date] = [:]

    private func mayLookUp(_ key: String) -> Bool {
        guard !lookups.contains(key) else { return false }
        if let failed = failedLookups[key], Date().timeIntervalSince(failed) < 60 { return false }
        return true
    }

    private func lookUpAlbumCover(_ albumID: String) {
        let key = "album-\(albumID)"
        guard mayLookUp(key) else { return }
        lookups.insert(key)
        Task { [weak self] in
            guard let self else { return }
            let url: URL?
            do {
                url = try await self.catalog.albumVideoCover(albumID: albumID)
            } catch {
                self.lookups.remove(key)
                self.failedLookups[key] = Date()
                return
            }
            self.lookups.remove(key)
            self.failedLookups[key] = nil
            self.albumCovers.updateValue(url, forKey: albumID)
            if let url { LockArtLog.note("Album \(albumID) has a video cover: \(url.lastPathComponent)") }
            self.refresh()
        }
    }

    private func lookUpMusicVideo(for track: Track) {
        let key = "video-\(track.id)"
        guard mayLookUp(key) else { return }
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
                LockArtLog.note("No music video for \(track.title) for now: \(error)")
                self.lookups.remove(key)
                self.failedLookups[key] = Date()
                return
            }
            self.lookups.remove(key)
            self.failedLookups[key] = nil
            self.musicVideos.updateValue(found, forKey: track.id)
            self.videoFoundAt[track.id] = Date()
            self.refresh()
        }
    }

    // MARK: - Artwork objects

    /// The id of the clip on show, for the lock screen's own queues.
    nonisolated private static let latest = Latest()

    final class Latest: @unchecked Sendable {
        private let lock = NSLock()
        private var id: String?

        func set(_ id: String?) { lock.withLock { self.id = id } }
        func isReplaced(_ id: String) -> Bool { lock.withLock { self.id != id } }
    }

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
        id: String, preview: UIImage?, timed: Bool = false,
        onLate: @escaping @Sendable () async -> Void = {}, video: @escaping @Sendable () async -> URL?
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
                let isStill = id.hasSuffix("-still")
                let url = isStill && Self.latest.isReplaced(id) ? nil : await video()
                // The clip of an older line would cover the one on show.
                if isStill, Self.latest.isReplaced(id) {
                    LockArtLog.note("Clip of \(short) asked \(Self.seconds(since: handed)) after hand-over, not given: it was replaced")
                    await onLate()
                    return nil
                }
                // Only clips that were ready count, not ones made when asked.
                if timed, url != nil, Date().timeIntervalSince(asked) < 0.3 { Self.loadTimes.add(Date().timeIntervalSince(handed)) }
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
            guard seconds.isFinite, seconds >= 0, seconds < 5 else { return }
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
            return min(sorted[(sorted.count - 1) / 2] + 0.3, 5)
        }
    }

    nonisolated private static func seconds(since date: Date) -> String {
        String(format: "%.2f s", Date().timeIntervalSince(date))
    }

    private struct UncheckedImage: @unchecked Sendable {
        let image: UIImage?
    }
}

/// Keeps Musa's processor use in the background under what iOS allows:
/// it stops apps that use more than 80% of a core over a minute.
@MainActor final class CPUBudget {
    /// Shared by all making, so a new song's doesn't start afresh.
    static let shared = CPUBudget()
    /// The share of a core Musa keeps to before starting a part, well
    /// under the limit, as the part itself, the music and the rest of the
    /// app need some too.
    static let share = 0.3
    private var samples: [(at: Date, cpu: Double)] = []

    /// Musa's processor time so far, in seconds, all threads together.
    static func used() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// Whether Musa used more than its share over the last minute.
    func isOver() -> Bool {
        let now = Date()
        samples.append((now, Self.used()))
        while samples.count > 2, now.timeIntervalSince(samples[1].at) >= 60 { samples.removeFirst() }
        return (Self.share(samples) ?? 0) > Self.share
    }

    /// The share of a core used over the minute up to the last sample, or
    /// nil over less than 5 seconds.
    static func share(_ samples: [(at: Date, cpu: Double)]) -> Double? {
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return nil }
        let start = last.at.addingTimeInterval(-60)
        // The time used a minute ago. After a quiet spell the sample before
        // it can be long ago: the time used since then is spread over the
        // spell, or the spell would hide the last minute's use.
        var then = first.cpu
        if first.at < start {
            let next = samples[1]
            then += (next.cpu - first.cpu) * start.timeIntervalSince(first.at) / next.at.timeIntervalSince(first.at)
        }
        let span = last.at.timeIntervalSince(max(first.at, start))
        return span >= 5 ? (last.cpu - then) / span : nil
    }
}
