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
}

enum AppTab: Hashable {
    case home, search, library, settings
}

/// The selected tab, each tab's navigation path and the Now Playing sheet.
@MainActor
@Observable
final class AppNavigation {
    var tab: AppTab = .home
    var homePath: [Route] = []
    var searchPath: [Route] = []
    var libraryPath: [Route] = []
    var showsNowPlaying = false

    /// Opens a detail screen in the current tab, or in Library when Settings is open.
    func open(_ route: Route) {
        showsNowPlaying = false
        switch tab {
        case .home:
            homePath.append(route)
        case .search:
            searchPath.append(route)
        case .library:
            libraryPath.append(route)
        case .settings:
            tab = .library
            libraryPath.append(route)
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
            }
        }
    }
}
