import Observation
import SwiftUI

/// A detail screen. The summary values fill the header while the full data loads.
enum Route: Hashable {
    case album(AlbumRef)
    case artist(ArtistRef)
    case playlist(Playlist)
    case favoriteTracks
    case favoriteAlbums
    case favoriteArtists
    case playlists
    case updates
}

/// The tabs, in the order of the tab bar. The app opens on Home, the first tab.
enum AppTab: String, CaseIterable, Identifiable, Hashable {
    case home, search, library, stats, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stats: "Stats"
        case .library: "Library"
        case .home: "Home"
        case .search: "Search"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .stats: "chart.bar.xaxis"
        case .library: "books.vertical.fill"
        case .home: "house.fill"
        case .search: "magnifyingglass"
        case .settings: "gearshape.fill"
        }
    }
}

/// Tracks to add to a playlist, shown in the Add to playlist sheet.
struct AddToPlaylistRequest: Identifiable {
    let id = UUID()
    let tracks: [Track]
    let title: String
}

/// The selected tab, each tab's navigation path, the sheets and short messages.
@MainActor
@Observable
final class AppNavigation {
    var tab: AppTab = .home
    var statsPath: [Route] = []
    var libraryPath: [Route] = []
    var homePath: [Route] = []
    var searchPath: [Route] = []
    var showsNowPlaying = false
    var addToPlaylist: AddToPlaylistRequest?

    /// Tabs whose first screen is showing. Swiping between tabs only works there,
    /// so it doesn't fight the back swipe or the rows' swipe actions.
    var visibleRoots: Set<AppTab> = []
    /// True while Search shows results, whose rows have their own swipe.
    var searchLocksPaging = false

    /// A short message at the top of the screen, such as "Added to Road trip".
    private(set) var toast: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    var canSwipeTabs: Bool {
        visibleRoots.contains(tab) && !(tab == .search && searchLocksPaging)
    }

    /// Opens a detail screen in the current tab. Settings has no detail
    /// screens, so it opens in Library.
    func open(_ route: Route) {
        showsNowPlaying = false
        switch tab {
        case .stats: statsPath.append(route)
        case .library: libraryPath.append(route)
        case .home: homePath.append(route)
        case .search: searchPath.append(route)
        case .settings:
            tab = .library
            libraryPath.append(route)
        }
    }

    /// Tapping the selected tab again goes back to its first screen.
    func popToRoot(_ tab: AppTab) {
        switch tab {
        case .stats: statsPath = []
        case .library: libraryPath = []
        case .home: homePath = []
        case .search: searchPath = []
        case .settings: break
        }
    }

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}

extension View {
    /// The detail screens that every tab's NavigationStack can show.
    func musaDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case let .album(album): AlbumView(summary: album)
            case let .artist(artist): ArtistView(summary: artist)
            case let .playlist(playlist): PlaylistView(summary: playlist)
            case .favoriteTracks: FavoriteTracksView()
            case .favoriteAlbums: FavoriteAlbumsView()
            case .favoriteArtists: FavoriteArtistsView()
            case .playlists: PlaylistsView()
            case .updates: UpdatesView()
            }
        }
    }

    /// Marks a tab's first screen, so swiping between tabs stops while a
    /// detail screen is pushed on top of it.
    func tabRoot(_ tab: AppTab) -> some View {
        modifier(TabRootModifier(tab: tab))
    }
}

private struct TabRootModifier: ViewModifier {
    let tab: AppTab
    @Environment(AppNavigation.self) private var navigation

    func body(content: Content) -> some View {
        content
            .onAppear { navigation.visibleRoots.insert(tab) }
            .onDisappear { navigation.visibleRoots.remove(tab) }
    }
}
