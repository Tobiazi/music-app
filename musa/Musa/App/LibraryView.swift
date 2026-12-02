import SwiftUI

struct LibraryView: View {
    var body: some View {
        List {
            NavigationLink(value: Route.favoriteTracks) { Label("Tracks", systemImage: "heart") }
            NavigationLink(value: Route.favoriteAlbums) { Label("Albums", systemImage: "square.stack") }
            NavigationLink(value: Route.favoriteArtists) { Label("Artists", systemImage: "music.mic") }
            NavigationLink(value: Route.playlists) { Label("Playlists", systemImage: "music.note.list") }
        }
        .navigationTitle("Library")
    }
}

struct FavoriteTracksView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @State private var loader = PagedLoader<Track> { catalog, cursor in
        try await catalog.favoriteTracks(cursor: cursor)
    }

    var body: some View {
        List {
            Section {
                PlayButtons(isDisabled: loader.items.isEmpty) {
                    Task { await playAll(shuffle: false) }
                } shuffle: {
                    Task { await playAll(shuffle: true) }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                ForEach(Array(loader.items.enumerated()), id: \.offset) { index, track in
                    TrackRow(track: track, context: .favorites) {
                        player.play(loader.items, context: .favorites, startAt: index)
                    }
                    .onAppear { loader.loadMoreIfNeeded(at: index, catalog) }
                }
                LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                    Task { await loader.reload(catalog) }
                }
            }
        }
        .navigationTitle("Tracks")
        .task { await loader.loadFirst(catalog) }
        .refreshable { await loader.reload(catalog) }
    }

    private func playAll(shuffle: Bool) async {
        await loader.loadAll(catalog)
        player.play(loader.items, context: .favorites, startAt: shuffle ? nil : 0, shuffle: shuffle)
    }
}

struct FavoriteAlbumsView: View {
    @Environment(TidalCatalog.self) private var catalog
    @State private var loader = PagedLoader<Album> { catalog, cursor in
        try await catalog.favoriteAlbums(cursor: cursor)
    }

    var body: some View {
        List {
            ForEach(Array(loader.items.enumerated()), id: \.element.id) { index, album in
                NavigationLink(value: Route.album(album.ref)) { AlbumRow(album: album) }
                    .onAppear { loader.loadMoreIfNeeded(at: index, catalog) }
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task { await loader.reload(catalog) }
            }
        }
        .navigationTitle("Albums")
        .task { await loader.loadFirst(catalog) }
        .refreshable { await loader.reload(catalog) }
    }
}

struct FavoriteArtistsView: View {
    @Environment(TidalCatalog.self) private var catalog
    @State private var loader = PagedLoader<Artist> { catalog, cursor in
        try await catalog.favoriteArtists(cursor: cursor)
    }

    var body: some View {
        List {
            ForEach(Array(loader.items.enumerated()), id: \.element.id) { index, artist in
                NavigationLink(value: Route.artist(artist.ref)) { ArtistRow(artist: artist) }
                    .onAppear { loader.loadMoreIfNeeded(at: index, catalog) }
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task { await loader.reload(catalog) }
            }
        }
        .navigationTitle("Artists")
        .task { await loader.loadFirst(catalog) }
        .refreshable { await loader.reload(catalog) }
    }
}

/// The user's own playlists and the favorited ones, in two sections.
struct PlaylistsView: View {
    @Environment(TidalCatalog.self) private var catalog
    @State private var loader = PagedLoader<Playlist> { catalog, cursor in
        try await catalog.collectionPlaylists(cursor: cursor)
    }
    @State private var ownIDs: Set<String>?

    var body: some View {
        List {
            let own = loader.items.filter { ownIDs?.contains($0.id) ?? false }
            let saved = loader.items.filter { !(ownIDs?.contains($0.id) ?? false) }
            if !own.isEmpty {
                Section("Your playlists") {
                    ForEach(own) { playlist in
                        NavigationLink(value: Route.playlist(playlist)) { PlaylistRow(playlist: playlist) }
                    }
                }
            }
            if !saved.isEmpty {
                Section(ownIDs == nil ? "Playlists" : "Saved playlists") {
                    ForEach(saved) { playlist in
                        NavigationLink(value: Route.playlist(playlist)) { PlaylistRow(playlist: playlist) }
                    }
                }
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task { await load() }
            }
        }
        .navigationTitle("Playlists")
        .task { await load() }
        .refreshable { await load(force: true) }
    }

    private func load(force: Bool = false) async {
        if force { await loader.reload(catalog) }
        let idsTask = Task { try? await catalog.ownPlaylistIDs() }
        await loader.loadAll(catalog)
        if let found = await idsTask.value { ownIDs = found }
    }
}
