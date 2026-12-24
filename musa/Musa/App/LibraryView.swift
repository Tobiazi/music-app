import SwiftUI

/// Shortcuts to the collection, then the user's playlists.
struct LibraryView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(LibraryState.self) private var library
    @State private var playlists = PagedLoader<Playlist> { catalog, cursor in
        try await catalog.collectionPlaylists(cursor: cursor)
    }
    /// The login this page belongs to.
    @State private var account = DiskCache.account

    private static let cacheKey = "library-playlists"

    private let shortcuts: [(title: String, systemImage: String, route: Route)] = [
        ("Liked tracks", "heart.fill", .favoriteTracks),
        ("Recently played", "clock.arrow.circlepath", .recentlyPlayed),
        ("Albums", "square.stack.fill", .favoriteAlbums),
        ("Artists", "music.mic", .favoriteArtists),
        ("Playlists", "music.note.list", .playlists),
        ("Downloads", "arrow.down.circle.fill", .downloads),
        ("Updates", "bell.fill", .updates),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                RootHeader(title: "Library")
                    .padding(.horizontal, 20)
                    .padding(.bottom, -10)
                OfflineBanner()
                    .padding(.horizontal, 20)
                shortcutGrid
                    .padding(.horizontal, 20)

                if !playlists.items.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Recently added playlists")
                            .font(.title3.bold())
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                        // Without playlists deleted or removed here since they loaded.
                        ForEach(playlists.items.filter { !library.knowsSavedPlaylists || library.isSaved(playlistID: $0.id) }.prefix(12)) { playlist in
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

                LoadStateRow(isLoading: playlists.isLoading, error: playlists.items.isEmpty ? playlists.error : nil) {
                    Task { await reload() }
                }
                .padding(.horizontal, 20)
            }
            .padding(.vertical, 8)
        }
        .rootTitle("Library")
        .task {
            guard playlists.items.isEmpty || playlists.isFromCache else { return }
            if playlists.items.isEmpty, let cached = await DiskCache.loadLater([Playlist].self, key: Self.cacheKey),
               !playlists.isComplete {
                playlists.show(cached: cached)
            }
            await reload()
        }
        .onChange(of: library.additions[.playlist]) { _, _ in
            Task { await reload() }
        }
        .refreshable {
            // Also finds playlists saved in another Tidal app.
            async let lists: Void = library.refresh(waitingFor: [.playlists, .ownPlaylists])
            await reload()
            await lists
        }
    }

    /// Two shortcuts a row. An odd last one spans the row.
    private var shortcutGrid: some View {
        VStack(spacing: 10) {
            ForEach(Array(stride(from: 0, to: shortcuts.count, by: 2)), id: \.self) { start in
                HStack(spacing: 10) {
                    shortcut(shortcuts[start])
                    if start + 1 < shortcuts.count {
                        shortcut(shortcuts[start + 1])
                    }
                }
            }
        }
    }

    private func reload() async {
        await playlists.reload(catalog)
        if !playlists.isFromCache, !playlists.items.isEmpty {
            DiskCache.saveLater(playlists.items, key: Self.cacheKey, account: account)
        }
    }

    private func shortcut(_ item: (title: String, systemImage: String, route: Route)) -> some View {
        NavigationLink(value: item.route) {
            HStack(spacing: 12) {
                Image(systemName: item.systemImage)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .contentShape(RoundedRectangle(cornerRadius: 16))
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

/// The saved albums: sorted by Tidal, searched on the phone, kept there for
/// offline use. The sort order is kept in UserDefaults.
struct FavoriteAlbumsView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(LibraryState.self) private var library
    @AppStorage("library.sort.albums") private var sortValue = AlbumSort.recent.rawValue
    @State private var list: SavedLoader<Album>
    @State private var query = ""

    private static let sortKey = "library.sort.albums"

    init() {
        let sort = UserDefaults.standard.string(forKey: Self.sortKey).flatMap(AlbumSort.init) ?? .recent
        _list = State(initialValue: Self.makeList(sort))
    }

    private static func makeList(_ sort: AlbumSort) -> SavedLoader<Album> {
        SavedLoader(key: "library-albums-\(sort.rawValue)", id: \.id) { catalog, cursor in
            try await catalog.favoriteAlbums(cursor: cursor, sort: sort)
        }
    }

    private var sort: AlbumSort { AlbumSort(rawValue: sortValue) ?? .recent }
    private var loader: PagedLoader<Album> { list.loader }

    var body: some View {
        // An album removed on its page leaves the list at once.
        let search = ListQuery(query)
        let shown = loader.items.enumerated().filter { entry in
            search.matches(entry.element) && (!library.knowsSavedAlbums || library.isSaved(albumID: entry.element.id))
        }
        MusaList {
            ForEach(shown, id: \.element.id) { index, album in
                NavigationLink(value: Route.album(album.ref)) { AlbumRow(album: album) }
                    .onAppear { if query.isEmpty { loader.loadMoreIfNeeded(at: index, catalog) } }
            }
            if !query.isEmpty, shown.isEmpty, !loader.isLoading {
                Text("No albums match \"\(query)\".").foregroundStyle(.secondary)
            }
            // A later page that failed shows too, or the list just ends early.
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task {
                    if loader.items.isEmpty { await load() } else { await loader.loadMore(catalog) }
                    // A search needs every page, and its rows don't load more.
                    if loader.wantsAll { await loader.loadAll(catalog) }
                }
            }
        }
        .navigationTitle("Albums")
        .searchable(text: $query, prompt: "Find in albums")
        .closesKeyboardOnSearch()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    SortPicker(selection: Binding(get: { sort }, set: { sortValue = $0.rawValue }))
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort")
            }
        }
        .task { await load() }
        .onChange(of: sortValue) { _, _ in
            list = Self.makeList(sort)
            loader.wantsAll = !query.isEmpty
            Task { await load() }
        }
        .onChange(of: query.isEmpty, initial: true) { _, isEmpty in
            loader.wantsAll = !isEmpty
            if !isEmpty { Task { await loader.loadAll(catalog) } }
        }
        .onChange(of: library.additions[.album]) { _, _ in
            let list = self.list
            Task {
                await list.loader.reload(catalog)
                list.save()
            }
        }
        .onChange(of: loader.isComplete) { _, complete in
            if complete { list.save() }
        }
        .refreshable {
            // Also finds items saved in another Tidal app since launch.
            let list = self.list
            async let lists: Void = library.refresh(waitingFor: [.albums])
            await list.loader.reload(catalog)
            await lists
            list.save()
        }
    }

    private func load() async {
        let list = self.list
        guard list.loader.items.isEmpty || list.loader.isFromCache else { return }
        await list.showSaved()
        await list.loader.reload(catalog)
        list.save()
    }
}

/// The followed artists, like the albums.
struct FavoriteArtistsView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(LibraryState.self) private var library
    @AppStorage("library.sort.artists") private var sortValue = ArtistSort.recent.rawValue
    @State private var list: SavedLoader<Artist>
    @State private var query = ""

    private static let sortKey = "library.sort.artists"

    init() {
        let sort = UserDefaults.standard.string(forKey: Self.sortKey).flatMap(ArtistSort.init) ?? .recent
        _list = State(initialValue: Self.makeList(sort))
    }

    private static func makeList(_ sort: ArtistSort) -> SavedLoader<Artist> {
        SavedLoader(key: "library-artists-\(sort.rawValue)", id: \.id) { catalog, cursor in
            try await catalog.favoriteArtists(cursor: cursor, sort: sort)
        }
    }

    private var sort: ArtistSort { ArtistSort(rawValue: sortValue) ?? .recent }
    private var loader: PagedLoader<Artist> { list.loader }

    var body: some View {
        let search = ListQuery(query)
        let isSearching = !search.isEmpty
        // An artist unfollowed on its page leaves the list at once.
        let shown = loader.items.enumerated().filter { entry in
            search.matches(name: entry.element.name)
                && (!library.knowsFollowedArtists || library.isFollowing(entry.element.id))
        }
        MusaList {
            ForEach(shown, id: \.element.id) { index, artist in
                NavigationLink(value: Route.artist(artist.ref)) { ArtistRow(artist: artist) }
                    .onAppear { if !isSearching { loader.loadMoreIfNeeded(at: index, catalog) } }
            }
            if isSearching, shown.isEmpty, !loader.isLoading {
                Text("No artists match \"\(query)\".").foregroundStyle(.secondary)
            }
            // A later page that failed shows too, or the list just ends early.
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task {
                    if loader.items.isEmpty { await load() } else { await loader.loadMore(catalog) }
                    // A search needs every page, and its rows don't load more.
                    if loader.wantsAll { await loader.loadAll(catalog) }
                }
            }
        }
        .navigationTitle("Artists")
        .searchable(text: $query, prompt: "Find in artists")
        .closesKeyboardOnSearch()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    SortPicker(selection: Binding(get: { sort }, set: { sortValue = $0.rawValue }))
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort")
            }
        }
        .task { await load() }
        .onChange(of: sortValue) { _, _ in
            list = Self.makeList(sort)
            loader.wantsAll = isSearching
            Task { await load() }
        }
        .onChange(of: isSearching, initial: true) { _, searching in
            loader.wantsAll = searching
            if searching { Task { await loader.loadAll(catalog) } }
        }
        // A newly followed artist shows after a reload.
        .onChange(of: library.additions[.follow]) { _, _ in
            let list = self.list
            Task {
                await list.loader.reload(catalog)
                list.save()
            }
        }
        .onChange(of: loader.isComplete) { _, complete in
            if complete { list.save() }
        }
        .refreshable {
            // Also finds items saved in another Tidal app since launch.
            let list = self.list
            async let lists: Void = library.refresh(waitingFor: [.followed])
            await list.loader.reload(catalog)
            await lists
            list.save()
        }
    }

    private func load() async {
        let list = self.list
        guard list.loader.items.isEmpty || list.loader.isFromCache else { return }
        await list.showSaved()
        await list.loader.reload(catalog)
        list.save()
    }
}

/// The user's own playlists and the saved ones, in two sections.
struct PlaylistsView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(LibraryState.self) private var library
    @Environment(AppNavigation.self) private var navigation
    @AppStorage("library.sort.playlists") private var sortValue = PlaylistSort.recent.rawValue
    @State private var loader: PagedLoader<Playlist>
    @State private var ownIDs: Set<String>?
    /// The login this page belongs to.
    @State private var account = DiskCache.account
    @State private var query = ""
    @State private var showsNewPlaylist = false

    private static let sortKey = "library.sort.playlists"

    init() {
        let sort = UserDefaults.standard.string(forKey: Self.sortKey).flatMap(PlaylistSort.init) ?? .recent
        _loader = State(initialValue: Self.makeLoader(sort))
    }

    private static func makeLoader(_ sort: PlaylistSort) -> PagedLoader<Playlist> {
        PagedLoader { catalog, cursor in try await catalog.collectionPlaylists(cursor: cursor, sort: sort) }
    }

    private var sort: PlaylistSort { PlaylistSort(rawValue: sortValue) ?? .recent }
    private var cacheKey: String { "library-playlists-\(sort.rawValue)" }

    var body: some View {
        let search = ListQuery(query)
        // A playlist made just now isn't in `ownIDs` yet.
        let ownIDs = Set(library.ownPlaylists.map(\.id)).union(self.ownIDs ?? [])
        let visible = loader.items.filter { playlist in
            search.matches(name: playlist.name)
                && (!library.knowsSavedPlaylists || library.isSaved(playlistID: playlist.id))
        }
        let own = visible.filter { ownIDs.contains($0.id) }
        let saved = visible.filter { !ownIDs.contains($0.id) }
        MusaList {
            if !own.isEmpty {
                Section("Your playlists") {
                    ForEach(own) { playlist in
                        NavigationLink(value: Route.playlist(playlist)) { PlaylistRow(playlist: playlist) }
                    }
                }
            }
            if !saved.isEmpty {
                Section(knowsOwn ? "Saved playlists" : "Playlists") {
                    ForEach(saved) { playlist in
                        NavigationLink(value: Route.playlist(playlist)) { PlaylistRow(playlist: playlist) }
                    }
                }
            }
            if !search.isEmpty, visible.isEmpty, !loader.isLoading {
                Text("No playlists match \"\(query)\".").foregroundStyle(.secondary)
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task {
                    if loader.items.isEmpty { await load(force: true) } else { await loader.loadAll(catalog) }
                }
            }
        }
        .navigationTitle("Playlists")
        .searchable(text: $query, prompt: "Find in playlists")
        .closesKeyboardOnSearch()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    SortPicker(selection: Binding(get: { sort }, set: { sortValue = $0.rawValue }))
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort")
                Button {
                    showsNewPlaylist = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New playlist")
            }
        }
        .sheet(isPresented: $showsNewPlaylist) {
            NewPlaylistView { playlist in
                Task { await load(force: true) }
                navigation.open(.playlist(playlist))
            }
            .presentationDetents([.medium])
            .musaTheme()
        }
        .task { await load() }
        .onChange(of: sortValue) { _, _ in
            loader = Self.makeLoader(sort)
            Task { await load() }
        }
        .onChange(of: library.additions[.playlist]) { _, _ in
            Task { await load(force: true) }
        }
        .refreshable {
            // Also finds playlists saved in another Tidal app.
            async let lists: Void = library.refresh(waitingFor: [.playlists, .ownPlaylists])
            await load(force: true)
            await lists
        }
    }

    /// False until the user's own playlists are known, so the list isn't
    /// called "Saved" while it holds them all.
    private var knowsOwn: Bool {
        ownIDs != nil || library.knowsOwnPlaylists || !library.ownPlaylists.isEmpty
    }

    private func load(force: Bool = false) async {
        // A new sort order makes another loader with its own saved list.
        let loader = self.loader, key = cacheKey
        // The library may have loaded the same list already.
        let idsTask: Task<Void, Never>? = library.knowsOwnPlaylists ? nil : Task {
            if let found = try? await catalog.ownPlaylistIDs() { ownIDs = found }
        }
        if loader.items.isEmpty, !loader.isComplete,
           let cached = await DiskCache.loadLater([Playlist].self, key: key), !loader.isComplete {
            loader.show(cached: cached)
        }
        if force || loader.isFromCache || loader.items.isEmpty { await loader.reload(catalog) }
        await loader.loadAll(catalog)
        await idsTask?.value
        if !loader.isFromCache, !loader.items.isEmpty { DiskCache.saveLater(loader.items, key: key, account: account) }
    }
}

/// Makes a playlist in Tidal: a name, an optional description, and whether
/// anyone can find it.
struct NewPlaylistView: View {
    /// Called with the new playlist right after the sheet is told to close.
    let created: (Playlist) -> Void

    @Environment(LibraryState.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var isPublic = false
    @State private var isWorking = false
    @State private var error: String?
    @FocusState private var nameIsFocused: Bool

    var body: some View {
        NavigationStack {
            MusaForm {
                Section {
                    TextField("Name", text: $name)
                        .focused($nameIsFocused)
                        .submitLabel(.done)
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(1...4)
                }
                Section {
                    Toggle("Public", isOn: $isPublic)
                } footer: {
                    Text(isPublic
                        ? "Anyone can find the playlist on Tidal and see it on your profile."
                        : "Only people with the link can open the playlist.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .disabled(isWorking)
            .navigationTitle("New playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await create() } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
                }
            }
            .onAppear { nameIsFocused = true }
        }
    }

    private func create() async {
        isWorking = true
        error = nil
        do {
            let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
            let playlist = try await library.createPlaylist(
                name: name.trimmingCharacters(in: .whitespaces),
                description: trimmedDescription.isEmpty ? nil : trimmedDescription,
                isPublic: isPublic
            )
            dismiss()
            created(playlist)
        } catch {
            self.error = "Tidal didn't make the playlist: \(error.localizedDescription)"
        }
        isWorking = false
    }
}
