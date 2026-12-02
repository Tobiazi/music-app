import SwiftUI

@main
struct MusaApp: App {
    @State private var auth = TidalAuth()
    @State private var player = MusaPlayer()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(auth)
                .environment(player)
        }
    }
}
