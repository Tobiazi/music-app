import SwiftUI

/// Tidal's "For you" and "Staff picks" sections, for the Search tab before
/// anything is typed. Saved to disk, so they show at once and offline.
@MainActor
@Observable
final class BrowseStore {
    private(set) var modules: [BrowseModule] = []
    private(set) var isLoading = false
    private(set) var error: String?
    @ObservationIgnored private var loadedAt: Date?

    nonisolated private static let cacheKey = "browse"

    /// Reads the saved sections on another thread, for `init` a moment later.
    static func startLoading() -> EarlyLoad<[BrowseModule]> { EarlyLoad { BrowseStore.readSaved() } }

    nonisolated private static func readSaved() -> [BrowseModule]? { DiskCache.load([BrowseModule].self, key: cacheKey) }

    init(early: EarlyLoad<[BrowseModule]>? = nil) {
        let saved: [BrowseModule]? = if let early { early.wait() } else { Self.readSaved() }
        modules = saved ?? []
        AccountData.onChange { [weak self] in self?.forget() }
    }

    /// Another account logged in, and the sections are made for each one.
    private func forget() {
        modules = []
        loadedAt = nil
        error = nil
        isLoading = false
    }

    /// Loads again when the sections are older than an hour.
    func refreshIfStale(_ catalog: TidalCatalog) async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 3600 { return }
        await refresh(catalog)
    }

    /// The account of the running refresh. Set for the whole refresh, also
    /// when modules already show.
    @ObservationIgnored private var refreshing: Int?

    func refresh(_ catalog: TidalCatalog) async {
        let account = DiskCache.account
        guard refreshing != account else { return }
        refreshing = account
        defer { if refreshing == account { refreshing = nil } }
        isLoading = modules.isEmpty
        error = nil
        // On its own task, so opening a page doesn't cut it short.
        let (first, second) = await Task {
            async let forYou = try? catalog.browse(.forYou)
            async let staffPicks = try? catalog.browse(.staffPicks)
            return await (forYou, staffPicks)
        }.value
        guard DiskCache.account == account else { return }
        if let first, let second {
            modules = first + second
            loadedAt = Date()
            DiskCache.saveLater(modules, key: Self.cacheKey, account: account)
        } else if modules.isEmpty {
            // One page is better than none. The next visit loads both again.
            modules = (first ?? []) + (second ?? [])
            if first == nil, second == nil { error = "Couldn't load Browse from Tidal." }
        }
        isLoading = false
    }
}

/// The Browse sections as rows of a List: covers that scroll sideways, or
/// a few track rows.
struct BrowseSections: View {
    let modules: [BrowseModule]

    @Environment(AppNavigation.self) private var navigation
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        ForEach(modules) { module in
            Section {
                if module.showsAsList {
                    let tracks = module.items.compactMap(\.track)
                    let context = PlayContext(kind: .search, id: nil, name: module.title)
                    ForEach(Array(tracks.prefix(5).enumerated()), id: \.offset) { index, track in
                        TrackRow(track: track, context: context) {
                            player.play(tracks, context: context, startAt: index)
                        }
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(module.items) { item in
                                BrowseCard(item: item, items: module.items, context: PlayContext(kind: .search, id: nil, name: module.title))
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowSeparator(.hidden)
                }
            } header: {
                HStack {
                    Text(module.title)
                    Spacer()
                    if module.nextCursor != nil || module.items.count > 5 {
                        Button("Show all") {
                            navigation.open(.browseModule(BrowseModuleRef(id: module.id, title: module.title, layout: module.layout)))
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
            }
        }
    }
}

/// An album, artist, playlist or track as a cover. Buttons rather than
/// navigation links, since a link inside a List row opens with the whole row.
private struct BrowseCard: View {
    let item: BrowseItem
    let items: [BrowseItem]
    let context: PlayContext

    @Environment(AppNavigation.self) private var navigation
    @Environment(MusaPlayer.self) private var player

    var body: some View {
        Button {
            switch item {
            case let .album(album): navigation.open(.album(album.ref))
            case let .artist(artist): navigation.open(.artist(artist.ref))
            case let .playlist(playlist): navigation.open(.playlist(playlist))
            case let .track(track):
                let tracks = items.compactMap(\.track)
                player.play(tracks, context: context, startAt: tracks.firstIndex(of: track) ?? 0)
            }
        } label: {
            switch item {
            case let .album(album):
                CoverCard(imageURL: album.cover?.url(width: 320), title: album.title, subtitle: album.artistNames, width: 140)
            case let .artist(artist):
                CoverCard(imageURL: artist.picture?.url(width: 320), title: artist.name, circle: true, width: 110)
            case let .playlist(playlist):
                CoverCard(imageURL: playlist.cover?.url(width: 320), title: playlist.name, subtitle: playlist.description, width: 140)
            case let .track(track):
                CoverCard(imageURL: track.coverURL(width: 320), title: track.displayTitle, subtitle: track.artistNames, width: 140)
            }
        }
        .buttonStyle(.plain)
        .disabled(item.track?.isStreamable == false)
        .opacity(item.track?.isStreamable == false ? 0.4 : 1)
    }
}

/// Every item of one Browse section.
struct BrowseModuleView: View {
    let module: BrowseModuleRef

    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @State private var loader: PagedLoader<BrowseItem>

    init(module: BrowseModuleRef) {
        self.module = module
        let id = module.id
        _loader = State(initialValue: PagedLoader { catalog, cursor in
            try await catalog.browseItems(module: id, cursor: cursor)
        })
    }

    private var context: PlayContext {
        PlayContext(kind: .search, id: nil, name: module.title)
    }

    var body: some View {
        MusaList(rows: .page) {
            let tracks = loader.items.compactMap(\.track)
            ForEach(Array(loader.items.enumerated()), id: \.element.id) { index, item in
                row(item, tracks: tracks)
                    .onAppear { loader.loadMoreIfNeeded(at: index, catalog) }
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task { await loader.reload(catalog) }
            }
        }
        .listStyle(.plain)
        .navigationTitle(module.title)
        .toolbar {
            let tracks = loader.items.compactMap(\.track)
            if !tracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        player.play(tracks, context: context, startAt: nil, shuffle: true)
                    } label: {
                        Image(systemName: "shuffle")
                    }
                    .accessibilityLabel("Shuffle")
                }
            }
        }
        .task { await loader.loadFirst(catalog) }
        .refreshable { await loader.reload(catalog) }
    }

    @ViewBuilder private func row(_ item: BrowseItem, tracks: [Track]) -> some View {
        switch item {
        case let .track(track):
            TrackRow(track: track, context: context) {
                player.play(tracks, context: context, startAt: tracks.firstIndex(of: track) ?? 0)
            }
        case let .album(album):
            NavigationLink(value: Route.album(album.ref)) { AlbumRow(album: album) }
        case let .artist(artist):
            NavigationLink(value: Route.artist(artist.ref)) { ArtistRow(artist: artist) }
        case let .playlist(playlist):
            NavigationLink(value: Route.playlist(playlist)) { PlaylistRow(playlist: playlist) }
        }
    }
}
