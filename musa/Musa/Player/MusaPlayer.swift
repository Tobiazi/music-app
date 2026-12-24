import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Plays the queue with AVQueuePlayer. The next track's stream is fetched while
/// the current one plays and queued behind it, so tracks follow each other without a gap.
/// Shows the track on the lock screen and takes the remote commands.
@MainActor
@Observable
final class MusaPlayer {
    // MARK: - State for the UI

    private(set) var queue = PlayQueue() {
        // Don't name oldValue here. It would copy every entry at each change.
        didSet {
            if current != queue.current { current = queue.current }
            if shuffle != queue.shuffle { shuffle = queue.shuffle }
            if repeatMode != queue.repeatMode { repeatMode = queue.repeatMode }
            scheduleQueueSave()
        }
    }
    /// These three copy a part of the queue, so a view that shows them isn't
    /// drawn again for every change of the queue.
    private(set) var current: QueueEntry?
    private(set) var shuffle = false
    private(set) var repeatMode: RepeatMode = .off
    /// The stream of the current track. Nil while it loads.
    private(set) var stream: StreamInfo?
    /// True while playback is wanted, including loading and buffering.
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isLoading = false
    private(set) var elapsed: Double = 0
    private(set) var duration: Double = 0
    private(set) var errorMessage: String? {
        didSet { if let errorMessage, errorMessage != oldValue { AppLog.error(.playback, errorMessage) } }
    }
    private(set) var outputRoute = OutputRoute.current


    /// When the sleep timer pauses playback. Nil when no timed sleep is set.
    private(set) var sleepTimerEnd: Date?
    /// True when playback pauses as soon as the current track ends.
    private(set) var sleepsAtEndOfTrack = false
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var lockScreenLine: String?

    /// Playback events for the play recorder and the Tidal reporter.
    let events = PlaybackEventHub()

    /// Tracks that carry on from a track, for Autoplay. MusaApp sets it to
    /// the track's radio mix.
    @ObservationIgnored var autoplaySource: ((Track) async throws -> [Track])?
    /// Fetches Autoplay tracks. True once it added some to the queue.
    @ObservationIgnored private var autoplayTask: Task<Bool, Never>?
    /// The entry that `autoplayTask` continues from.
    @ObservationIgnored private var autoplaySeedID: UUID?
    @ObservationIgnored private var queueSaveTask: Task<Void, Never>?
    /// Set while the rest of the playing list loads. The queue's end isn't
    /// the list's end then, so Autoplay waits.
    @ObservationIgnored private var restID: UUID?
    @ObservationIgnored private var restTask: Task<Void, Never>?

    // MARK: - Internals

    /// Stream URLs expire an hour after the fetch. Older streams are fetched again.
    private static let maxPreparedAge: TimeInterval = 40 * 60
    private static let maxResumeAge: TimeInterval = 50 * 60

    @ObservationIgnored private let auth: TidalAuth
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let network: NetworkMonitor
    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private var player = AVQueuePlayer()
    @ObservationIgnored private var prepared: [ObjectIdentifier: PreparedItem] = [:]
    @ObservationIgnored private let streams = StreamCache<StreamKey, StreamInfo>(limit: 20) {
        $0.canPlayAgain && $0.age < MusaPlayer.maxPreparedAge
    }
    @ObservationIgnored private var session: PlaySession?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// Goes up with every load, so a wait for Autoplay can tell that the
    /// user started something meanwhile.
    @ObservationIgnored private var loadCount = 0
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchEntryID: UUID?
    @ObservationIgnored private var failedPrefetchEntryID: UUID?
    /// Set after a failed request for the next track's stream.
    @ObservationIgnored private var prefetchRetry: PrefetchRetry?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var artworkTrackID: String?
    /// The colour and cover that lyric artwork is drawn with, for `artworkTrackID`.
    @ObservationIgnored private var lyricLook: LyricArtwork.Look?
    /// The artwork with the current lyric lines. Shown in place of the cover.
    @ObservationIgnored private var lyricArtwork: MPMediaItemArtwork?
    @ObservationIgnored private var lyricContent: LyricArtwork.Content?
    @ObservationIgnored private var lyricAnimation: StillAnimation = .none
    @ObservationIgnored private var stillTask: Task<Void, Never>?
    /// The 3:4 moving artwork that fills the lock screen, and its track.
    @ObservationIgnored private var tallArtwork: MPMediaItemAnimatedArtwork?
    @ObservationIgnored private var tallArtworkTrackID: String?
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var lastRecoveryAt: Date?
    /// The item whose failure is being recovered from. It reports one failure
    /// twice, by its status and by a notification, and the second mustn't
    /// end the track the first is loading again.
    @ObservationIgnored private var recoveringItemID: ObjectIdentifier?
    /// Where the user moved to while the current track's stream was loaded again.
    @ObservationIgnored private var reloadPosition: Double?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var seekStarted = Date.distantPast
    /// Set from a tap that starts a track until its first sound.
    @ObservationIgnored private var startTiming: StartTiming?
    @ObservationIgnored private var userPaused = false
    @ObservationIgnored private var resumePosition: Double = 0
    @ObservationIgnored private var tickCount = 0
    /// Set when Musa empties the player on purpose, so the next empty
    /// currentItem doesn't count as the queue running out.
    @ObservationIgnored private var emptiedOnPurpose = false

    /// Crossfade: a second player plays the end of the old track while the
    /// queue player starts the next one. See `checkCrossfade(position:)`.
    @ObservationIgnored private var tail: CrossfadeTail?
    @ObservationIgnored private var fadeTask: Task<Void, Never>?

    init(auth: TidalAuth, settings: AppSettings, network: NetworkMonitor, downloads: DownloadStore) {
        self.auth = auth
        self.settings = settings
        self.network = network
        self.downloads = downloads
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .advance
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
        observeNotifications()
        restoreQueue()
    }

    // MARK: - Starting playback

    /// Replaces the queue with `tracks` and plays from `startAt`. With
    /// `shuffle` and a nil `startAt`, playback starts from a random track.
    func play(_ tracks: [Track], context: PlayContext, startAt: Int? = 0, shuffle: Bool = false) {
        var playable: [Track] = []
        // Counted by position, so a track that is in the list twice starts
        // at the copy that was picked.
        var playableBeforeStart = 0
        for (index, track) in tracks.enumerated() where isPlayableNow(track) {
            if let startAt, index < startAt { playableBeforeStart += 1 }
            playable.append(track)
        }
        guard !playable.isEmpty else {
            if network.kind == .offline { errorMessage = "You're offline, and none of these tracks are downloaded." }
            return
        }
        var start = startAt
        if let startAt, tracks.indices.contains(startAt) {
            // Play on a whole list starts from the first track that can play.
            guard startAt == 0 || isPlayableNow(tracks[startAt]) else {
                errorMessage = network.kind == .offline
                    ? "You're offline, and \(tracks[startAt].title) isn't downloaded."
                    : "\(tracks[startAt].title) can't be streamed."
                return
            }
            start = playableBeforeStart
        }
        autoplayTask?.cancel()
        autoplayTask = nil
        autoplaySeedID = nil
        restID = nil
        endSession(reason: replacementReason)
        errorMessage = nil
        consecutiveFailures = 0
        queue.replace(with: playable, context: context, startAt: start, shuffle: shuffle)
        loadCurrent(at: 0, autoPlay: true)
    }

    /// Plays the first part of a list at once, and adds what `rest` brings
    /// later. Nothing is added when something else plays by then, or when the
    /// user cleared the queue.
    func play(_ tracks: [Track], context: PlayContext, startAt: Int? = 0, rest: @escaping @MainActor () async -> [Track]) {
        let before = loadCount
        play(tracks, context: context, startAt: startAt)
        // Refused, such as a row that isn't downloaded while offline.
        guard loadCount != before, let started = queue.current else { return }
        let id = UUID()
        restID = id
        // Never cancelled: the page loads its list in it too.
        restTask = Task { [weak self] in
            let more = await rest()
            guard let self, self.restID == id else { return }
            self.restID = nil
            self.append(more, context: context, after: started.id)
            // Autoplay waited for the list's end.
            self.prepareNext()
        }
    }

    func playNext(_ tracks: [Track], context: PlayContext) {
        let playable = playableNow(tracks)
        guard !playable.isEmpty else { return }
        if queue.isEmpty {
            play(playable, context: context)
            return
        }
        queue.playNext(playable, context: context)
        prepareNext()
    }

    func addToQueue(_ tracks: [Track], context: PlayContext) {
        let playable = playableNow(tracks)
        guard !playable.isEmpty else { return }
        if queue.isEmpty {
            play(playable, context: context)
            return
        }
        queue.addToQueue(playable, context: context)
        prepareNext()
    }

    /// Adds the tracks of a list that loaded after one of its rows started
    /// playing. Nothing when `entryID` left the queue since.
    private func append(_ tracks: [Track], context: PlayContext, after entryID: UUID) {
        guard queue.index(of: entryID) != nil else { return }
        let playable = playableNow(tracks)
        guard !playable.isEmpty else { return }
        queue.appendRest(playable, context: context)
        prepareNext()
    }

    /// Streamable tracks, and without a connection only the downloaded ones.
    func playableNow(_ tracks: [Track]) -> [Track] { tracks.filter { isPlayableNow($0) } }

    private func isPlayableNow(_ track: Track) -> Bool {
        track.isStreamable && (network.kind != .offline || downloads.fileURL(for: track.id) != nil)
    }

    // MARK: - Controls

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        cancelCrossfade()
        userPaused = true
        startTiming = nil
        player.pause()
        if isLoading {
            loadTask?.cancel()
            isLoading = false
            recoveringItemID = nil
            resumePosition = elapsed
        }
        isPlaying = false
        updateNowPlaying()
        savePosition()
    }

    func resume() {
        guard queue.current != nil else { return }
        userPaused = false
        errorMessage = nil
        if session == nil || player.currentItem == nil {
            // Ended, failed or never loaded: load the current track again.
            loadCurrent(at: resumePosition, autoPlay: true)
        } else if player.currentItem?.status == .failed || isLoading {
            // A failed item never plays again, such as when a pause stopped
            // its reload. A reload under way plays when it's done.
            reloadCurrent(at: currentPosition(), autoPlay: true)
        } else if let stream, stream.age > Self.maxResumeAge {
            reloadCurrent(at: currentPosition(), autoPlay: true)
        } else {
            activateAudioSession()
            player.play()
            isPlaying = true
            // The next track's stream may have run out during the pause.
            prepareNext()
        }
    }

    func next() {
        cancelCrossfade()
        errorMessage = nil
        // Repeat all goes back to the first track only once the whole list is in the queue.
        if restID != nil, queue.repeatMode == .all, queue.nextEntry == nil {
            endSession(reason: .skippedNext)
            player.pause()
            if continueWithRest(autoPlay: true) { return }
        }
        guard let index = queue.nextIndex(automatic: false) else {
            endSession(reason: .skippedNext)
            player.pause()
            if !continueWithAutoplay(autoPlay: true) { stopAtEnd() }
            return
        }
        endSession(reason: .skippedNext)
        go(to: index)
    }

    /// Restarts the track when more than 3 seconds have played, otherwise goes back one track.
    func previous() {
        errorMessage = nil
        guard let index = queue.previousIndex(), currentPosition() <= 3 || session == nil else {
            if session == nil {
                loadCurrent(at: 0, autoPlay: true)
            } else {
                seek(to: 0)
                if !isPlaying { resume() }
            }
            return
        }
        endSession(reason: .skippedPrevious)
        queue.setCurrent(index)
        loadCurrent(at: 0, autoPlay: true)
    }

    /// Goes to the previous track even late in the current one, for the mini
    /// player's swipe. The previous button restarts the track after 3 seconds instead.
    func skipToPrevious() {
        errorMessage = nil
        guard let index = queue.previousIndex() else {
            seek(to: 0)
            return
        }
        endSession(reason: .skippedPrevious)
        queue.setCurrent(index)
        loadCurrent(at: 0, autoPlay: true)
    }

    /// A lyric line that the lock screen shows instead of the artist names.
    /// Nil shows the artist names again.
    func setLockScreenLine(_ line: String?) {
        guard line != lockScreenLine else { return }
        lockScreenLine = line
        guard let track = queue.current?.track, var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPMediaItemPropertyArtist] = line ?? track.artistNames
        publishNowPlaying(info)
    }

    /// Sets the moving artwork that fills the lock screen. See `LockScreenArt`.
    func setTallArtwork(_ artwork: MPMediaItemAnimatedArtwork?, trackID: String?) {
        if artwork == nil, tallArtwork == nil { return }
        tallArtwork = artwork
        tallArtworkTrackID = trackID
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        if let artwork, trackID == queue.current?.track.id {
            info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = artwork
        } else {
            info.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
        }
        publishNowPlaying(info)
    }

    /// Draws the lyric lines in the chosen style and shows that as the lock
    /// screen artwork. Nil shows the cover again. `animation` is how the
    /// still changes from the line before.
    func setLockScreenLyrics(_ content: LyricArtwork.Content?, animation: StillAnimation = .none) {
        if content == lyricContent, animation == lyricAnimation { return }
        lyricContent = content
        lyricAnimation = animation
        stillTask?.cancel()
        guard let content, let track = queue.current?.track else {
            lyricArtwork = nil
            applyLyricArtwork()
            return
        }
        let scene = LyricArtwork.Scene(look: lyricLook ?? .fallback, content: content, title: track.displayTitle, artist: track.artistNames)
        let changes = LyricArtwork.hasIntro(content)
        switch animation {
        case .burst where changes:
            // Pictures partway through the change, one after another. iOS
            // cross-fades each new artwork a little, which smooths the steps.
            let steps = [1.0 / 3, 2.0 / 3]
            let pause = content.transitionSeconds / Double(steps.count + 1)
            stillTask = Task { [weak self] in
                for progress in steps {
                    guard let self, !Task.isCancelled else { return }
                    self.lyricArtwork = Self.makeLyricTransitionArtwork(scene, progress: progress)
                    self.applyLyricArtwork()
                    try? await Task.sleep(for: .seconds(pause))
                }
                guard let self, !Task.isCancelled else { return }
                self.lyricArtwork = Self.makeLyricArtwork(scene)
                self.applyLyricArtwork()
            }
        default:
            lyricArtwork = Self.makeLyricArtwork(scene)
            applyLyricArtwork()
        }
    }

    private func applyLyricArtwork() {
        guard queue.current != nil, var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPMediaItemPropertyArtwork] = lyricArtwork ?? (artworkTrackID == queue.current?.track.id ? artwork : nil)
        publishNowPlaying(info)
    }

    /// Plays a queue entry right away.
    func jump(to entryID: UUID) {
        guard let index = queue.index(of: entryID) else { return }
        cancelCrossfade()
        errorMessage = nil
        endSession(reason: replacementReason)
        go(to: index)
    }

    func seek(to seconds: Double) {
        guard let session, let item = player.currentItem, ObjectIdentifier(item) == session.itemID else {
            // A restored or stopped track starts from here when played.
            if queue.current != nil, session == nil {
                // A track that is loading starts from here when it's ready.
                if isLoading { reloadPosition = seconds }
                elapsed = seconds
                resumePosition = seconds
                updateNowPlaying()
                savePosition()
            }
            return
        }
        cancelCrossfade()
        let from = currentPosition()
        let wasPlaying = player.timeControlStatus != .paused
        events.send(.seeked(playID: session.playID, from: from, to: seconds, wasPlaying: wasPlaying, at: Date()))
        elapsed = seconds
        session.lastPosition = seconds
        if item.status != .readyToPlay {
            // AVFoundation refuses a seek with a completion handler before the
            // item is ready. A loading item seeks when it's ready, and a
            // failed one being loaded again starts from here.
            prepared[session.itemID]?.pendingSeek = seconds
            if isLoading { reloadPosition = seconds }
            updateNowPlaying()
            savePosition()
            return
        }
        isSeeking = true
        let started = Date()
        seekStarted = started
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in
                // A newer seek that cut this one short is still going.
                guard let self, self.seekStarted == started else { return }
                self.isSeeking = false
                self.updateNowPlaying()
            }
        }
    }

    func setShuffle(_ on: Bool) {
        queue.setShuffle(on)
        prepareNext()
    }

    func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next
        prepareNext()
    }

    func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int) {
        queue.moveUpNext(fromOffsets: source, toOffset: destination)
        prepareNext()
    }

    func removeUpNext(atOffsets offsets: IndexSet) {
        queue.removeUpNext(atOffsets: offsets)
        prepareNext()
    }

    func clearUpNext() {
        // The rest of a list that still loads was cleared too.
        restID = nil
        queue.clearUpNext()
        prepareNext()
    }

    // MARK: - Sleep timer

    /// Pauses playback after the given number of minutes.
    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        let seconds = Double(minutes) * 60
        sleepTimerEnd = Date().addingTimeInterval(seconds)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.sleepTimerEnd = nil
            self.sleepTask = nil
            self.pause()
        }
    }

    /// Pauses playback when the current track ends.
    func setSleepAtEndOfTrack() {
        cancelSleepTimer()
        sleepsAtEndOfTrack = true
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerEnd = nil
        sleepsAtEndOfTrack = false
    }

    /// Stops playback and empties the queue, for example on logout.
    func stop() {
        cancelCrossfade()
        endSession(reason: .stopped)
        loadTask?.cancel()
        prefetchTask?.cancel()
        prefetchEntryID = nil
        prefetchRetry = nil
        restID = nil
        streams.removeAll()
        player.pause()
        player.removeAllItems()
        prepared.removeAll()
        queue.clear()
        stream = nil
        isPlaying = false
        isLoading = false
        elapsed = 0
        duration = 0
        errorMessage = nil
        updateNowPlaying()
    }

    // MARK: - Loading

    private var replacementReason: PlaybackEndReason {
        session?.state == .paused ? .stopped : .skippedNext
    }

    /// Moves to a queue index, using the already prepared item when it is the right one.
    private func go(to index: Int) {
        let target = queue.entries[index]
        queue.setCurrent(index)
        let items = player.items()
        if items.count > 1,
           let next = prepared[ObjectIdentifier(items[1])],
           next.entry.id == target.id,
           next.stream.age < Self.maxPreparedAge {
            // A reload or an Autoplay wait for the track before is over.
            loadTask?.cancel()
            isLoading = false
            recoveringItemID = nil
            userPaused = false
            startTiming = StartTiming()
            startTiming?.streamArrived()
            startTiming?.becameReady()
            activateAudioSession()
            player.advanceToNextItem()
            player.play()
            isPlaying = true
            beginSession(next, startPosition: 0)
            prepareNext()
        } else {
            loadCurrent(at: 0, autoPlay: true)
        }
    }

    /// Fetches a new stream for the current entry and starts a new play.
    private func loadCurrent(at position: Double, autoPlay: Bool) {
        loadCount += 1
        cancelCrossfade()
        loadTask?.cancel()
        prefetchTask?.cancel()
        prefetchEntryID = nil
        recoveringItemID = nil
        // A play still open ends here, or it would never be reported.
        if session != nil { endSession(reason: replacementReason) }
        // Emptying the player isn't the queue running out.
        if player.currentItem != nil { emptiedOnPurpose = true }
        player.removeAllItems()
        prepared.removeAll()
        guard let entry = queue.current else { return }

        startTiming = autoPlay ? StartTiming() : nil
        isLoading = true
        reloadPosition = nil
        stream = nil
        elapsed = position
        resumePosition = position
        duration = entry.track.duration
        isPlaying = autoPlay
        if autoPlay { userPaused = false }
        loadArtwork(for: entry.track)
        updateNowPlaying()

        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = try await self.fetchStream(for: entry.track)
                guard !Task.isCancelled, self.queue.current?.id == entry.id else { return }
                self.startTiming?.streamArrived()
                let start = self.reloadPosition ?? position
                self.reloadPosition = nil
                let item = self.makeItem(entry: entry, stream: stream, startPosition: start)
                self.player.insert(item.item, after: nil)
                self.isLoading = false
                if self.consecutiveFailures == 0 { self.errorMessage = nil }
                self.consecutiveFailures = 0
                self.beginSession(item, startPosition: start)
                if autoPlay {
                    self.activateAudioSession()
                    self.player.play()
                }
                self.prepareNext()
            } catch {
                guard !Task.isCancelled, self.queue.current?.id == entry.id else { return }
                self.isLoading = false
                self.recordFailedAttempt(entry: entry, error: error)
                self.consecutiveFailures += 1
                // Skip a track that can't be played, but don't loop through a whole failing queue.
                if autoPlay, self.consecutiveFailures < 3,
                   let next = self.queue.nextIndex(automatic: false), next != self.queue.currentIndex {
                    self.queue.setCurrent(next)
                    self.loadCurrent(at: 0, autoPlay: true)
                } else if autoPlay, self.consecutiveFailures < 3, self.continueWithRest(autoPlay: true) {
                    // The next track of the list is still loading.
                    self.updateNowPlaying()
                } else {
                    self.isPlaying = false
                    self.updateNowPlaying()
                }
            }
        }
    }

    /// Replaces the current item with a freshly fetched stream at the same
    /// position. The play continues as the same session.
    private func reloadCurrent(at position: Double, autoPlay: Bool) {
        guard let session, let entry = queue.current, entry.id == session.entry.id else {
            loadCurrent(at: position, autoPlay: autoPlay)
            return
        }
        loadTask?.cancel()
        isLoading = true
        isPlaying = autoPlay
        reloadPosition = nil
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = try await self.fetchStream(for: entry.track)
                guard !Task.isCancelled, self.session === session else { return }
                let start = self.reloadPosition ?? position
                self.reloadPosition = nil
                let item = self.makeItem(entry: entry, stream: stream, startPosition: start)
                let old = self.player.currentItem
                session.itemID = ObjectIdentifier(item.item)
                session.stream = stream
                self.player.insert(item.item, after: old)
                if let old {
                    // Removing the current item makes the new one current.
                    self.player.remove(old)
                    self.prepared[ObjectIdentifier(old)] = nil
                }
                self.stream = stream
                self.isLoading = false
                self.recoveringItemID = nil
                self.player.volume = self.levelVolume
                if autoPlay {
                    self.activateAudioSession()
                    self.player.play()
                }
                self.prepareNext()
            } catch {
                guard !Task.isCancelled, self.session === session else { return }
                self.isLoading = false
                self.recoveringItemID = nil
                self.failCurrent(message: error.localizedDescription)
            }
        }
    }

    /// Fetches the next track's stream and queues it behind the current item.
    private func prepareNext() {
        guard let currentItem = player.currentItem, prepared[ObjectIdentifier(currentItem)] != nil else { return }
        guard let nextIndex = queue.nextIndex(automatic: true) else {
            removeItems(keeping: 1)
            startAutoplayIfNeeded()
            return
        }
        let target = queue.entries[nextIndex]
        let items = player.items()
        if items.count > 1,
           let existing = prepared[ObjectIdentifier(items[1])],
           existing.entry.id == target.id,
           existing.stream.age < Self.maxPreparedAge {
            removeItems(keeping: 2)
            return
        }
        removeItems(keeping: 1)
        guard prefetchEntryID != target.id, failedPrefetchEntryID != target.id else { return }

        prefetchTask?.cancel()
        prefetchEntryID = target.id
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = try await self.fetchStream(for: target.track)
                if self.prefetchEntryID == target.id { self.prefetchEntryID = nil }
                guard !Task.isCancelled,
                      let currentItem = self.player.currentItem,
                      self.player.items().count == 1,
                      let nextIndex = self.queue.nextIndex(automatic: true),
                      self.queue.entries[nextIndex].id == target.id
                else { return }
                let item = self.makeItem(entry: target, stream: stream, startPosition: 0)
                self.prefetchRetry = nil
                if self.player.canInsert(item.item, after: currentItem) {
                    self.player.insert(item.item, after: currentItem)
                    UpcomingCovers.load(for: target.track)
                } else {
                    self.prepared[ObjectIdentifier(item.item)] = nil
                }
            } catch {
                if self.prefetchEntryID == target.id { self.prefetchEntryID = nil }
                guard !Task.isCancelled else { return }
                AppLog.error(.playback, "Loading the next track ahead failed: \(error.localizedDescription)")
                // The track loads again when its turn comes, and after a
                // moment without a connection already before that.
                self.failedPrefetchEntryID = target.id
                self.prefetchRetry = error is URLError ? PrefetchRetry(after: self.prefetchRetry) : nil
            }
        }
    }

    private func removeItems(keeping count: Int) {
        for item in player.items().dropFirst(count) {
            player.remove(item)
            prepared[ObjectIdentifier(item)] = nil
        }
    }

    /// Called every 15 seconds while playing.
    private func refreshStalePreparedItem() {
        if let retry = prefetchRetry, retry.isDue(), network.kind != .offline {
            prefetchRetry?.started()
            failedPrefetchEntryID = nil
            prepareNext()
        }
        let items = player.items()
        guard items.count > 1, let next = prepared[ObjectIdentifier(items[1])],
              next.stream.age > Self.maxPreparedAge
        else { return }
        removeItems(keeping: 1)
        prepareNext()
    }

    /// A downloaded track plays from its file, with no request to Tidal.
    private func fetchStream(for track: Track) async throws -> StreamInfo {
        if let file = downloads.fileURL(for: track.id) {
            let formats = downloads.tracks[track.id]?.formats ?? []
            return StreamInfo(
                trackID: track.id, url: file, requestedQuality: settings.downloadQuality, formats: formats,
                presentation: "FULL", previewReason: nil, hasDRM: false, fetchedAt: Date(),
                loudness: downloads.tracks[track.id]?.loudness ?? Loudness()
            )
        }
        let quality = settings.quality(cellular: network.usesCellularQuality)
        let key = StreamKey(userID: auth.session?.userId, trackID: track.id, quality: quality, network: network.kind)
        return try await streams.stream(for: key, fits: { $0.lasts(track.duration) }) { [auth] in
            let token = try await auth.validAccessToken()
            do {
                return try await TidalAPI.stream(id: track.id, quality: quality, token: token)
            } catch TidalError.http(401, _) {
                // Tidal can revoke a token before it expires. Tried once more
                // with a new one.
                auth.invalidate(token: token)
                let fresh = try await auth.validAccessToken()
                return try await TidalAPI.stream(id: track.id, quality: quality, token: fresh)
            }
        }
    }

    private func makeItem(entry: QueueEntry, stream: StreamInfo, startPosition: Double) -> PreparedItem {
        let item = AVPlayerItem(url: stream.url)
        let id = ObjectIdentifier(item)
        let observation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            let itemDuration = item.duration.seconds
            Task { @MainActor in
                self?.itemStatusChanged(id: id, status: status, message: message, duration: itemDuration)
            }
        }
        let preparedItem = PreparedItem(
            entry: entry,
            stream: stream,
            item: item,
            pendingSeek: startPosition > 1 ? startPosition : nil,
            observation: observation
        )
        prepared[id] = preparedItem
        return preparedItem
    }

    private func stopAtEnd() {
        loadTask?.cancel()
        prefetchTask?.cancel()
        prefetchEntryID = nil
        player.pause()
        if player.currentItem != nil { emptiedOnPurpose = true }
        player.removeAllItems()
        prepared.removeAll()
        isPlaying = false
        isLoading = false
        elapsed = 0
        resumePosition = 0
        updateNowPlaying()
    }

    // MARK: - Sessions

    private func beginSession(_ item: PreparedItem, startPosition: Double) {
        let now = Date()
        let newSession = PlaySession(entry: item.entry, stream: item.stream, itemID: ObjectIdentifier(item.item), startPosition: startPosition, startedAt: now)
        session = newSession
        failedPrefetchEntryID = nil
        prefetchRetry = nil
        stream = item.stream
        duration = item.entry.track.duration
        // An item prepared ahead was ready before it became current, so its
        // own length is known already.
        if item.item.status == .readyToPlay {
            let seconds = item.item.duration.seconds
            if seconds.isFinite, seconds > 0 { duration = seconds }
        }
        elapsed = startPosition
        resumePosition = startPosition
        outputRoute = .current

        events.send(.started(PlaybackStart(
            playID: newSession.playID,
            track: item.entry.track,
            context: item.entry.context,
            shuffle: queue.shuffle,
            repeatMode: queue.repeatMode,
            stream: item.stream,
            outputRoute: outputRoute,
            network: network.kind,
            startPosition: startPosition,
            startedAt: now
        )))
        if player.currentItem === item.item, player.timeControlStatus == .playing {
            markPlaying(newSession, at: now)
        }
        loadArtwork(for: item.entry.track)
        if fadeTask == nil { player.volume = levelVolume }
        updateNowPlaying()
    }

    private func markPlaying(_ session: PlaySession, at now: Date) {
        if session.firstAudioAt == nil {
            session.firstAudioAt = now
            if let startTiming { AppLog.note(.playback, startTiming.line(at: now)) }
            startTiming = nil
        }
        if session.playingSince == nil { session.playingSince = now }
        session.state = .playing
    }

    private func endSession(reason: PlaybackEndReason, position: Double? = nil, errorMessage: String? = nil) {
        startTiming = nil
        guard let session else { return }
        let now = Date()
        session.stopClocks(at: now)
        let end = PlaybackEnd(
            playID: session.playID,
            track: session.entry.track,
            reason: reason,
            endPosition: position ?? currentPosition(),
            listenedSeconds: session.listened,
            pausedSeconds: session.paused,
            firstAudioAt: session.firstAudioAt,
            endedAt: now,
            errorMessage: errorMessage
        )
        self.session = nil
        events.send(.ended(end))
    }

    /// Sends a started and an ended event for a track whose stream couldn't be fetched.
    private func recordFailedAttempt(entry: QueueEntry, error: Error) {
        let now = Date()
        let playID = UUID()
        let message = error.localizedDescription
        errorMessage = "Couldn't play \(entry.track.displayTitle): \(message)"
        events.send(.started(PlaybackStart(
            playID: playID,
            track: entry.track,
            context: entry.context,
            shuffle: queue.shuffle,
            repeatMode: queue.repeatMode,
            stream: nil,
            outputRoute: outputRoute,
            network: network.kind,
            startPosition: 0,
            startedAt: now
        )))
        events.send(.ended(PlaybackEnd(
            playID: playID,
            track: entry.track,
            reason: .error,
            endPosition: 0,
            listenedSeconds: 0,
            pausedSeconds: 0,
            firstAudioAt: nil,
            endedAt: now,
            errorMessage: message
        )))
    }

    private func failCurrent(message: String?) {
        errorMessage = "Playback failed: \(message ?? "unknown error")"
        resumePosition = elapsed
        endSession(reason: .error, errorMessage: message)
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    private func currentPosition() -> Double {
        if let session, let item = player.currentItem, ObjectIdentifier(item) == session.itemID {
            // An item that isn't ready, has failed or still has to seek to
            // its start doesn't know the position.
            guard item.status == .readyToPlay, prepared[session.itemID]?.pendingSeek == nil else { return session.lastPosition }
            let seconds = item.currentTime().seconds
            if seconds.isFinite, !seeking { return seconds }
            return session.lastPosition
        }
        return elapsed
    }

    // MARK: - Player observation

    /// The playing position now, read from the player itself, for what
    /// must follow the song closely, such as the lyrics.
    var livePosition: Double { currentPosition() }

    /// A seek whose end never came stops counting after a few seconds, so
    /// the position can't stay stuck.
    private var seeking: Bool {
        guard isSeeking else { return false }
        if Date().timeIntervalSince(seekStarted) > 3 {
            isSeeking = false
            AppLog.error(.playback, "A seek didn't finish in 3 s; following the player's position again")
            return false
        }
        return true
    }

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.timeControlStatusChanged() }
        })
        observations.append(player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.currentItemChanged() }
        })
    }

    private func tick() {
        guard let session, let item = player.currentItem, ObjectIdentifier(item) == session.itemID else { return }
        let seconds = item.currentTime().seconds
        if seconds.isFinite, !seeking, item.status == .readyToPlay, prepared[session.itemID]?.pendingSeek == nil {
            elapsed = seconds
            session.lastPosition = seconds
        }
        if session.state == .loading, player.timeControlStatus == .playing {
            timeControlStatusChanged()
        }
        tickCount += 1
        if tickCount % 30 == 0 { refreshStalePreparedItem() }
        if tickCount % 10 == 0 { savePosition() }
        if seconds.isFinite { checkCrossfade(position: seconds) }
    }

    // MARK: - Crossfade

    /// Called twice a second. About 12 seconds before the fade, a second
    /// player starts on the current track, muted, and gets in step with the
    /// queue player. When the fade starts, the sound moves over to it and
    /// the queue player goes on to the next track. Then the volumes cross.
    private func checkCrossfade(position: Double) {
        let length = Double(settings.crossfadeSeconds)
        guard fadeTask == nil else { return }
        guard length > 0, !isSeeking, !sleepsAtEndOfTrack,
              player.timeControlStatus == .playing,
              let session, let current = prepared[session.itemID],
              duration > length * 2 + 5
        else {
            dropTail()
            return
        }
        let items = player.items()
        guard items.count > 1, let next = prepared[ObjectIdentifier(items[1])] else {
            dropTail()
            return
        }
        if !settings.crossfadeWithinAlbums,
           let album = current.entry.track.album?.id, album == next.entry.track.album?.id {
            dropTail()
            return
        }
        let remaining = duration - position
        if tail?.item !== current.item || remaining > length + 20 {
            dropTail()
        }
        if tail == nil, remaining <= length + 12, remaining > length {
            tail = CrossfadeTail(url: current.stream.url, following: current.item)
        }
        // A little later when the two aren't in step yet.
        if remaining <= length, let tail, tail.isInStep || remaining < length - min(1.5, length / 2) {
            startCrossfade(tail: tail, length: min(length, max(remaining, 0.5)))
        }
    }

    private func startCrossfade(tail: CrossfadeTail, length: Double) {
        let mainPlayer = player
        // One that still loads or is far off would be heard as a jump. The
        // next track then follows without a fade.
        guard tail.isPlaying, abs(tail.offset) < 0.15 else {
            cancelCrossfade()
            return
        }
        tail.letGo()
        fadeTask = Task { [weak self] in
            // The old track keeps its level; the new one fades up to its own.
            guard let tailLevel = self?.levelVolume else { return }
            // Both play the same sound now, so it moves over in a tenth of
            // a second, without a gap.
            for step in 1...5 {
                let share = Float(step) / 5
                tail.player.volume = tailLevel * share
                mainPlayer.volume = tailLevel * (1 - share)
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled else { return }
            }
            guard let self, self.tail === tail else { return }
            guard mainPlayer.currentItem === tail.item, mainPlayer.items().count > 1 else {
                self.cancelCrossfade()
                return
            }
            // The queue player moves on as if the track had ended, so
            // currentItemChanged ends the old play and starts the next.
            mainPlayer.advanceToNextItem()

            let steps = max(1, Int(length * 20))
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                let progress = Double(step) / Double(steps)
                // Equal power curves keep the loudness even through the fade.
                mainPlayer.volume = Float(sin(progress * .pi / 2)) * self.levelVolume
                tail.player.volume = Float(cos(progress * .pi / 2)) * tailLevel
            }
            self.finishCrossfade()
        }
    }

    private func finishCrossfade() {
        fadeTask = nil
        player.volume = levelVolume
        dropTail()
    }

    /// Stops a running fade at once, for example when the user skips or pauses.
    private func cancelCrossfade() {
        fadeTask?.cancel()
        fadeTask = nil
        player.volume = levelVolume
        dropTail()
    }

    private func dropTail() {
        tail?.stop()
        tail = nil
    }

    private func timeControlStatusChanged() {
        let status = player.timeControlStatus
        let now = Date()
        isBuffering = status == .waitingToPlayAtSpecifiedRate && player.currentItem != nil
        if !(status == .paused && isLoading) {
            isPlaying = status != .paused
        }
        // Paused by iOS, such as when headphones are unplugged.
        if status == .paused, fadeTask == nil { dropTail() }
        defer { updateNowPlaying() }
        guard let session, let item = player.currentItem, ObjectIdentifier(item) == session.itemID else { return }
        let position = currentPosition()

        switch status {
        case .playing:
            switch session.state {
            case .paused:
                if let pausedSince = session.pausedSince { session.paused += max(0, now.timeIntervalSince(pausedSince)) }
                session.pausedSince = nil
                events.send(.resumed(playID: session.playID, position: position, at: now))
            case .buffering:
                if session.bufferingReported {
                    events.send(.bufferingEnded(playID: session.playID, position: position, at: now))
                }
            case .loading, .playing:
                break
            }
            session.bufferingReported = false
            markPlaying(session, at: now)

        case .paused:
            guard session.state == .playing || session.state == .buffering else { return }
            session.stopClocks(at: now)
            if session.state == .buffering, session.bufferingReported {
                events.send(.bufferingEnded(playID: session.playID, position: position, at: now))
            }
            session.bufferingReported = false
            session.state = .paused
            session.pausedSince = now
            events.send(.paused(playID: session.playID, position: position, at: now))

        case .waitingToPlayAtSpecifiedRate:
            switch session.state {
            case .playing:
                session.stopClocks(at: now)
                session.state = .buffering
                if !isSeeking {
                    session.bufferingReported = true
                    events.send(.bufferingStarted(playID: session.playID, position: position, at: now))
                }
            case .paused:
                if let pausedSince = session.pausedSince { session.paused += max(0, now.timeIntervalSince(pausedSince)) }
                session.pausedSince = nil
                session.state = .buffering
                events.send(.resumed(playID: session.playID, position: position, at: now))
            case .loading, .buffering:
                break
            }

        @unknown default:
            break
        }
    }

    private func currentItemChanged() {
        let live = Set(player.items().map { ObjectIdentifier($0) })
        prepared = prepared.filter { live.contains($0.key) }

        guard let item = player.currentItem else {
            if emptiedOnPurpose {
                emptiedOnPurpose = false
                return
            }
            // The queue player ran out of items.
            guard !isLoading, queue.current != nil else { return }
            endSession(reason: .finished, position: duration)
            pauseIfSleepingAtEndOfTrack()
            if let index = queue.nextIndex(automatic: true), !(queue.repeatMode == .off && index == queue.currentIndex) {
                // The next track wasn't prepared in time, so load it now. It
                // stays paused when the sleep timer paused at the track's end.
                if index == queue.currentIndex { useUpRepeatOnce() }
                queue.setCurrent(index)
                loadCurrent(at: 0, autoPlay: !userPaused)
            } else if !continueWithAutoplay(autoPlay: !userPaused) {
                // Or the empty player counts as waiting to play.
                player.pause()
                isPlaying = false
                elapsed = 0
                resumePosition = 0
                updateNowPlaying()
                savePosition()
            }
            return
        }
        emptiedOnPurpose = false
        let id = ObjectIdentifier(item)
        guard id != session?.itemID, let next = prepared[id] else { return }
        let isReplay = queue.current?.id == next.entry.id
        if let session, recoveringItemID == session.itemID || isLoading {
            // The queue player dropped a failed track that was being loaded again.
            loadTask?.cancel()
            isLoading = false
            recoveringItemID = nil
            endSession(reason: .error, position: currentPosition(), errorMessage: "The stream stopped")
        } else {
            // The queue player moved on by itself, so the previous track finished.
            endSession(reason: .finished, position: duration)
        }
        if let index = queue.index(of: next.entry.id) {
            queue.setCurrent(index)
        }
        if isReplay { useUpRepeatOnce() }
        beginSession(next, startPosition: 0)
        prepareNext()
        // This change can arrive before the end notification of the track
        // that finished, so the sleep timer is checked here too.
        pauseIfSleepingAtEndOfTrack()
    }

    /// Repeat once has replayed the track, so the queue continues after this play.
    private func useUpRepeatOnce() {
        if queue.repeatMode == .one { queue.repeatMode = .off }
    }

    private func itemStatusChanged(id: ObjectIdentifier, status: AVPlayerItem.Status, message: String?, duration itemDuration: Double) {
        guard let item = prepared[id] else { return }
        switch status {
        case .readyToPlay:
            if let seek = item.pendingSeek {
                item.pendingSeek = nil
                item.item.seek(to: CMTime(seconds: seek, preferredTimescale: 600), completionHandler: nil)
            }
            if session?.itemID == id { startTiming?.becameReady() }
            if session?.itemID == id, itemDuration.isFinite, itemDuration > 0 {
                duration = itemDuration
                updateNowPlaying()
            }
        case .failed:
            itemFailed(id: id, message: message)
        default:
            break
        }
    }

    private func itemFailed(id: ObjectIdentifier, message: String?) {
        guard id != recoveringItemID else { return }
        AppLog.error(.playback, "The player stopped a track: \(message ?? "no reason given")")
        guard let failed = prepared[id] else { return }
        // Or the address that failed would be used again.
        streams.removeAll { $0.trackID == failed.entry.track.id }
        if session?.itemID == id {
            // Expired stream URLs are the usual cause, so fetch a new stream once.
            let now = Date()
            if lastRecoveryAt.map({ now.timeIntervalSince($0) > 30 }) ?? true {
                lastRecoveryAt = now
                recoveringItemID = id
                reloadCurrent(at: currentPosition(), autoPlay: !userPaused)
            } else {
                failCurrent(message: message)
            }
        } else if player.currentItem !== failed.item {
            player.remove(failed.item)
            prepared[id] = nil
            if failed.stream.age > Self.maxPreparedAge {
                // Its address ran out during a long pause, so a new one is
                // fetched, now or when playback goes on. A reload under way
                // does that itself.
                if isPlaying, !isLoading { prepareNext() }
            } else {
                // It loads again when its turn comes.
                failedPrefetchEntryID = failed.entry.id
            }
        }
    }

    private func itemDidPlayToEnd(_ item: AVPlayerItem) {
        guard let session, session.itemID == ObjectIdentifier(item) else { return }
        endSession(reason: .finished, position: duration)
        resumePosition = 0
        pauseIfSleepingAtEndOfTrack()
    }

    /// Pauses once the track that "End of track" waited for has ended.
    private func pauseIfSleepingAtEndOfTrack() {
        guard sleepsAtEndOfTrack else { return }
        sleepsAtEndOfTrack = false
        pause()
    }

    // MARK: - Volume levelling

    /// The volume for the playing track from its ReplayGain values, or 1.
    private var levelVolume: Float {
        guard let session else { return 1 }
        let useAlbum: Bool
        switch settings.volumeLevelling {
        case .off: return 1
        case .automatic: useAlbum = session.entry.context.kind == .album
        case .track: useAlbum = false
        }
        return session.stream.loudness.volume(useAlbum: useAlbum) ?? 1
    }

    /// Applies a changed levelling setting to the playing track at once.
    func refreshVolume() {
        if fadeTask == nil { player.volume = levelVolume }
    }

    // MARK: - Autoplay

    /// When the last track of the queue starts, fetches tracks to follow it.
    private func startAutoplayIfNeeded() {
        guard restID == nil, settings.autoplay, network.kind != .offline, queue.repeatMode == .off,
              let current = queue.current, queue.entries.last?.id == current.id,
              autoplaySeedID != current.id, let source = autoplaySource
        else { return }
        autoplaySeedID = current.id
        let recent = Set(queue.entries.suffix(300).map(\.track.id))
        autoplayTask = Task { [weak self] in
            let found: [Track]
            do {
                found = try await source(current.track)
            } catch {
                // Offline for a moment: tried again when the queue runs out.
                if let self, self.autoplaySeedID == current.id { self.autoplaySeedID = nil }
                return false
            }
            guard let self, !Task.isCancelled, self.queue.index(of: current.id) != nil else { return false }
            var seen = recent
            let fresh = found.filter { $0.isStreamable && seen.insert($0.id).inserted }
            guard !fresh.isEmpty else { return false }
            self.queue.append(Array(fresh.prefix(50)), context: PlayContext(kind: .radio, id: nil, name: "Autoplay"))
            self.prepareNext()
            return true
        }
    }

    /// Called when the queue has run out while the rest of its list still
    /// loads. Waits for that and goes on with it, or with Autoplay when
    /// nothing more came. False when nothing loads.
    private func continueWithRest(autoPlay: Bool) -> Bool {
        guard restID != nil, let task = restTask, let last = queue.current else { return false }
        // The last track may still be loading, and must not start now.
        loadTask?.cancel()
        recoveringItemID = nil
        isLoading = true
        isPlaying = autoPlay
        if autoPlay { userPaused = false }
        let load = loadCount
        Task { [weak self] in
            await task.value
            // Not when the user started something else during the wait.
            guard let self, self.queue.current?.id == last.id, self.loadCount == load else { return }
            self.isLoading = false
            let plays = autoPlay && !self.userPaused
            if let next = self.queue.nextIndex(automatic: false), next != self.queue.currentIndex {
                self.queue.setCurrent(next)
                self.loadCurrent(at: 0, autoPlay: plays)
            } else if !self.continueWithAutoplay(autoPlay: plays) {
                self.stopAtEnd()
            }
        }
        return true
    }

    /// Called when the queue has run out. Waits for Autoplay's tracks and
    /// plays the first one. False when Autoplay has nothing to add.
    private func continueWithAutoplay(autoPlay: Bool) -> Bool {
        if continueWithRest(autoPlay: autoPlay) { return true }
        startAutoplayIfNeeded()
        guard let task = autoplayTask, let seed = autoplaySeedID, seed == queue.current?.id else { return false }
        isLoading = true
        isPlaying = autoPlay
        if autoPlay { userPaused = false }
        let load = loadCount
        Task { [weak self] in
            _ = await task.value
            // Not when the user started something else during the wait.
            guard let self, self.queue.current?.id == seed, self.loadCount == load else { return }
            self.isLoading = false
            // A track the user queued during the wait plays too.
            if let next = self.queue.nextIndex(automatic: false), next != self.queue.currentIndex {
                self.queue.setCurrent(next)
                self.loadCurrent(at: 0, autoPlay: autoPlay && !self.userPaused)
            } else {
                self.stopAtEnd()
            }
        }
        return true
    }

    // MARK: - Saving the queue

    nonisolated private static var queueFile: URL {
        URL.applicationSupportDirectory
            .appending(path: "Musa", directoryHint: .isDirectory)
            .appending(path: "queue.json")
    }

    @ObservationIgnored private var savedPosition = SavedPosition()

    /// Writes run one after another, off the main thread.
    private static let queueWrites = DispatchQueue(label: "io.github.tobiazi.musa.queue", qos: .utility)
    /// True while the queue is set from its file, which holds it already.
    @ObservationIgnored private var isRestoringQueue = false

    /// Writes the queue a moment after it changes, so a burst of changes
    /// writes once.
    private func scheduleQueueSave() {
        guard !isRestoringQueue else { return }
        queueSaveTask?.cancel()
        queueSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled else { return }
            self.writeQueue()
        }
    }

    /// Writes a change that still waits, before iOS stops Musa in the
    /// background.
    func saveQueueNow() {
        if queueSaveTask != nil { writeQueue() }
    }

    private func writeQueue() {
        queueSaveTask?.cancel()
        queueSaveTask = nil
        let snapshot = queue
        let file = Self.queueFile
        Self.queueWrites.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Keeps the position in the current track, for the next launch.
    func savePosition() {
        guard let entry = queue.current else {
            savedPosition.clear()
            return
        }
        savedPosition.save(session == nil ? resumePosition : currentPosition(), entry: entry.id)
        sendCheckpoint()
    }

    @ObservationIgnored private var checkpointAt = Date.distantPast

    /// Tells the recorders where the open play stands: when paused, and
    /// every half minute while playing. A play that Musa never ended, as
    /// when iOS closed it in the background, is then still counted.
    private func sendCheckpoint() {
        guard let session, session.firstAudioAt != nil else { return }
        let now = Date()
        guard !isPlaying || now.timeIntervalSince(checkpointAt) >= 30 else { return }
        checkpointAt = now
        let listened = session.listened + (session.playingSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
        let paused = session.paused + (session.pausedSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
        events.send(.checkpoint(PlaybackEnd(
            playID: session.playID,
            track: session.entry.track,
            reason: .stopped,
            endPosition: currentPosition(),
            listenedSeconds: listened,
            pausedSeconds: paused,
            firstAudioAt: session.firstAudioAt,
            endedAt: now,
            errorMessage: nil
        )))
    }

    /// The saved queue, read while the rest of the launch goes on.
    private static var earlyQueue: EarlyLoad<PlayQueue>?

    /// Starts reading the saved queue. MusaApp calls it first of all, and
    /// the player waits for the result when it's made.
    static func startLoadingQueue() {
        earlyQueue = EarlyLoad { MusaPlayer.readQueue() }
    }

    nonisolated private static func readQueue() -> PlayQueue? {
        guard let data = try? Data(contentsOf: queueFile) else { return nil }
        return try? JSONDecoder().decode(PlayQueue.self, from: data)
    }

    /// Puts back the queue of the last launch, paused where it was.
    private func restoreQueue() {
        // Without an early one, as after the first unlock, it's read here.
        let found = Self.earlyQueue?.wait() ?? Self.readQueue()
        Self.earlyQueue = nil
        guard let saved = found, let entry = saved.current else { return }
        isRestoringQueue = true
        queue = saved
        isRestoringQueue = false
        savedPosition.moveOld()
        let position = savedPosition.seconds(in: entry.id)
        // Within the last seconds, the track starts again from the beginning.
        let start = position < entry.track.duration - 5 ? max(position, 0) : 0
        duration = entry.track.duration
        elapsed = start
        resumePosition = start
        userPaused = true
        loadArtwork(for: entry.track)
        updateNowPlaying()
    }

    // MARK: - System integration

    private func observeNotifications() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { self?.itemDidPlayToEnd(item) }
        }
        center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = error?.localizedDescription
            MainActor.assumeIsolated { self?.itemFailed(id: ObjectIdentifier(item), message: message) }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated { self?.handleInterruption(typeValue: typeValue, optionsValue: optionsValue) }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated { self?.handleRouteChange(reasonValue: reasonValue) }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.mediaServicesWereReset() }
        }
        // Started before the first unlock, the saved queue couldn't be read.
        center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.queue.isEmpty else { return }
                self.restoreQueue()
            }
        }
    }

    /// iOS restarted its audio system, and the old player can't play any
    /// more. The track stays, paused where it was.
    private func mediaServicesWereReset() {
        AppLog.error(.playback, "iOS restarted its audio system")
        let position = session?.lastPosition ?? resumePosition
        loadCount += 1
        cancelCrossfade()
        endSession(reason: .stopped, position: position)
        loadTask?.cancel()
        prefetchTask?.cancel()
        prefetchEntryID = nil
        recoveringItemID = nil
        observations.removeAll()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        prepared.removeAll()
        streams.removeAll()
        player = AVQueuePlayer()
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .advance
        configureAudioSession()
        observePlayer()
        emptiedOnPurpose = false
        isSeeking = false
        isPlaying = false
        isLoading = false
        isBuffering = false
        userPaused = true
        elapsed = position
        resumePosition = position
        updateNowPlaying()
        savePosition()
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        } catch {
            errorMessage = "Audio session error: \(error.localizedDescription)"
        }
    }

    private func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func handleInterruption(typeValue: UInt?, optionsValue: UInt?) {
        guard let typeValue, let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            // The system has paused playback. The pause event comes from timeControlStatus.
            cancelCrossfade()
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0)
            if options.contains(.shouldResume), !userPaused, session != nil { resume() }
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reasonValue: UInt?) {
        outputRoute = .current
        guard let reasonValue, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
        // Headphones were unplugged or disconnected. AVPlayer may already have
        // paused by itself, so pause anyway to stop a later interruption from resuming.
        if reason == .oldDeviceUnavailable, queue.current != nil {
            pause()
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            MainActor.assumeIsolated { self?.seek(to: position) }
            return .success
        }
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    /// Hands the lock screen its info with the position and rate as they
    /// are now. Info copied from before holds the position of then, and
    /// iOS would move the slider back to it, as it did each time the
    /// lock screen artwork changed.
    private func publishNowPlaying(_ info: [String: Any]) {
        var info = info
        if queue.current != nil {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentPosition()
            info[MPNowPlayingInfoPropertyPlaybackRate] = player.timeControlStatus == .playing ? 1.0 : 0.0
            if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlaying() {
        guard let entry = queue.current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        let track = entry.track
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.displayTitle,
            MPMediaItemPropertyArtist: lockScreenLine ?? track.artistNames,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentPosition(),
            MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album.title }
        if let lyricArtwork {
            info[MPMediaItemPropertyArtwork] = lyricArtwork
        } else if let artwork, artworkTrackID == track.id {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        if let tallArtwork, tallArtworkTrackID == track.id {
            info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = tallArtwork
        }
        if let index = queue.currentIndex {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.entries.count
        }
        publishNowPlaying(info)
    }

    private func loadArtwork(for track: Track) {
        guard artworkTrackID != track.id else { return }
        artworkTrackID = track.id
        stillTask?.cancel()
        lyricAnimation = .none
        artwork = nil
        lyricLook = nil
        lyricArtwork = nil
        lyricContent = nil
        guard let url = track.coverURL(width: 640) else { return }
        let trackID = track.id
        Task { [weak self] in
            let image = await ImageStore.shared.image(for: url)
            guard let self, self.artworkTrackID == trackID else { return }
            guard let image else {
                self.artworkTrackID = nil
                return
            }
            self.artwork = Self.makeArtwork(image)
            self.updateNowPlaying()
            // Only phones without moving artwork draw the lyrics here.
            guard !LockScreenArt.isSupported else { return }
            let look = await Task.detached(priority: .utility) { LyricArtwork.look(from: image) }.value
            guard self.artworkTrackID == trackID else { return }
            self.lyricLook = look
            // Lines that arrived before the cover get its colour now.
            if let content = self.lyricContent {
                self.lyricContent = nil
                self.setLockScreenLyrics(content, animation: self.lyricAnimation)
            }
        }
    }

    /// Nonisolated, because the system calls the image handler off the main thread.
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// The system asks for the size it shows, so the lines are drawn at that size.
    nonisolated private static func makeLyricArtwork(_ scene: LyricArtwork.Scene) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: CGSize(width: 1200, height: 1200)) { size in
            LyricArtwork.render(scene, size: size)
        }
    }

    /// A still partway through the change from the line before.
    nonisolated private static func makeLyricTransitionArtwork(_ scene: LyricArtwork.Scene, progress: Double) -> MPMediaItemArtwork {
        let handed = Date()
        return MPMediaItemArtwork(boundsSize: CGSize(width: 1200, height: 1200)) { size in
            LockArtLog.note("Still at \(Int(progress * 100)) % asked \(String(format: "%.2f", Date().timeIntervalSince(handed))) s after hand-over")
            return LyricArtwork.renderTransition(scene, progress: progress, size: size)
        }
    }

}

/// An AVPlayerItem with the queue entry and stream it plays.
@MainActor
private final class PreparedItem {
    let entry: QueueEntry
    let stream: StreamInfo
    let item: AVPlayerItem
    var pendingSeek: Double?
    let observation: NSKeyValueObservation

    init(entry: QueueEntry, stream: StreamInfo, item: AVPlayerItem, pendingSeek: Double?, observation: NSKeyValueObservation) {
        self.entry = entry
        self.stream = stream
        self.item = item
        self.pendingSeek = pendingSeek
        self.observation = observation
    }
}

/// One play attempt of one track, with the clocks for listening and paused time.
@MainActor
private final class PlaySession {
    enum State { case loading, playing, paused, buffering }

    let playID = UUID()
    let entry: QueueEntry
    var stream: StreamInfo
    var itemID: ObjectIdentifier
    let startedAt: Date
    var state: State = .loading
    var firstAudioAt: Date?
    var playingSince: Date?
    var pausedSince: Date?
    var bufferingReported = false
    var listened: TimeInterval = 0
    var paused: TimeInterval = 0
    var lastPosition: Double

    init(entry: QueueEntry, stream: StreamInfo, itemID: ObjectIdentifier, startPosition: Double, startedAt: Date) {
        self.entry = entry
        self.stream = stream
        self.itemID = itemID
        self.lastPosition = startPosition
        self.startedAt = startedAt
    }

    /// Adds the running playing or paused time to the totals. Never less
    /// than nothing, as when the phone's clock was set back.
    func stopClocks(at now: Date) {
        if let playingSince {
            listened += max(0, now.timeIntervalSince(playingSince))
            self.playingSince = nil
        }
        if let pausedSince {
            paused += max(0, now.timeIntervalSince(pausedSince))
            self.pausedSince = nil
        }
    }
}
