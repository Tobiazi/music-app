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
    @State private var artworkColors = ArtworkColors()
    @State private var library: LibraryState
    @State private var searchHistory = SearchHistory()
    @State private var lyrics: LyricsController
    @State private var statsConnection: StatsConnection
    @State private var recorder: PlayRecorder
    @State private var trackDetails: TrackDetailsStore
    @State private var catalog: TidalCatalog
    @State private var updates: UpdatesStore
    @State private var downloads: DownloadStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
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
        let statsConnection = StatsConnection()
        _catalog = State(initialValue: catalog)
        _updates = State(initialValue: UpdatesStore(catalog: catalog))
        _recents = State(initialValue: RecentContexts(events: player.events))
        _library = State(initialValue: LibraryState(catalog: catalog))
        _lyrics = State(initialValue: LyricsController(player: player, catalog: catalog, settings: settings))
        _statsConnection = State(initialValue: statsConnection)
        let trackDetails = TrackDetailsStore(catalog: catalog, downloads: downloads)
        _trackDetails = State(initialValue: trackDetails)
        _recorder = State(initialValue: PlayRecorder(events: player.events, settings: settings, connection: statsConnection, details: trackDetails))
        // A downloaded track keeps its details, so its offline plays have them.
        downloads.onTrackSaved = { trackDetails.prefetch([$0]) }
        // Tracks downloaded before Musa kept details.
        trackDetails.prefetch(Array(downloads.tracks.keys))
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
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reporter.flush()
                recorder.flush()
            }
        }
    }
}
