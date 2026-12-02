import SwiftUI

@main
struct MusaApp: App {
    @State private var auth: TidalAuth
    @State private var settings: AppSettings
    @State private var network: NetworkMonitor
    @State private var player: MusaPlayer
    @State private var reporter: TidalPlayReporter
    @State private var navigation = AppNavigation()
    private let catalog: TidalCatalog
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
        catalog = TidalCatalog(auth: auth)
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
                .environment(\.catalog, catalog)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reporter.flush() }
        }
    }
}

private struct CatalogKey: EnvironmentKey {
    static let defaultValue: TidalCatalog? = nil
}

extension EnvironmentValues {
    /// The v2 API client. Set once in MusaApp.
    var catalog: TidalCatalog {
        get {
            guard let catalog = self[CatalogKey.self] else { fatalError("The catalog isn't in the environment.") }
            return catalog
        }
        set { self[CatalogKey.self] = newValue }
    }
}
