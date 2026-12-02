import SwiftUI

/// Shortcuts to the collection, then the user's playlists.
struct LibraryView: View {
    @Environment(TidalCatalog.self) private var catalog
    @State private var playlists = PagedLoader<Playlist> { catalog, cursor in
        try await catalog.collectionPlaylists(cursor: cursor)
    }

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                RootHeader(title: "Library")
                    .padding(.horizontal, 20)
                    .padding(.bottom, -10)
                LazyVGrid(columns: columns, spacing: 10) {
                    shortcut("Liked tracks", systemImage: "heart.fill", route: .favoriteTracks)
                    shortcut("Albums", systemImage: "square.stack.fill", route: .favoriteAlbums)
                    shortcut("Artists", systemImage: "music.mic", route: .favoriteArtists)
                    shortcut("Playlists", systemImage: "music.note.list", route: .playlists)
                    shortcut("Downloads", systemImage: "arrow.down.circle.fill", route: .downloads)
                    shortcut("Updates", systemImage: "bell.fill", route: .updates)
                }
                .padding(.horizontal, 20)

                if !playlists.items.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Recently added playlists")
                            .font(.title3.bold())
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                        ForEach(playlists.items.prefix(12)) { playlist in
                            NavigationLink(value: Route.playlist(playlist)) {
                                PlaylistRow(playlist: playlist)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 20)
                            .rowDivider(leading: 88)
                        }
                    }
                }

                LoadStateRow(isLoading: playlists.isLoading, error: playlists.error) {
                    Task { await playlists.reload(catalog) }
                }
                .padding(.horizontal, 20)
            }
            .padding(.vertical, 8)
        }
        .rootTitle("Library")
        .task { await playlists.loadFirst(catalog) }
        .refreshable { await playlists.reload(catalog) }
    }

    private func shortcut(_ title: String, systemImage: String, route: Route) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 60)
            .contentShape(RoundedRectangle(cornerRadius: 16))
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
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
    @Environment(LibraryState.self) private var library
    @State private var loader = PagedLoader<Artist> { catalog, cursor in
        try await catalog.favoriteArtists(cursor: cursor)
    }

    var body: some View {
        List {
            ForEach(Array(loader.items.enumerated()), id: \.element.id) { index, artist in
                // An artist unfollowed on its page leaves the list at once.
                if library.followedArtistIDs.isEmpty || library.isFollowing(artist.id) {
                    NavigationLink(value: Route.artist(artist.ref)) { ArtistRow(artist: artist) }
                        .onAppear { loader.loadMoreIfNeeded(at: index, catalog) }
                }
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task { await loader.reload(catalog) }
            }
        }
        .navigationTitle("Artists")
        .task { await loader.loadFirst(catalog) }
        // A newly followed artist shows after a reload.
        .onChange(of: library.followedArtistIDs.count) { old, new in
            if new > old { Task { await loader.reload(catalog) } }
        }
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
