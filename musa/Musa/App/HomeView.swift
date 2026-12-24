import SwiftUI

/// The last played albums and playlists, then Tidal's mixes and the user's collection.
struct HomeView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(RecentContexts.self) private var recents
    @Environment(MusaPlayer.self) private var player
    @Environment(LibraryState.self) private var library
    @Environment(UpdatesStore.self) private var updates
    @Environment(AppSettings.self) private var settings

    @State private var dailyMixes: [Playlist] = []
    @State private var madeForYou: [Playlist] = []
    @State private var albums: [Album] = []
    @State private var playlists: [Playlist] = []
    @State private var artists: [Artist] = []
    @State private var error: String?
    /// When Home last loaded. Nil until something came from Tidal.
    @State private var loadedAt: Date?
    /// The load that is running.
    @State private var running: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(NetworkMonitor.self) private var network

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                RootHeader(title: greeting)
                    .padding(.horizontal, 20)
                    .padding(.bottom, -16)
                OfflineBanner()
                    .padding(.horizontal, 20)
                ForEach(settings.homeSections.filter { !settings.hiddenHomeSections.contains($0) }) { section in
                    content(of: section)
                }

                if let error {
                    LoadStateRow(isLoading: false, error: error) {
                        Task { await load() }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .rootTitle(greeting)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Route.updates) {
                    Image(systemName: updates.unseenCount > 0 ? "bell.badge" : "bell")
                        .symbolRenderingMode(updates.unseenCount > 0 ? .multicolor : .monochrome)
                }
                .accessibilityLabel(updates.unseenCount > 0 ? "Updates, \(updates.unseenCount) new" : "Updates")
            }
        }
        .task {
            if loadedAt == nil { showSaved() }
            await loadIfStale()
        }
        // The five tabs stay alive, so nothing else loads Home again while
        // Musa stays open.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await loadIfStale() } }
        }
        .onChange(of: network.kind) { old, new in
            if old == .offline, new != .offline { Task { await loadIfStale() } }
        }
        .refreshable { await load() }
    }

    /// One part of Home. Nothing while it's empty.
    @ViewBuilder private func content(of section: HomeSection) -> some View {
        switch section {
        case .recent:
            let items = gridItems
            if !items.isEmpty {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(items) { item in
                        NavigationLink(value: item.route) {
                            HomeTile(imageURL: item.cover?.url(width: 160), title: item.name, isPlaying: isPlaying(item))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        case .mixes:
            if !dailyMixes.isEmpty {
                Carousel(title: section.title) {
                    ForEach(dailyMixes) { mix in
                        playlistCard(mix)
                    }
                }
            }
        case .madeForYou:
            if !madeForYou.isEmpty {
                Carousel(title: section.title) {
                    ForEach(madeForYou) { mix in
                        playlistCard(mix)
                    }
                }
            }
        case .likedAlbums:
            if !albums.isEmpty {
                Carousel(title: section.title) {
                    ForEach(albums) { album in
                        NavigationLink(value: Route.album(album.ref)) {
                            CoverCard(imageURL: album.cover?.url(width: 320), title: album.title, subtitle: album.artistNames)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        case .artists:
            if !artists.isEmpty {
                Carousel(title: section.title) {
                    ForEach(artists) { artist in
                        NavigationLink(value: Route.artist(artist.ref)) {
                            CoverCard(imageURL: artist.picture?.url(width: 320), title: artist.name, circle: true, width: 120)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Up to 6 recently played albums and playlists, topped up from the collection.
    private var gridItems: [RecentItem] {
        var items = Array(recents.items.prefix(6))
        var seen = Set(items.map(\.id))
        let fillers = playlists.map {
            RecentItem(kind: .playlist, itemID: $0.id, name: $0.name, cover: $0.cover, playedAt: .distantPast)
        } + albums.map {
            RecentItem(kind: .album, itemID: $0.id, name: $0.title, cover: $0.cover, playedAt: .distantPast)
        }
        for filler in fillers where items.count < 6 && !seen.contains(filler.id) {
            items.append(filler)
            seen.insert(filler.id)
        }
        return items
    }

    private func isPlaying(_ item: RecentItem) -> Bool {
        guard let context = player.current?.context else { return false }
        return context.id == item.itemID && context.kind.rawValue == item.kind.rawValue
    }

    private func playlistCard(_ playlist: Playlist) -> some View {
        NavigationLink(value: Route.playlist(playlist)) {
            CoverCard(imageURL: playlist.cover?.url(width: 320), title: playlist.name, subtitle: playlist.description)
        }
        .buttonStyle(.plain)
    }

    private var greeting: String {
        let time = switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        case 18..<23: "Good evening"
        default: "Good night"
        }
        guard settings.greetsByName, let name = library.displayName, !name.isEmpty else { return time }
        return "\(time), \(name)"
    }

    /// What Home showed last time, so it opens at once and offline.
    private struct Saved: Codable {
        var dailyMixes: [Playlist]
        var madeForYou: [Playlist]
        var albums: [Album]
        var playlists: [Playlist]
        var artists: [Artist]
    }

    private static let cacheKey = "home"

    private func showSaved() {
        guard let saved = DiskCache.load(Saved.self, key: Self.cacheKey) else { return }
        dailyMixes = saved.dailyMixes
        madeForYou = saved.madeForYou
        albums = saved.albums
        playlists = saved.playlists
        artists = saved.artists
    }

    /// Runs on its own task, so opening a page doesn't throw the answers
    /// away. A second caller waits for the load that is running.
    private func load() async {
        if let running { return await running.value }
        let task = Task {
            await loadSections()
            running = nil
        }
        running = task
        await task.value
    }

    /// Loads every section. A section that fails keeps what it showed.
    private func loadSections() async {
        let account = DiskCache.account
        error = nil
        async let daily = try? catalog.mixes(.daily)
        async let discovery = try? catalog.mixes(.discovery)
        async let newReleases = try? catalog.mixes(.newReleases)
        async let likedAlbums = try? catalog.favoriteAlbums(cursor: nil)
        async let collection = try? catalog.collectionPlaylists(cursor: nil)
        async let likedArtists = try? catalog.favoriteArtists(cursor: nil)

        let loadedDaily = await daily
        let loadedDiscovery = await discovery
        let loadedNewReleases = await newReleases
        let loadedAlbums = await likedAlbums
        let loadedPlaylists = await collection
        let loadedArtists = await likedArtists

        // Another account logged in meanwhile.
        guard DiskCache.account == account else { return }

        if let loadedDaily { dailyMixes = loadedDaily }
        if let loadedDiscovery, let loadedNewReleases {
            madeForYou = loadedDiscovery + loadedNewReleases
        } else if madeForYou.isEmpty {
            madeForYou = (loadedDiscovery ?? []) + (loadedNewReleases ?? [])
        }
        if let loadedAlbums { albums = Array(loadedAlbums.items.prefix(12)) }
        if let loadedPlaylists { playlists = loadedPlaylists.items }
        if let loadedArtists { artists = Array(loadedArtists.items.prefix(12)) }

        let anyLoaded = loadedDaily != nil || loadedDiscovery != nil || loadedNewReleases != nil
            || loadedAlbums != nil || loadedPlaylists != nil || loadedArtists != nil
        if anyLoaded {
            let saved = Saved(dailyMixes: dailyMixes, madeForYou: madeForYou, albums: albums, playlists: playlists, artists: artists)
            DiskCache.saveLater(saved, key: Self.cacheKey, account: account)
        } else if dailyMixes.isEmpty, madeForYou.isEmpty, albums.isEmpty, playlists.isEmpty, artists.isEmpty {
            error = "Couldn't load Home from Tidal. Check the connection and try again."
        }
        if anyLoaded { loadedAt = Date() }
    }

    /// Loads Home when it's over an hour old, or never loaded.
    private func loadIfStale() async {
        // At launch the page and the opening app both ask.
        if running == nil, loadedAt.map({ Date().timeIntervalSince($0) > 3600 }) ?? true { await load() }
        await updates.refreshIfStale()
    }
}
