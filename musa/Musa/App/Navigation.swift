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
    case recentlyPlayed
    case browseModule(BrowseModuleRef)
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
    /// The track whose credits sheet shows.
    var credits: Track?
    /// The page whose tracks are being selected. The dock shows the
    /// selection's actions in place of the mini player meanwhile.
    var activeSelection: TrackSelection? {
        didSet {
            // The dock shows one selection, so another tab's ends here.
            if let oldValue, oldValue !== activeSelection, oldValue.isActive { oldValue.end() }
        }
    }

    init() {
        // Pages opened with another account's login may be its own playlists.
        AccountData.onChange { [weak self] in self?.closePages() }
    }

    /// Goes back to every tab's first screen and closes the sheets.
    func closePages() {
        statsPath = []
        libraryPath = []
        homePath = []
        searchPath = []
        showsNowPlaying = false
        addToPlaylist = nil
        credits = nil
        activeSelection = nil
    }

    /// Tabs whose first screen is showing. Swiping between tabs only works there,
    /// so it doesn't fight the back swipe or the rows' swipe actions.
    var visibleRoots: Set<AppTab> = []
    /// Which copy of a tab's first screen appeared last. Tapping Settings
    /// again builds its screen anew, and the new copy appears before the old
    /// one disappears.
    @ObservationIgnored private var rootCopies: [AppTab: UUID] = [:]

    func rootAppeared(_ tab: AppTab, copy: UUID) {
        rootCopies[tab] = copy
        visibleRoots.insert(tab)
    }

    func rootDisappeared(_ tab: AppTab, copy: UUID) {
        guard rootCopies[tab] == copy else { return }
        visibleRoots.remove(tab)
    }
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
            case .recentlyPlayed: RecentlyPlayedView()
            case let .browseModule(module): BrowseModuleView(module: module)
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
    @State private var copy = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { navigation.rootAppeared(tab, copy: copy) }
            .onDisappear { navigation.rootDisappeared(tab, copy: copy) }
    }
}

// MARK: - Tidal links

/// A link to something in Tidal, such as https://tidal.com/browse/album/123,
/// listen.tidal.com/track/456, or musa://playlist/abc. `musa://open?url=`
/// wraps any of these, for a shortcut in the share sheet.
enum TidalLink: Equatable {
    case track(String)
    case album(String)
    case artist(String)
    case playlist(String)
    case mix(String)
    /// A link.tidal.com short link, which redirects to one of the others.
    case short(URL)

    init?(url: URL) {
        guard let link = Self.parse(url) else { return nil }
        self = link
    }

    /// Finds a link in typed or pasted text.
    init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard lower.contains("tidal.com") || lower.hasPrefix("musa://") else { return nil }
        let candidate = lower.hasPrefix("http") || lower.hasPrefix("musa://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate), let link = Self.parse(url) else { return nil }
        self = link
    }

    private static func parse(_ url: URL) -> TidalLink? {
        if url.scheme == "musa", url.host == "open",
           let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?
               .queryItems?.first(where: { $0.name == "url" })?.value,
           let innerURL = URL(string: inner) {
            return parse(innerURL)
        }
        let host = url.host?.lowercased() ?? ""
        var parts = url.pathComponents.filter { $0 != "/" }
        if url.scheme == "musa" {
            // musa://album/123: the kind is the host.
            parts.insert(host, at: 0)
        } else {
            guard host == "tidal.com" || host.hasSuffix(".tidal.com") else { return nil }
            if host == "link.tidal.com" { return .short(url) }
        }
        // tidal.com/browse/album/123 and tidal.com/album/123/u both occur.
        parts.removeAll { $0 == "browse" }
        // album/1/track/2 is a track on its album, so the track is played.
        if let index = parts.firstIndex(where: { $0.lowercased() == "track" }), index + 1 < parts.count {
            return .track(parts[index + 1])
        }
        for (index, part) in parts.enumerated() where index + 1 < parts.count {
            let id = parts[index + 1]
            switch part.lowercased() {
            case "track": return .track(id)
            case "album": return .album(id)
            case "artist": return .artist(id)
            case "playlist": return .playlist(id)
            case "mix": return .mix(id)
            default: continue
            }
        }
        return nil
    }
}

extension AppNavigation {
    /// Opens a Tidal link: a page for albums, artists and playlists, and
    /// plays a track.
    func open(_ link: TidalLink, catalog: TidalCatalog, player: MusaPlayer) async {
        do {
            switch link {
            case let .track(id):
                let track = try await catalog.track(id: id)
                guard track.isStreamable else {
                    showToast("Tidal can't play \(track.title).")
                    return
                }
                player.play([track], context: PlayContext(kind: .queue, id: nil, name: "Shared link"))
                showsNowPlaying = true
            case let .album(id):
                let album = try await catalog.album(id: id)
                open(Route.album(album.ref))
            case let .artist(id):
                let artist = try await catalog.artist(id: id)
                open(Route.artist(artist.ref))
            case let .playlist(id):
                let playlist = try await catalog.playlist(id: id)
                open(Route.playlist(playlist))
            case .mix:
                showToast("Musa can't open Tidal mix links.")
            case let .short(url):
                // The short link redirects to the real one.
                var request = URLRequest(url: url)
                request.httpMethod = "HEAD"
                let (_, response) = try await URLSession.shared.data(for: request)
                if let final = response.url, final != url, let resolved = TidalLink(url: final) {
                    await open(resolved, catalog: catalog, player: player)
                } else {
                    showToast("Musa couldn't read that link.")
                }
            }
        } catch {
            showToast("Couldn't open the link: \(error.localizedDescription)")
        }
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
            .musaPage()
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
