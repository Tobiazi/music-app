import SwiftUI

@main
struct MusaApp: App {
    @State private var auth: TidalAuth
    @State private var settings: AppSettings
    @State private var network: NetworkMonitor
    @State private var player: MusaPlayer
    @State private var reporter: TidalPlayReporter
    @State private var navigation = AppNavigation()
    @State private var recents: RecentContexts
    @State private var artworkColors: ArtworkColors
    @State private var library: LibraryState
    @State private var searchHistory: SearchHistory
    @State private var lyrics: LyricsController
    @State private var statsConnection: StatsConnection
    @State private var recorder: PlayRecorder
    @State private var trackDetails: TrackDetailsStore
    @State private var catalog: TidalCatalog
    @State private var updates: UpdatesStore
    @State private var downloads: DownloadStore
    @State private var sessionRecorder: SessionRecorder
    @State private var logUploader: LogUploader
    @State private var history: PlayHistory
    @State private var browse: BrowseStore
    @State private var downloadLyricClips: DownloadLyricClips
    @Environment(\.scenePhase) private var scenePhase

    init() {
        LaunchTime.begin()
        // Saved files are read on other threads from here on. Each store
        // below waits only for its own file.
        MusaPlayer.startLoadingQueue()
        DownloadStore.startLoading()
        let savedDetails = TrackDetailsStore.startLoading()
        let savedColors = ArtworkColors.startLoading()
        let savedUpdates = UpdatesStore.startLoading()
        let savedBrowse = BrowseStore.startLoading()
        // Before any request, so a recorded session or the replay test sees them all.
        NetworkTap.install()
        AppLog.note(.app, "Musa started")
        DiskCache.configureImageCache()
        let auth = TidalAuth()
        let settings = AppSettings()
        let network = NetworkMonitor()
        let downloads = DownloadStore(auth: auth, settings: settings, network: network)
        _downloads = State(initialValue: downloads)
        let player = MusaPlayer(auth: auth, settings: settings, network: network, downloads: downloads)
        _auth = State(initialValue: auth)
        _settings = State(initialValue: settings)
        _network = State(initialValue: network)
        _player = State(initialValue: player)
        _reporter = State(initialValue: TidalPlayReporter(auth: auth, settings: settings, events: player.events))
        let catalog = TidalCatalog(auth: auth)
        // Autoplay continues with the radio mix of the last track.
        player.autoplaySource = { [catalog] track in
            let mix = try await catalog.radio(for: .track, id: track.id)
            var tracks: [Track] = []
            var cursor: String?
            for _ in 0..<3 {
                let page: Page<Track>
                do {
                    page = try await catalog.playlistTracks(id: mix.id, cursor: cursor)
                } catch {
                    // The pages that did load are enough to go on with.
                    if tracks.isEmpty { throw error }
                    break
                }
                tracks += page.items
                guard let next = page.nextCursor else { break }
                cursor = next
            }
            return tracks
        }
        let statsConnection = StatsConnection()
        _history = State(initialValue: PlayHistory(events: player.events))
        _catalog = State(initialValue: catalog)
        _updates = State(initialValue: UpdatesStore(catalog: catalog, early: savedUpdates))
        _recents = State(initialValue: RecentContexts(events: player.events))
        _library = State(initialValue: LibraryState(catalog: catalog))
        let lockArt = LockScreenArt(player: player, catalog: catalog, settings: settings, network: network)
        _lyrics = State(initialValue: LyricsController(
            player: player, catalog: catalog, settings: settings,
            lockArt: lockArt, liveActivity: LyricsLiveActivity()
        ))
        _statsConnection = State(initialValue: statsConnection)
        _sessionRecorder = State(initialValue: SessionRecorder(connection: statsConnection, auth: auth))
        _logUploader = State(initialValue: LogUploader(connection: statsConnection))
        let trackDetails = TrackDetailsStore(catalog: catalog, downloads: downloads, early: savedDetails)
        _trackDetails = State(initialValue: trackDetails)
        _recorder = State(initialValue: PlayRecorder(events: player.events, settings: settings, connection: statsConnection, details: trackDetails))
        // A downloaded track keeps its details, so its offline plays have them.
        let downloadLyricClips = DownloadLyricClips(downloads: downloads, catalog: catalog, settings: settings)
        _downloadLyricClips = State(initialValue: downloadLyricClips)
        downloads.onTrackSaved = {
            trackDetails.prefetch([$0])
            downloadLyricClips.start()
        }
        downloadLyricClips.start()
        // Tracks downloaded before Musa kept details. It can wait until the
        // first page shows.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            trackDetails.prefetch(Array(downloads.tracks.keys))
        }
        // Made here and not as starting values, which are made before the
        // first line of this function.
        _searchHistory = State(initialValue: SearchHistory())
        _browse = State(initialValue: BrowseStore(early: savedBrowse))
        _artworkColors = State(initialValue: ArtworkColors(early: savedColors))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(auth)
                .environment(settings)
                .environment(network)
                .environment(player)
                .environment(reporter)
                .environment(navigation)
                .environment(catalog)
                .environment(recents)
                .environment(artworkColors)
                .environment(library)
                .environment(searchHistory)
                .environment(lyrics)
                .environment(statsConnection)
                .environment(recorder)
                .environment(trackDetails)
                .environment(updates)
                .environment(downloads)
                .environment(sessionRecorder)
                .environment(logUploader)
                .environment(history)
                .environment(browse)
        }
        .onChange(of: scenePhase) { _, phase in
            sessionRecorder.phaseChanged(to: phase)
            AppLog.note(.app, phase == .active ? "Opened" : phase == .background ? "In the background" : "Inactive")
            if phase == .active {
                // One that ran out is replaced now and not at the first tap.
                if auth.isLoggedIn { Task { _ = try? await auth.validAccessToken() } }
                reporter.flush()
                recorder.flush()
                logUploader.send()
            } else if phase == .background {
                player.saveQueueNow()
                player.savePosition()
                logUploader.send()
            }
        }
        .onChange(of: network.pathChanges) { statsConnection.networkChanged() }
    }
}
