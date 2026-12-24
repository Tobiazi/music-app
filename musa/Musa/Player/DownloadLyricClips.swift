import Foundation
import UIKit

/// Makes the lock screen lyric clips of downloaded songs ahead, in the
/// styles picked in Settings, so they move at once when played, also
/// offline. Their lyrics are saved on the phone first. Works only while
/// Musa is open, and waits while the playing song's clips are made.
/// Downloaded songs' clips are kept whatever the space for clips is.
@MainActor
final class DownloadLyricClips {
    private let downloads: DownloadStore
    private let catalog: TidalCatalog
    private let settings: AppSettings
    private let status = LockArtStatus.shared
    private var task: Task<Void, Never>?
    private var runAgain = false

    init(downloads: DownloadStore, catalog: TidalCatalog, settings: AppSettings) {
        self.downloads = downloads
        self.catalog = catalog
        self.settings = settings
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.start() }
        }
        NotificationCenter.default.addObserver(forName: .lyricClipSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.start() }
        }
    }

    /// Goes through the downloaded songs, or again once the current round
    /// ends if one is going.
    func start() {
        guard task == nil else {
            runAgain = true
            return
        }
        task = Task { [weak self] in
            // Not in the way of Musa opening.
            try? await Task.sleep(for: .seconds(3))
            await self?.run()
            guard let self else { return }
            self.task = nil
            if self.runAgain {
                self.runAgain = false
                self.start()
            }
        }
    }

    private struct Job {
        var track: Track
        var timelines: [LyricTimeline]
    }

    /// One timeline with the start of its clips' ids and the id of each part.
    private struct Clips: Sendable {
        var timeline: LyricTimeline
        var prefix: String
        var ids: [String]

        init(_ timeline: LyricTimeline, options: LockScreenArt.ClipOptions) {
            let prefix = LockScreenArt.timelinePrefix(timeline)
            self.timeline = timeline
            self.prefix = prefix
            ids = (0..<timeline.chunkCount).map { LockScreenArt.chunkID(prefix: prefix, $0, hasLook: true, options: options) }
        }
    }

    private func run() async {
        let styles = LyricArtworkStyle.allCases.filter { settings.downloadLyricStyles.contains($0) }
        let tracks = downloads.downloadedTracks.map(\.track)
        guard !styles.isEmpty else {
            await LockArtStore.shared.keep([])
            status.downloads = "Off: no styles picked"
            status.downloadsMaking = nil
            return
        }
        guard LockScreenArt.isSupported else {
            status.downloads = "This iPhone doesn't show moving artwork on the lock screen"
            return
        }

        // The lyrics of each, from the phone or from Tidal, and the
        // timelines in each style, so their clips are kept before any is made.
        var jobs: [Job] = []
        var withoutLyrics = 0
        lookupsFail = false
        if !tracks.isEmpty { status.downloadsMaking = "Getting lyrics, 1 of \(tracks.count)" }
        // Off the main actor: this runs each time Musa is opened, and reads
        // a file for each song.
        let trackIDs = tracks.map(\.id)
        let saved = await Task.detached(priority: .utility) { trackIDs.map { LyricsDisk.load($0) } }.value
        // Once for all songs, since each read copies every offset.
        var offsets = LyricsController.savedOffsets()
        for (index, track) in tracks.enumerated() {
            // Settings changed: the next round uses them.
            if runAgain { return }
            let found: Lyrics?
            if let onPhone = saved[index] {
                found = onPhone.isSynced ? onPhone : nil
            } else {
                status.downloadsMaking = "Getting lyrics, \(index + 1) of \(tracks.count)"
                found = await lyrics(of: track)
                // One may have been set while Tidal answered.
                offsets = LyricsController.savedOffsets()
            }
            guard let synced = found else {
                withoutLyrics += 1
                continue
            }
            let offset = offsets[track.id] ?? 0
            jobs.append(Job(track: track, timelines: styles.map {
                LyricsController.timeline(for: synced, trackID: track.id, offset: offset, duration: track.duration, style: $0, settings: settings)
            }))
        }

        let options = LockScreenArt.standardOptions
        let timelines = jobs.map(\.timelines)
        let clips = await Task.detached(priority: .utility) {
            timelines.map { $0.map { Clips($0, options: options) } }
        }.value
        if runAgain { return }
        let store = LockArtStore.shared
        await store.keep(clips.flatMap { $0.map(\.prefix) })

        // Mostly all are made, which one look into the folder tells.
        let allIDs: [String] = clips.flatMap { $0.flatMap(\.ids) }
        var removals = await store.removals
        var existing = await store.made(of: allIDs)
        var mayBeOld = false
        var ready = 0
        var made = 0
        for (index, job) in jobs.enumerated() {
            let track = job.track
            var complete = true
            var look: LyricArtwork.Look?
            for part in clips[index] {
                let timeline = part.timeline
                for (chunk, id) in part.ids.enumerated() {
                    if mayBeOld {
                        mayBeOld = false
                        // Settings may have removed the clips meanwhile.
                        let now = await store.removals
                        if now != removals {
                            removals = now
                            existing = await store.made(of: allIDs)
                        }
                    }
                    if existing.contains(id) { continue }
                    mayBeOld = true
                    // Made meanwhile, such as while the song played.
                    if await store.has(id) { continue }
                    // Settings changed: parts in the old ones would be thrown away.
                    if runAgain {
                        status.downloadsMaking = nil
                        return
                    }
                    guard await waitForTurn() else {
                        status.downloadsMaking = nil
                        return
                    }
                    if look == nil { look = await self.look(of: track) }
                    guard let look else {
                        complete = false
                        break
                    }
                    status.downloadsMaking = "\(timeline.style.title) for \(track.displayTitle), part \(chunk + 1) of \(timeline.chunkCount) (song \(index + 1) of \(jobs.count))"
                    let title = track.displayTitle, artist = track.artistNames
                    let url = await store.clip(id: id, requested: false) { target in
                        try await LyricTimeline.makeClip(timeline, chunk: chunk, look: look, title: title, artist: artist,
                                                         size: options.size, at: target)
                    }
                    if url == nil { complete = false } else { made += 1 }
                }
            }
            if complete { ready += 1 }
            status.downloads = summary(ready: ready, songs: jobs.count, withoutLyrics: withoutLyrics, styles: styles)
        }
        status.downloads = summary(ready: ready, songs: jobs.count, withoutLyrics: withoutLyrics, styles: styles)
        status.downloadsMaking = nil
        if made > 0 { AppLog.note(.lockScreen, "Downloaded songs: made \(made) lyric clips. \(status.downloads)") }
    }

    private func summary(ready: Int, songs: Int, withoutLyrics: Int, styles: [LyricArtworkStyle]) -> String {
        let names = styles.map(\.title).joined(separator: ", ")
        var text = "\(ready) of \(songs) songs ready in \(names)"
        if withoutLyrics > 0 { text += ". \(withoutLyrics) without synced lyrics" }
        return text
    }

    /// Waits while Musa is in the background, or the playing or next song's
    /// clips are being made. False if it should stop.
    private func waitForTurn() async -> Bool {
        while UIApplication.shared.applicationState != .active || status.making != nil {
            if Task.isCancelled { return false }
            if UIApplication.shared.applicationState != .active {
                status.downloadsMaking = "Waiting until Musa is open"
            } else {
                status.downloadsMaking = "Waiting while the playing song's clips are made"
            }
            try? await Task.sleep(for: .seconds(2))
        }
        return !Task.isCancelled
    }

    /// Set once a lookup finds no connection, until the next round.
    private var lookupsFail = false

    /// Synced lyrics, saved on the phone the first time.
    private func lyrics(of track: Track) async -> Lyrics? {
        if let saved = LyricsDisk.load(track.id) { return saved.isSynced ? saved : nil }
        // One failed for lack of a connection: the others would too.
        if lookupsFail { return nil }
        do {
            let found = try await catalog.lyrics(trackID: track.id)
            let usable = found.flatMap { $0.isSynced || $0.text?.isEmpty == false ? $0 : nil }
            // The download may have been removed meanwhile.
            if downloads.tracks[track.id] != nil { LyricsDisk.save(usable, for: track.id) }
            return usable?.isSynced == true ? usable : nil
        } catch {
            // Offline: tried again next time.
            lookupsFail = error is URLError
            AppLog.error(.lyrics, "Lyrics of downloaded \(track.displayTitle) couldn't be fetched: \(error.localizedDescription)")
            return nil
        }
    }

    private func look(of track: Track) async -> LyricArtwork.Look? {
        guard let url = track.coverURL(width: 640), let cover = await ImageStore.shared.image(for: url) else { return nil }
        return await Task.detached(priority: .utility) { LyricArtwork.look(from: cover) }.value
    }
}

extension Notification.Name {
    /// A setting that changes how lyric clips look, or which are made.
    static let lyricClipSettingsChanged = Notification.Name("musa.lyricClipSettingsChanged")
}
