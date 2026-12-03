import SwiftUI

// MARK: - Page layout

/// The big image at the top of a detail page.
enum HeroArt {
    case image(URL?)
    /// A symbol on the accent colour, for pages without a cover such as Liked tracks.
    case symbol(String)
}

/// A detail page: the cover full width at the top, fading into a background
/// tinted with the cover's colour, then the header and the rows.
struct DetailPage<Header: View, Rows: View>: View {
    let title: String
    let hero: HeroArt
    @ViewBuilder let header: Header
    @ViewBuilder let rows: Rows

    @Environment(ArtworkColors.self) private var colors
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var scheme
    @State private var topInset: CGFloat = 0
    /// True once the cover has mostly scrolled away under the bar.
    @State private var isPastHero = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // The scroll view keeps the safe area, so the pull-to-refresh
                // spinner shows below the notch. The hero reaches up into the
                // safe area by itself.
                heroView
                    .padding(.top, -topInset)
                    // Pulling the page down shows this colour above the cover
                    // instead of an empty strip.
                    .background(alignment: .top) {
                        backdrop
                            .frame(height: 1000)
                            .offset(y: -1000)
                            .animation(.easeInOut(duration: 0.5), value: backdrop)
                    }
                VStack(spacing: 14) {
                    header
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.top, -48)
                LazyVStack(alignment: .leading, spacing: 0) {
                    rows
                }
                .padding(.top, 20)
            }
            .padding(.bottom, 32)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.safeAreaInsets.top
        } action: { inset in
            topInset = inset
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            // The cover is as tall as the page is wide.
            geometry.contentOffset.y + geometry.contentInsets.top > geometry.containerSize.width * 0.75
        } action: { _, isPast in
            isPastHero = isPast
        }
        .background {
            BackdropGradient(color: backdrop)
                .animation(.easeInOut(duration: 0.5), value: backdrop)
        }
        // iOS 26 dims content under the navigation bar. Over the cover and
        // its colour that looked like the colour went away, so the dimming
        // shows only once the rows reach the bar; without it the rows ran
        // under the title and the back button.
        .scrollEdgeEffectHidden(!isPastHero, for: .top)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task(id: heroURL) {
            if settings.tintsFromArtwork { await colors.load(heroURL) }
        }
    }

    private var heroURL: URL? {
        if case let .image(url) = hero { return url }
        return nil
    }

    private var backdrop: Color {
        guard settings.tintsFromArtwork, heroURL != nil else { return Color(.systemBackground) }
        return colors.backdrop(for: heroURL, scheme: scheme)
    }

    private var heroView: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                switch hero {
                case let .image(url):
                    RemoteImage(url: url) { Color.clear }
                case let .symbol(name):
                    ZStack {
                        Rectangle().fill(.tint)
                        LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                        Image(systemName: name)
                            .font(.system(size: 96, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .clipped()
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.55),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .accessibilityHidden(true)
    }
}

/// The big centred title under the hero image.
private struct PageTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.title.bold())
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
    }
}

/// "Play next" and "Add to queue" for a whole list of tracks.
private struct QueueMenuItems: View {
    let tracks: [Track]
    let context: PlayContext

    @Environment(MusaPlayer.self) private var player

    var body: some View {
        Button {
            player.playNext(tracks, context: context)
        } label: {
            Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            player.addToQueue(tracks, context: context)
        } label: {
            Label("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
    }
}

/// Download, update or remove an album or playlist, for its "…" menu.
private struct CollectionDownloadItems: View {
    let kind: DownloadedCollection.Kind
    let id: String
    let name: String
    let cover: Artwork?
    /// Loads every track, for playlists longer than the loaded pages. Nil
    /// when the whole list couldn't be loaded, since a partial list would
    /// remove the missing tracks from the download.
    let allTracks: () async -> [Track]?

    @Environment(DownloadStore.self) private var downloads
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        if let collection = downloads.collection(kind, id: id) {
            Button {
                Task {
                    guard let tracks = await allTracks() else {
                        navigation.showToast("Couldn't load all of \(name). Try again online.")
                        return
                    }
                    downloads.download(kind, id: id, name: name, cover: cover, tracks: tracks)
                    navigation.showToast("Updating the download of \(name)")
                }
            } label: {
                Label("Update download", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) {
                downloads.remove(collectionID: collection.id)
                navigation.showToast("Removed the download of \(name)")
            } label: {
                Label("Remove download", systemImage: "trash")
            }
        } else {
            Button {
                Task {
                    guard let tracks = await allTracks() else {
                        navigation.showToast("Couldn't load all of \(name). Try again online.")
                        return
                    }
                    downloads.download(kind, id: id, name: name, cover: cover, tracks: tracks)
                    navigation.showToast("Downloading \(name)")
                }
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
        }
    }
}

/// "Downloaded" or "Downloading 3 of 12" under an album's or playlist's details.
private struct CollectionDownloadStatus: View {
    let kind: DownloadedCollection.Kind
    let id: String

    @Environment(DownloadStore.self) private var downloads

    var body: some View {
        if let collection = downloads.collection(kind, id: id) {
            let progress = downloads.progress(of: collection)
            Group {
                if progress.done >= progress.total {
                    Label("Downloaded", systemImage: "arrow.down.circle.fill")
                } else {
                    HStack(spacing: 6) {
                        ProgressRing(fraction: Double(progress.done) / Double(max(progress.total, 1)))
                            .frame(width: 13, height: 13)
                        Text("Downloading \(progress.done) of \(progress.total)")
                    }
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tint)
        }
    }
}

/// A row of tracks with dividers, inside a detail page.
private struct TrackRows: View {
    let tracks: [Track]
    let context: PlayContext
    var showsArtwork = true
    var onAppear: ((Int) -> Void)?
    let play: (Int) -> Void

    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
            TrackRow(track: track, context: context, showsArtwork: showsArtwork) {
                play(index)
            }
            .padding(.horizontal, 20)
            .rowDivider(leading: 20)
            .onAppear { onAppear?(index) }
        }
    }
}

// MARK: - Album

struct AlbumView: View {
    let summary: AlbumRef

    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @State private var album: Album?
    @State private var tracks: [Track] = []
    @State private var isLoading = false
    @State private var error: String?

    private var cover: Artwork? { album?.cover ?? summary.cover }

    private var context: PlayContext {
        PlayContext(kind: .album, id: summary.id, name: album?.title ?? summary.title, cover: cover)
    }

    private var volumes: [Int] {
        Array(Set(tracks.map { $0.volumeNumber ?? 1 })).sorted()
    }

    var body: some View {
        DetailPage(title: album?.title ?? summary.title, hero: .image(cover?.url(width: 1080))) {
            PageTitle(text: album?.title ?? summary.title)
            if let album {
                HStack(spacing: 12) {
                    ForEach(album.artists) { artist in
                        Button(artist.name) { navigation.open(.artist(artist)) }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                    }
                }
                .font(.subheadline.bold())
                .lineLimit(1)
                Text(details(album))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            CollectionDownloadStatus(kind: .album, id: summary.id)
            DetailActions(isDisabled: tracks.isEmpty) {
                player.play(tracks, context: context, startAt: 0)
            } shuffle: {
                player.play(tracks, context: context, startAt: nil, shuffle: true)
            } menuItems: {
                QueueMenuItems(tracks: tracks, context: context)
                Button {
                    navigation.addToPlaylist = AddToPlaylistRequest(tracks: tracks, title: album?.title ?? summary.title)
                } label: {
                    Label("Add to playlist", systemImage: "text.badge.plus")
                }
                CollectionDownloadItems(kind: .album, id: summary.id, name: album?.title ?? summary.title, cover: cover) { tracks.isEmpty ? nil : tracks }
                if let url = URL(string: "https://tidal.com/album/\(summary.id)") {
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                }
            }
            .padding(.top, 4)
        } rows: {
            ForEach(volumes, id: \.self) { volume in
                if volumes.count > 1 {
                    Text("Disc \(volume)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, 4)
                }
                let indexed = Array(tracks.enumerated()).filter { ($0.element.volumeNumber ?? 1) == volume }
                ForEach(indexed, id: \.offset) { index, track in
                    TrackRow(track: track, context: context, showsArtwork: false) {
                        player.play(tracks, context: context, startAt: index)
                    }
                    .padding(.horizontal, 20)
                    .rowDivider(leading: 20)
                }
            }
            LoadStateRow(isLoading: isLoading, error: error) {
                Task { await load() }
            }
            .padding(20)
        }
        .task {
            guard album == nil else { return }
            if let cached = DiskCache.load(CachedAlbum.self, key: cacheKey) {
                album = cached.album
                tracks = cached.tracks
            }
            await load()
        }
        .refreshable { await load() }
    }

    private var cacheKey: String { "album-\(summary.id)" }

    private func details(_ album: Album) -> String {
        var parts: [String] = []
        if let type = album.albumType { parts.append(type.capitalized) }
        if let year = album.year { parts.append(year) }
        parts.append("\(album.numberOfItems) tracks")
        parts.append(formatTotal(album.duration))
        if album.mediaTags.contains("HIRES_LOSSLESS") {
            parts.append("Hi-res")
        } else if album.mediaTags.contains("LOSSLESS") {
            parts.append("Lossless")
        }
        return parts.joined(separator: " · ")
    }

    /// Loads from Tidal. A saved track list stays on screen while this runs,
    /// and stays when Tidal can't be reached.
    private func load() async {
        isLoading = tracks.isEmpty
        error = nil
        do {
            async let albumDetails = catalog.album(id: summary.id)
            var all: [Track] = []
            var cursor: String?
            for _ in 0..<20 {
                let page = try await catalog.albumTracks(album: summary, cursor: cursor)
                all += page.items
                guard let next = page.nextCursor else { break }
                cursor = next
            }
            let loadedAlbum = try await albumDetails
            album = loadedAlbum
            // The track list has no album cover, so use the album's.
            let albumRef = loadedAlbum.ref
            tracks = all.map { $0.withAlbum(albumRef) }
            DiskCache.save(CachedAlbum(album: loadedAlbum, tracks: tracks), key: cacheKey)
        } catch {
            if !PagedLoader<Track>.isCancellation(error), tracks.isEmpty { self.error = error.localizedDescription }
        }
        isLoading = false
    }
}

private extension Track {
    func withAlbum(_ album: AlbumRef) -> Track {
        Track(
            id: id, title: title, version: version, artists: artists, album: album,
            duration: duration, isrc: isrc, explicit: explicit, mediaTags: mediaTags,
            isStreamable: isStreamable, trackNumber: trackNumber, volumeNumber: volumeNumber
        )
    }
}

// MARK: - Artist

struct ArtistView: View {
    let summary: ArtistRef

    @Environment(TidalCatalog.self) private var catalog
    @Environment(AppNavigation.self) private var navigation
    @Environment(LibraryState.self) private var library
    @Environment(MusaPlayer.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var artist: Artist?
    @State private var topTracks: [Track] = []
    @State private var showsAllTracks = false
    @State private var isLoading = false
    @State private var error: String?
    @State private var albums: PagedLoader<Album>

    init(summary: ArtistRef) {
        self.summary = summary
        let id = summary.id
        _albums = State(initialValue: PagedLoader { catalog, cursor in
            try await catalog.artistAlbums(id: id, cursor: cursor)
        })
    }

    private var name: String { artist?.name ?? summary.name }

    private var context: PlayContext {
        PlayContext(kind: .artist, id: summary.id, name: name)
    }

    var body: some View {
        DetailPage(title: name, hero: .image(artist?.picture?.url(width: 1080))) {
            PageTitle(text: name)
            HStack(spacing: 10) {
                followButton
                reportingMenu
            }
            DetailActions(isDisabled: topTracks.isEmpty) {
                player.play(topTracks, context: context, startAt: 0)
            } shuffle: {
                player.play(topTracks, context: context, startAt: nil, shuffle: true)
            } menuItems: {
                QueueMenuItems(tracks: topTracks, context: context)
                Button {
                    Task {
                        do {
                            navigation.open(.playlist(try await catalog.radio(for: .artist, id: summary.id)))
                        } catch {
                            navigation.showToast(error.localizedDescription)
                        }
                    }
                } label: {
                    Label("Artist radio", systemImage: "dot.radiowaves.left.and.right")
                }
            }
            .padding(.top, 4)
        } rows: {
            if !topTracks.isEmpty {
                SectionTitle(text: "Popular")
                let shown = showsAllTracks ? topTracks : Array(topTracks.prefix(5))
                TrackRows(tracks: shown, context: context) { index in
                    player.play(topTracks, context: context, startAt: index)
                }
                if topTracks.count > 5 {
                    Button(showsAllTracks ? "Show fewer" : "Show all \(topTracks.count)") {
                        withAnimation { showsAllTracks.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
            }

            if !albums.items.isEmpty {
                let shown = AlbumEdition.distinct(albums.items)
                Carousel(title: "Albums and singles") {
                    ForEach(shown) { edition in
                        let album = edition.album
                        NavigationLink(value: Route.album(album.ref)) {
                            CoverCard(imageURL: album.cover?.url(width: 320), title: album.title, subtitle: albumSubtitle(album))
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            // The last card asks for more, even when the
                            // last albums loaded were hidden as editions.
                            let index = edition.id == shown.last?.id ? albums.items.count - 1 : edition.index
                            albums.loadMoreIfNeeded(at: index, catalog)
                        }
                    }
                }
                .padding(.top, 24)
            }

            LoadStateRow(isLoading: isLoading || albums.isLoading, error: error ?? albums.error) {
                Task {
                    await load()
                    await albums.reload(catalog)
                }
            }
            .padding(20)
        }
        .task {
            if artist == nil {
                if let cached = DiskCache.load(CachedArtist.self, key: "artist-\(summary.id)") {
                    artist = cached.artist
                    topTracks = cached.topTracks
                }
                await load()
            }
            await albums.loadFirst(catalog)
        }
        .refreshable {
            await load()
            await albums.reload(catalog)
        }
    }

    /// The per-artist reporting setting, as a glass pill under the name.
    private var followButton: some View {
        let following = library.isFollowing(summary.id)
        return Button {
            Task { navigation.showToast(await library.toggleFollow(artist?.ref ?? summary)) }
        } label: {
            Label(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(following ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityHint(following ? "Unfollows the artist and removes them from your library" : "Adds the artist to your library")
    }

    private var reportingMenu: some View {
        Menu {
            Picker("Report plays to Tidal", selection: reportBinding) {
                ForEach(ArtistReportSetting.allCases) { Text($0.title).tag($0) }
            }
        } label: {
            Label(reportingTitle, systemImage: "dot.radiowaves.up.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var reportingTitle: String {
        switch settings.reportSetting(for: summary.id) {
        case .followOverall: settings.reportPlays ? "Reports plays (follows Settings)" : "No reporting (follows Settings)"
        case .always: "Always reports plays"
        case .never: "Never reports plays"
        }
    }

    private var reportBinding: Binding<ArtistReportSetting> {
        let ref = artist?.ref ?? summary
        return Binding(
            get: { settings.reportSetting(for: ref.id) },
            set: { settings.setReportSetting($0, for: ref) }
        )
    }

    private func albumSubtitle(_ album: Album) -> String {
        [album.albumType.map { $0.capitalized }, album.year].compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        isLoading = topTracks.isEmpty
        error = nil
        do {
            async let details = catalog.artist(id: summary.id)
            async let tracks = catalog.artistTopTracks(id: summary.id, cursor: nil)
            let loadedArtist = try await details
            artist = loadedArtist
            topTracks = try await tracks.items
            DiskCache.save(CachedArtist(artist: loadedArtist, topTracks: topTracks), key: "artist-\(summary.id)")
        } catch {
            if !PagedLoader<Track>.isCancellation(error), topTracks.isEmpty { self.error = error.localizedDescription }
        }
        isLoading = false
    }
}

/// A section heading inside a detail page.
struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.title3.bold())
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 6)
    }
}

// MARK: - Playlist

struct PlaylistView: View {
    let summary: Playlist

    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(LibraryState.self) private var library
    @Environment(AppNavigation.self) private var navigation
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var playlist: Playlist?
    /// True once the tracks on screen are known to match Tidal, not an
    /// older saved list. Only then may a downloaded playlist follow them.
    @State private var tracksAreCurrent = false
    @State private var loader: PagedLoader<Track>
    @State private var showsEditor = false
    @State private var confirmsDelete = false

    init(summary: Playlist) {
        self.summary = summary
        let id = summary.id
        _loader = State(initialValue: PagedLoader { catalog, cursor in
            try await catalog.playlistTracks(id: id, cursor: cursor)
        })
    }

    private var shown: Playlist { playlist ?? summary }

    private var context: PlayContext {
        PlayContext(kind: .playlist, id: summary.id, name: shown.name, cover: shown.cover)
    }

    var body: some View {
        DetailPage(title: shown.name, hero: .image(shown.cover?.url(width: 1080))) {
            PageTitle(text: shown.name)
            if let description = shown.description {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            if shown.numberOfItems > 0 {
                Label("\(shown.numberOfItems) tracks · \(formatTotal(shown.duration))", systemImage: "globe")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            CollectionDownloadStatus(kind: .playlist, id: summary.id)
            DetailActions(isDisabled: loader.items.isEmpty) {
                Task { await playAll(shuffle: false) }
            } shuffle: {
                Task { await playAll(shuffle: true) }
            } menuItems: {
                QueueMenuItems(tracks: loader.items, context: context)
                Button {
                    Task {
                        await loader.loadAll(catalog)
                        navigation.addToPlaylist = AddToPlaylistRequest(tracks: loader.items, title: shown.name)
                    }
                } label: {
                    Label("Add to playlist", systemImage: "text.badge.plus")
                }
                CollectionDownloadItems(kind: .playlist, id: summary.id, name: shown.name, cover: shown.cover) {
                    await loader.loadAll(catalog)
                    return loader.isComplete ? loader.items : nil
                }
                if let url = URL(string: "https://tidal.com/playlist/\(summary.id)") {
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                }
                if library.isOwn(summary.id) {
                    Divider()
                    Button {
                        showsEditor = true
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        confirmsDelete = true
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .padding(.top, 4)
        } rows: {
            TrackRows(tracks: loader.items, context: context, onAppear: { index in
                loader.loadMoreIfNeeded(at: index, catalog)
            }) { index in
                player.play(loader.items, context: context, startAt: index)
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task { await loader.reload(catalog) }
            }
            .padding(20)
        }
        .task { await loadWithCache() }
        .onChange(of: loader.isComplete) { _, complete in
            if complete { saveCache() }
        }
        .refreshable { await reload() }
        .sheet(isPresented: $showsEditor, onDismiss: { Task { await reload() } }) {
            EditPlaylistView(playlist: shown)
                .musaTheme()
        }
        .confirmationDialog("Delete \(shown.name)?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete playlist", role: .destructive) {
                Task { await delete() }
            }
        } message: {
            Text("This deletes the playlist from your Tidal account.")
        }
    }

    private var cacheKey: String { "playlist-\(summary.id)" }

    /// Shows the saved track list at once. Tidal's lastModifiedAt tells
    /// whether the playlist changed since; only then do the tracks load again.
    private func loadWithCache() async {
        guard loader.items.isEmpty else { return }
        let cached = DiskCache.load(CachedPlaylist.self, key: cacheKey)
        if let cached {
            loader.show(cached: cached.tracks)
            if playlist == nil { playlist = cached.playlist }
        }
        let fresh = try? await catalog.playlist(id: summary.id)
        if let fresh { playlist = fresh }
        if let cached, cached.isComplete, let fresh,
           fresh.lastModifiedAt != nil, fresh.lastModifiedAt == cached.playlist.lastModifiedAt {
            tracksAreCurrent = true
            return
        }
        if cached == nil || fresh != nil {
            await loader.reload(catalog)
            tracksAreCurrent = loader.error == nil && !loader.isFromCache
            saveCache()
        }
    }

    private func saveCache() {
        // The saved list is already on disk, and it may be only the first pages.
        guard let playlist, !loader.items.isEmpty, !loader.isFromCache else { return }
        DiskCache.save(CachedPlaylist(playlist: playlist, tracks: loader.items, isComplete: loader.isComplete), key: cacheKey)
        // A downloaded playlist follows changes made in Tidal.
        if tracksAreCurrent, loader.isComplete, let downloaded = downloads.collection(.playlist, id: summary.id),
           downloaded.trackIDs != loader.items.filter(\.isStreamable).map(\.id) {
            downloads.download(.playlist, id: summary.id, name: playlist.name, cover: playlist.cover, tracks: loader.items)
        }
    }

    private func reload() async {
        await loader.reload(catalog)
        tracksAreCurrent = loader.error == nil && !loader.isFromCache
        if let fresh = try? await catalog.playlist(id: summary.id) { playlist = fresh }
        saveCache()
    }

    private func delete() async {
        do {
            try await library.deletePlaylist(id: summary.id)
            navigation.showToast("Deleted \(shown.name)")
            dismiss()
        } catch {
            navigation.showToast("Tidal didn't delete it: \(error.localizedDescription)")
        }
    }

    private func playAll(shuffle: Bool) async {
        await loader.loadAll(catalog)
        player.play(loader.items, context: context, startAt: shuffle ? nil : 0, shuffle: shuffle)
    }
}

// MARK: - Liked tracks

struct FavoriteTracksView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @State private var loader = PagedLoader<Track> { catalog, cursor in
        try await catalog.favoriteTracks(cursor: cursor)
    }

    var body: some View {
        DetailPage(title: "Liked tracks", hero: .symbol("heart.fill")) {
            PageTitle(text: "Liked tracks")
            DetailActions(isDisabled: loader.items.isEmpty) {
                Task { await playAll(shuffle: false) }
            } shuffle: {
                Task { await playAll(shuffle: true) }
            } menuItems: {
                QueueMenuItems(tracks: loader.items, context: .favorites)
            }
            .padding(.top, 4)
        } rows: {
            TrackRows(tracks: loader.items, context: .favorites, onAppear: { index in
                loader.loadMoreIfNeeded(at: index, catalog)
            }) { index in
                player.play(loader.items, context: .favorites, startAt: index)
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task { await loader.reload(catalog) }
            }
            .padding(20)
        }
        .task { await loader.loadFirst(catalog) }
        .refreshable { await loader.reload(catalog) }
    }

    private func playAll(shuffle: Bool) async {
        await loader.loadAll(catalog)
        player.play(loader.items, context: .favorites, startAt: shuffle ? nil : 0, shuffle: shuffle)
    }
}

/// One album on an artist page. Tidal lists every edition of a release as an
/// album of its own, such as the clean and explicit versions and regional
/// ones: GNX came six times. The page shows each title and kind once, the
/// explicit edition when there is one.
struct AlbumEdition: Identifiable {
    /// The album's place in the loaded list.
    let index: Int
    let album: Album

    var id: String { album.id }

    static func distinct(_ albums: [Album]) -> [AlbumEdition] {
        var positions: [String: Int] = [:]
        var editions: [AlbumEdition] = []
        for (index, album) in albums.enumerated() {
            let key = album.title.lowercased() + "|" + (album.albumType ?? "")
            if let position = positions[key] {
                if album.explicit, !editions[position].album.explicit {
                    editions[position] = AlbumEdition(index: editions[position].index, album: album)
                }
            } else {
                positions[key] = editions.count
                editions.append(AlbumEdition(index: index, album: album))
            }
        }
        return editions
    }
}
