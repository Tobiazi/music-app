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
    @State private var catalog: TidalCatalog
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let auth = TidalAuth()
        let settings = AppSettings()
        let network = NetworkMonitor()
        let player = MusaPlayer(auth: auth, settings: settings, network: network)
        _auth = State(initialValue: auth)
        _settings = State(initialValue: settings)
        _network = State(initialValue: network)
        _player = State(initialValue: player)
        _reporter = State(initialValue: TidalPlayReporter(auth: auth, settings: settings, events: player.events))
        _catalog = State(initialValue: TidalCatalog(auth: auth))
        _recents = State(initialValue: RecentContexts(events: player.events))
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
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reporter.flush() }
        }
    }
}
