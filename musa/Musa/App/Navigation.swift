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
    case downloads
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
    /// Goes up when Search should focus its field and bring up the keyboard.
    var searchFocusRequest = 0
    /// Goes up when Settings should go back to its first screen.
    private(set) var settingsRootID = 0

    /// A short message at the top of the screen, such as "Added to Road trip".
    private(set) var toast: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    /// The screen showing, such as "home > album 123 | nowPlaying", for
    /// recorded sessions.
    var screenDescription: String {
        let path: [Route] = switch tab {
        case .stats: statsPath
        case .library: libraryPath
        case .home: homePath
        case .search: searchPath
        case .settings: []
        }
        var text = ([tab.rawValue] + path.map(Self.describe)).joined(separator: " > ")
        if showsNowPlaying { text += " | nowPlaying" }
        if addToPlaylist != nil { text += " | addToPlaylist" }
        return text
    }

    private static func describe(_ route: Route) -> String {
        switch route {
        case let .album(album): "album \(album.id)"
        case let .artist(artist): "artist \(artist.id)"
        case let .playlist(playlist): "playlist \(playlist.id)"
        default: String(describing: route)
        }
    }

    var canSwipeTabs: Bool {
        visibleRoots.contains(tab) && !(tab == .search && searchLocksPaging)
    }

    /// Opens a detail screen in the current tab. Settings has no detail
    /// screens, so it opens in Library.
    func open(_ route: Route) {
        showsNowPlaying = false
        switch tab {
        case .stats: push(route, onto: &statsPath)
        case .library: push(route, onto: &libraryPath)
        case .home: push(route, onto: &homePath)
        case .search: push(route, onto: &searchPath)
        case .settings:
            tab = .library
            push(route, onto: &libraryPath)
        }
    }

    /// Opening the page that is already showing, such as by tapping the mini
    /// player's cover again, leaves the path as it is.
    private func push(_ route: Route, onto path: inout [Route]) {
        guard path.last != route else { return }
        path.append(route)
    }

    /// Tapping the selected tab again goes back to its first screen. On
    /// Search's first screen, it brings up the keyboard instead.
    func reselect(_ tab: AppTab) {
        if tab == .search, searchPath.isEmpty {
            searchFocusRequest += 1
        } else {
            popToRoot(tab)
        }
    }

    /// Goes back to a tab's first screen.
    func popToRoot(_ tab: AppTab) {
        switch tab {
        case .stats: statsPath = []
        case .library: libraryPath = []
        case .home: homePath = []
        case .search: searchPath = []
        case .settings: settingsRootID += 1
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
            case .downloads: DownloadsView()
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

// MARK: - Page titles

/// The big title at the top of a tab's first screen. The system's large title
/// sat against the screen's left edge inside the tab pager, so the pages draw
/// their own and keep the bar's title small.
struct RootHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.largeTitle.bold())
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// Goes on the scroll view of a tab's first screen, which shows a
    /// `RootHeader` at its top. The bar shows the small title once the
    /// header has scrolled away.
    func rootTitle(_ title: String) -> some View {
        modifier(RootTitleModifier(title: title))
    }
}

private struct RootTitleModifier: ViewModifier {
    let title: String
    @State private var scrolled = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 44
            } action: { _, isScrolled in
                scrolled = isScrolled
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .opacity(scrolled ? 1 : 0)
                        .animation(.easeInOut(duration: 0.2), value: scrolled)
                }
            }
    }
}
