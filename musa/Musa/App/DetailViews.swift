import SwiftUI

// MARK: - Page layout

/// The big image at the top of a detail page.
enum HeroArt {
    case image(Artwork?)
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
    @Environment(\.musaPalette) private var palette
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
        .task(id: "\(settings.tintsFromArtwork) \(heroURL?.absoluteString ?? "")") {
            if settings.tintsFromArtwork { await colors.load(heroURL) }
        }
    }

    private var heroURL: URL? {
        if case let .image(art) = hero { return art?.url(width: 1080) }
        return nil
    }

    /// A smaller file of the cover, when it's in memory.
    private func smallCover(of art: Artwork?) -> UIImage? {
        for width in [320, 160] {
            if let url = art?.url(width: width), let image = ImageStore.shared.cached(url) { return image }
        }
        return nil
    }

    private var backdrop: Color {
        let page = palette?.page(scheme) ?? Color(.systemBackground)
        guard settings.tintsFromArtwork else { return page }
        return colors.backdrop(for: heroURL, scheme: scheme) ?? page
    }

    private var heroView: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                switch hero {
                case let .image(art):
                    RemoteImage(url: heroURL) {
                        // The cover that a row or a card showed, until the
                        // large one is in.
                        if let small = smallCover(of: art) {
                            Image(uiImage: small).resizable().scaledToFill()
                        } else {
                            Color.clear
                        }
                    }
                case let .symbol(name):
                    ZStack {
                        Rectangle().fill(.tint)
                        LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                        Image(systemName: name)
                            .font(.system(size: 96, weight: .semibold))
                            .foregroundStyle(OnAccent())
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
    let context: PlayContext
    /// Every track, for lists longer than the loaded pages.
    let allTracks: () async -> [Track]

    init(tracks: [Track], context: PlayContext) {
        self.context = context
        allTracks = { tracks }
    }

    init(context: PlayContext, allTracks: @escaping () async -> [Track]) {
        self.context = context
        self.allTracks = allTracks
    }

    @Environment(MusaPlayer.self) private var player

    var body: some View {
        Button {
            Task { player.playNext(await allTracks(), context: context) }
        } label: {
            Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            Task { player.addToQueue(await allTracks(), context: context) }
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
                        Text(isRunning(collection) ? "Downloading \(progress.done) of \(progress.total)"
                            : "\(progress.done) of \(progress.total) downloaded")
                    }
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tint)
        }
    }

    /// False after "Stop all", and for tracks Tidal won't send whole.
    private func isRunning(_ collection: DownloadedCollection) -> Bool {
        collection.trackIDs.contains {
            switch downloads.status(of: $0) {
            case .queued, .downloading: true
            default: false
            }
        }
    }
}

/// Rows of tracks with dividers, inside a detail page.
private struct TrackRows: View {
    /// The tracks, each with its place in the page's whole list, which stays
    /// the same while the list is searched or sorted. Removing and picking
    /// use it, and so does `onAppear`.
    let rows: [(index: Int, track: Track)]
    let context: PlayContext
    var onAppear: ((Int) -> Void)?
    /// Set on the pages of the user's own playlists.
    var removeFromPlaylist: ((Track, Int) -> Void)?
    /// Called with the row's position in `rows`.
    let play: (Int) -> Void

    var body: some View {
        ForEach(Array(rows.enumerated()), id: \.element.index) { position, row in
            TrackRow(
                track: row.track, context: context,
                removeFromPlaylist: removeFromPlaylist.map { remove in { remove(row.track, row.index) } },
                selectionKey: row.index
            ) {
                play(position)
            }
            .padding(.horizontal, 20)
            .rowDivider(leading: 20)
            .onAppear { onAppear?(row.index) }
        }
    }
}

// MARK: - Album

struct AlbumView: View {
    let summary: AlbumRef

    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @Environment(LibraryState.self) private var library
    @State private var album: Album?
    @State private var tracks: [Track] = []
    @State private var hasLoaded = false
    @State private var isLoading = false
    @State private var error: String?
    @State private var similar: [Album] = []
    @State private var moreByArtist: [Album] = []
    /// The login this page belongs to.
    @State private var account = DiskCache.account
    @State private var selection = TrackSelection(context: .queue)

    private var cover: Artwork? { album?.cover ?? summary.cover }

    private var context: PlayContext {
        PlayContext(kind: .album, id: summary.id, name: album?.title ?? summary.title, cover: cover)
    }

    /// The tracks of each disc, with their places in the album.
    private var discs: [(key: Int, value: [(offset: Int, element: Track)])] {
        Dictionary(grouping: tracks.enumerated()) { $0.element.volumeNumber ?? 1 }.sorted { $0.key < $1.key }
    }

    var body: some View {
        DetailPage(title: album?.title ?? summary.title, hero: .image(cover)) {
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
            SavePill(isSaved: library.isSaved(albumID: summary.id)) {
                Task { navigation.showToast(await library.toggleSaved(albumID: summary.id, title: album?.title ?? summary.title)) }
            }
            DetailActions(isDisabled: tracks.isEmpty) {
                player.play(tracks, context: context, startAt: 0)
            } shuffle: {
                player.play(tracks, context: context, startAt: nil, shuffle: true)
            } menuItems: {
                QueueMenuItems(tracks: tracks, context: context)
                Button {
                    selection.context = context
                    withAnimation(.snappy) { selection.begin() }
                } label: {
                    Label("Select tracks", systemImage: "checkmark.circle")
                }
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
            let discs = self.discs
            ForEach(discs, id: \.key) { disc in
                if discs.count > 1 {
                    Text("Disc \(disc.key)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, 4)
                }
                ForEach(disc.value, id: \.offset) { index, track in
                    TrackRow(track: track, context: context, showsArtwork: false, selectionKey: index) {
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
            if let album {
                ReleaseInfo(album: album)
            }
            if !moreByArtist.isEmpty, let artist = album?.artists.first {
                Carousel(title: "More by \(artist.name)") {
                    ForEach(moreByArtist) { albumCard($0) }
                }
                .padding(.top, 24)
            }
            if !similar.isEmpty {
                Carousel(title: "You may also like") {
                    ForEach(similar) { albumCard($0, showsArtist: true) }
                }
                .padding(.top, 24)
            }
        }
        .trackSelection(selection)
        .task {
            selection.context = context
            selection.allRows = { tracks.enumerated().map { (index: $0.offset, track: $0.element) } }
            guard !hasLoaded else { return }
            if album == nil, let cached = DiskCache.load(CachedAlbum.self, key: cacheKey) {
                album = cached.album
                tracks = cached.tracks
                similar = cached.similar ?? []
                moreByArtist = cached.moreByArtist ?? []
            }
            await loadWithExtras()
            // Leaving the page cancels the loading, so it runs again on return.
            if !Task.isCancelled { hasLoaded = true }
        }
        .refreshable { await load() }
    }

    private func albumCard(_ album: Album, showsArtist: Bool = false) -> some View {
        NavigationLink(value: Route.album(album.ref)) {
            CoverCard(
                imageURL: album.cover?.url(width: 320),
                title: album.title,
                subtitle: showsArtist ? album.artistNames : [album.albumType == "ALBUM" ? nil : album.typeName, album.year].compactMap { $0 }.joined(separator: " · ")
            )
        }
        .buttonStyle(.plain)
    }

    /// Loads the page, and beside it the other releases of the album's first
    /// artist and the similar albums. Those are extras, so a failure leaves
    /// them as they are. They show after the tracks, which would push them
    /// down.
    private func loadWithExtras() async {
        let savedArtist = album?.artists.first?.id
        async let similarAlbums = try? catalog.similarAlbums(id: summary.id)
        async let savedArtistAlbums = albums(of: savedArtist)
        let isLoaded = await load()
        var others = await savedArtistAlbums
        let artist = album?.artists.first?.id
        if artist != savedArtist { others = await albums(of: artist) }
        let before = (similar, moreByArtist)
        if let others {
            let title = (album?.title ?? summary.title).lowercased()
            let releases = others.filter { $0.id != summary.id && $0.title.lowercased() != title }
            moreByArtist = ArtistReleases(AlbumEdition.distinct(releases)).all
        }
        if let found = await similarAlbums { similar = found.filter { $0.id != summary.id } }
        if isLoaded, before != (similar, moreByArtist) { save() }
    }

    /// The first page of an artist's albums, or nil when it doesn't load.
    private func albums(of artistID: String?) async -> [Album]? {
        guard let artistID else { return nil }
        return try? await catalog.artistAlbums(id: artistID, cursor: nil).items
    }

    private func save() {
        guard let album else { return }
        DiskCache.saveLater(
            CachedAlbum(album: album, tracks: tracks, similar: similar, moreByArtist: moreByArtist),
            key: cacheKey, account: account
        )
    }

    private var cacheKey: String { "album-\(summary.id)" }

    private func details(_ album: Album) -> String {
        var parts: [String] = []
        if let type = album.typeName { parts.append(type) }
        if let year = album.year { parts.append(year) }
        parts.append(trackCount(album.numberOfItems))
        parts.append(formatTotal(album.duration))
        if album.mediaTags.contains("HIRES_LOSSLESS") {
            parts.append("Hi-res")
        } else if album.mediaTags.contains("LOSSLESS") {
            parts.append("Lossless")
        }
        return parts.joined(separator: " · ")
    }

    /// Loads from Tidal. A saved track list stays on screen while this runs,
    /// and stays when Tidal can't be reached. True when it loaded.
    @discardableResult
    private func load() async -> Bool {
        isLoading = tracks.isEmpty
        defer { isLoading = false }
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
            save()
            selection.context = context
            return true
        } catch {
            if !PagedLoader<Track>.isCancellation(error), tracks.isEmpty { self.error = error.localizedDescription }
            return false
        }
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

/// The release date, length and copyright line under an album's tracks.
private struct ReleaseInfo: View {
    let album: Album

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let released {
                Text("Released \(released)")
            }
            Text("\(trackCount(album.numberOfItems)), \(formatTotal(album.duration))")
            if let copyright = album.copyright {
                Text(copyright)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    /// "20 May 2013" from Tidal's "2013-05-20".
    private var released: String? {
        guard let text = album.releaseDate else { return nil }
        guard let date = try? Date(String(text.prefix(10)), strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) else { return text }
        return date.formatted(date: .long, time: .omitted)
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
    @State private var hasLoaded = false
    @State private var topTracks: [Track] = []
    @State private var extras: ArtistExtras?
    @State private var showsFullBiography = false
    @State private var showsAllTracks = false
    @State private var isLoading = false
    @State private var error: String?
    @State private var albums: PagedLoader<Album>
    /// The releases of the last visit, which show until every page is in.
    @State private var savedReleases: [Album] = []
    /// True once every page of the releases has loaded.
    @State private var releasesAreIn = false
    @State private var releaseRows = ReleaseRows()
    /// The login this page belongs to.
    @State private var account = DiskCache.account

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
        DetailPage(title: name, hero: .image(artist?.picture)) {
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
                TrackRows(rows: shown.enumerated().map { (index: $0.offset, track: $0.element) }, context: context) { index in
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

            // Not before the tracks, which would push them down.
            let releases = releaseRows.sorted(
                isLoading ? [] : releasesAreIn || savedReleases.isEmpty ? albums.items : savedReleases
            )
            if !releases.albums.isEmpty {
                releaseCarousel("Albums", releases.albums)
            }
            if !releases.singles.isEmpty {
                releaseCarousel("Singles and EPs", releases.singles)
            }

            if let similar = extras?.similarArtists, !similar.isEmpty {
                Carousel(title: "Fans also like") {
                    ForEach(similar) { other in
                        NavigationLink(value: Route.artist(other.ref)) {
                            CoverCard(imageURL: other.picture?.url(width: 320), title: other.name, circle: true, width: 120)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 24)
            }

            if let biography = extras?.biography {
                VStack(alignment: .leading, spacing: 8) {
                    Text("About")
                        .font(.title2.bold())
                    Text(biography)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(showsFullBiography ? nil : 5)
                    Button(showsFullBiography ? "Show less" : "Read more") {
                        withAnimation { showsFullBiography.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                }
                .padding(.horizontal, 20)
                .padding(.top, 28)
            }

            LoadStateRow(isLoading: isLoading || albums.isLoading, error: error ?? albums.error) {
                Task { await loadAgain() }
            }
            .padding(20)
        }
        .task {
            if !hasLoaded, artist == nil, let cached = await DiskCache.loadLater(CachedArtist.self, key: cacheKey), artist == nil {
                artist = cached.artist
                topTracks = cached.topTracks
                extras = cached.extras
                savedReleases = cached.releases ?? []
            }
            async let releases: Void = loadReleases()
            if !hasLoaded {
                await load()
                // Leaving the page cancels the loading, so it runs again on return.
                if !Task.isCancelled { hasLoaded = true }
            }
            await releases
        }
        .refreshable { await loadAgain() }
    }

    private var cacheKey: String { "artist-\(summary.id)" }

    private func loadAgain() async {
        // What shows now stays until every page has come again.
        if releasesAreIn {
            savedReleases = albums.items
            releasesAreIn = false
        }
        async let releases: Void = loadReleases(again: true)
        await load()
        await releases
    }

    /// Albums and singles come mixed, so every page loads before the two rows
    /// can be sorted by date.
    private func loadReleases(again: Bool = false) async {
        if again { await albums.reload(catalog) } else { await albums.loadFirst(catalog) }
        await albums.loadAll(catalog, maxPages: 20)
        guard albums.error == nil, !Task.isCancelled else { return }
        releasesAreIn = true
        guard albums.items != savedReleases else { return }
        savedReleases = albums.items
        save()
    }

    private func save() {
        guard let artist else { return }
        DiskCache.saveLater(
            CachedArtist(artist: artist, topTracks: topTracks, extras: extras, releases: savedReleases),
            key: cacheKey, account: account
        )
    }

    private func releaseCarousel(_ title: String, _ editions: [AlbumEdition]) -> some View {
        Carousel(title: title) {
            ForEach(editions) { edition in
                let album = edition.album
                NavigationLink(value: Route.album(album.ref)) {
                    CoverCard(imageURL: album.cover?.url(width: 320), title: album.title, subtitle: albumSubtitle(album))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 24)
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
                .lineLimit(1)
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
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .menuGlass(in: .capsule)
        .accessibilityHint("Chooses whether plays of this artist are sent to Tidal")
    }

    /// Short, so it fits on one line next to the Following button. The menu
    /// says whether it follows Settings.
    private var reportingTitle: String {
        switch settings.reportSetting(for: summary.id) {
        case .followOverall: settings.reportPlays ? "Reports plays" : "No reporting"
        case .always: "Always reports"
        case .never: "Never reports"
        }
    }

    private var reportBinding: Binding<ArtistReportSetting> {
        let ref = artist?.ref ?? summary
        return Binding(
            get: { settings.reportSetting(for: ref.id) },
            set: { settings.setReportSetting($0, for: ref) }
        )
    }

    /// The year, and for singles and EPs also the kind.
    private func albumSubtitle(_ album: Album) -> String {
        let kind = album.albumType == "ALBUM" ? nil : album.typeName
        return [kind, album.year].compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        isLoading = topTracks.isEmpty
        error = nil
        do {
            async let details = catalog.artist(id: summary.id)
            async let tracks = catalog.artistTopTracks(id: summary.id, cursor: nil)
            // The biography and similar artists are extras: without them the page still shows.
            async let loadedExtras = try? catalog.artistExtras(id: summary.id)
            let loadedArtist = try await details
            artist = loadedArtist
            topTracks = try await tracks.items
            if let found = await loadedExtras { extras = found }
            save()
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
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.dismiss) private var dismiss
    @State private var playlist: Playlist?
    /// True once the tracks on screen are known to match Tidal, not an
    /// older saved list. Only then may a downloaded playlist follow them.
    @State private var tracksAreCurrent = false
    /// False when `playlist` may be newer than the tracks. The saved list
    /// then doesn't count as whole, and loads again at the next visit.
    @State private var datesMatch = true
    /// The login this page belongs to.
    @State private var account = DiskCache.account
    @State private var loader: PagedLoader<ListedTrack>
    @State private var showsEditor = false
    /// True once the open editor has sent a change of the tracks.
    @State private var editorChangedTracks = false
    @State private var confirmsDelete = false
    @State private var query = ""
    @State private var order: TrackOrder = .original
    @State private var rowCache = RowCache()
    @State private var selection = TrackSelection(context: .queue)

    init(summary: Playlist) {
        self.summary = summary
        let id = summary.id
        _loader = State(initialValue: PagedLoader { catalog, cursor in
            try await catalog.listedTracks(playlistID: id, cursor: cursor)
        })
    }

    private var shown: Playlist { playlist ?? summary }

    /// Every track that has come, in the playlist's order.
    private var tracks: [Track] { rowCache.tracks(of: loader.items) }

    /// True while the rows are searched or sorted, which needs every track.
    private var isNarrowed: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty || order != .original }

    /// The rows on screen, each with its place in the playlist.
    private var rows: [(index: Int, track: Track)] {
        rowCache.rows(of: tracks, query: query, order: order)
    }

    private var isOwn: Bool { library.isOwn(summary.id) }

    private var context: PlayContext {
        PlayContext(kind: .playlist, id: summary.id, name: shown.name, cover: shown.cover)
    }

    var body: some View {
        DetailPage(title: shown.name, hero: .image(shown.cover)) {
            PageTitle(text: shown.name)
            if let description = shown.description {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            if shown.numberOfItems > 0 {
                Label("\(trackCount(shown.numberOfItems)) · \(formatTotal(shown.duration))", systemImage: "globe")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            CollectionDownloadStatus(kind: .playlist, id: summary.id)
            if !isOwn {
                SavePill(isSaved: library.isSaved(playlistID: summary.id)) {
                    Task { navigation.showToast(await library.toggleSaved(playlist: shown)) }
                }
            }
            DetailActions(isDisabled: loader.items.isEmpty) {
                Task { await playAll(shuffle: false) }
            } shuffle: {
                Task { await playAll(shuffle: true) }
            } menuItems: {
                QueueMenuItems(context: context) {
                    await loadEverything()
                    return tracks
                }
                Button {
                    selection.context = context
                    withAnimation(.snappy) { selection.begin() }
                } label: {
                    Label("Select tracks", systemImage: "checkmark.circle")
                }
                Button {
                    Task {
                        await loadEverything()
                        navigation.addToPlaylist = AddToPlaylistRequest(tracks: tracks, title: shown.name)
                    }
                } label: {
                    Label("Add to playlist", systemImage: "text.badge.plus")
                }
                CollectionDownloadItems(kind: .playlist, id: summary.id, name: shown.name, cover: shown.cover) {
                    // A saved list may be only its first pages, so it can't
                    // say which tracks left the playlist.
                    if loader.isFromCache, !tracksAreCurrent { await reload() }
                    await loader.loadAll(catalog)
                    return loader.isComplete && (!loader.isFromCache || tracksAreCurrent) ? tracks : nil
                }
                if let url = URL(string: "https://tidal.com/playlist/\(summary.id)") {
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                }
                if isOwn {
                    Divider()
                    Button {
                        editorChangedTracks = false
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
            if loader.items.count > 1 || isNarrowed {
                ListFilterBar(query: $query) {
                    Picker("Sort by", selection: $order) {
                        ForEach(TrackOrder.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
        } rows: {
            let shownRows = self.rows
            TrackRows(rows: shownRows, context: context, onAppear: { index in
                if !isNarrowed { loader.loadMoreIfNeeded(at: index, catalog) }
            }, removeFromPlaylist: isOwn ? { track, index in
                Task { await remove(track, at: index) }
            } : nil) { index in
                play(shownRows.map(\.track), startAt: index, addsRest: !isNarrowed && (!loader.isComplete || needsReload))
            }
            if isNarrowed, shownRows.isEmpty, !loader.isLoading {
                Text("No tracks match \"\(query)\".")
                    .foregroundStyle(.secondary)
                    .padding(20)
            }
            LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                Task { await loader.reload(catalog) }
            }
            .padding(20)
        }
        .trackSelection(selection)
        // The checkmarks are kept by row. Later pages only add rows.
        .onChange(of: tracks.map(\.id)) { old, new in
            if selection.isActive, !new.starts(with: old) { selection.end() }
        }
        .task {
            selection.allRows = { rows }
            selection.removeFromPlaylist = isOwn ? { picked in await remove(picked) } : nil
            await loadWithCache()
        }
        .onChange(of: isOwn, initial: true) { _, own in
            selection.removeFromPlaylist = own ? { picked in await remove(picked) } : nil
        }
        .onChange(of: isNarrowed, initial: true) { _, narrowed in
            loader.wantsAll = narrowed
            if narrowed { Task { await loader.loadAll(catalog) } }
        }
        .onChange(of: loader.isComplete) { _, complete in
            if complete { saveCache() }
        }
        .refreshable { await reload() }
        .sheet(isPresented: $showsEditor, onDismiss: { Task { await editorClosed() } }) {
            EditPlaylistView(playlist: shown, rows: editorRows, changedTracks: $editorChangedTracks)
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

    /// False once the list on screen is known to match Tidal.
    private var needsLoading: Bool { loader.items.isEmpty || needsReload }

    /// Shows the saved track list at once. Tidal's lastModifiedAt tells
    /// whether the playlist changed since; only then do the tracks load again.
    private func loadWithCache() async {
        guard needsLoading else { return }
        let cached = await DiskCache.loadLater(CachedPlaylist.self, key: cacheKey)
        // Play loaded the real list meanwhile.
        guard needsLoading else { return }
        if let cached {
            loader.show(cached: cached.listed)
            if playlist == nil { playlist = cached.playlist }
        } else if let listed = summary.lastModifiedAt {
            // The first visit, from a list that knows the details: they load
            // beside the tracks.
            async let details = try? catalog.playlist(id: summary.id)
            await loader.reload(catalog)
            if let fresh = await details {
                playlist = fresh
                // The date from before both requests. With another one the
                // playlist may have changed after its tracks were read.
                datesMatch = fresh.lastModifiedAt == listed
            }
            tracksAreCurrent = loader.error == nil && !loader.isFromCache
            saveCache()
            return
        }
        let fresh = try? await catalog.playlist(id: summary.id)
        guard loader.items.isEmpty || loader.isFromCache else { return }
        if let fresh { playlist = fresh }
        if let cached, cached.isComplete, let fresh,
           fresh.lastModifiedAt != nil, fresh.lastModifiedAt == cached.playlist.lastModifiedAt {
            tracksAreCurrent = true
            return
        }
        if cached == nil || fresh != nil {
            await loader.reload(catalog)
            datesMatch = true
            tracksAreCurrent = loader.error == nil && !loader.isFromCache
            saveCache()
        }
    }

    private func saveCache() {
        // A saved list that Tidal hasn't confirmed is already on disk, and it
        // may be only the first pages.
        guard let playlist, !loader.items.isEmpty, !loader.isFromCache || tracksAreCurrent else { return }
        // A different count means the playlist changed elsewhere. One with
        // tracks that Tidal doesn't send never matches, and its tracks load
        // again at each visit.
        let isWhole = datesMatch && loader.isComplete && loader.items.count == playlist.numberOfItems
        DiskCache.saveLater(CachedPlaylist(playlist: playlist, listed: loader.items, isComplete: isWhole), key: cacheKey, account: account)
        // A downloaded playlist follows changes made in Tidal.
        if tracksAreCurrent, loader.isComplete, let downloaded = downloads.collection(.playlist, id: summary.id) {
            let removed = Set(downloaded.removedIDs ?? [])
            let wanted = tracks.filter { !removed.contains($0.id) }
            if downloaded.trackIDs != wanted.filter(\.isStreamable).map(\.id) {
                downloads.download(
                    .playlist, id: summary.id, name: playlist.name, cover: playlist.cover, tracks: wanted, keepsRemoved: true
                )
            }
        }
    }

    private func reload() async {
        // Before the tracks: a change made in between then loads them again next time.
        let fresh = try? await catalog.playlist(id: summary.id)
        await loader.reload(catalog)
        tracksAreCurrent = loader.error == nil && !loader.isFromCache
        guard tracksAreCurrent else { return }
        datesMatch = true
        if let fresh { playlist = fresh }
        saveCache()
    }

    /// The rows for the editor to start with, when they are every track and
    /// match Tidal as far as this page knows.
    private var editorRows: [PlaylistItem]? {
        tracksAreCurrent && datesMatch && loader.isComplete ? loader.items.allItems : nil
    }

    /// After a change of the tracks they load again. Without one, only when
    /// Tidal's date says that the playlist changed. The date can be late
    /// right after a change, so it isn't asked then.
    private func editorClosed() async {
        if !editorChangedTracks, tracksAreCurrent, datesMatch,
           let fresh = try? await catalog.playlist(id: summary.id),
           fresh.lastModifiedAt != nil, fresh.lastModifiedAt == playlist?.lastModifiedAt {
            playlist = fresh
            saveCache()
            return
        }
        await reload()
    }

    /// True while a saved list, which may be only its first pages, is on
    /// screen and Tidal hasn't confirmed it.
    private var needsReload: Bool { loader.isFromCache && !tracksAreCurrent }

    /// Every track.
    private func loadEverything() async {
        if needsReload, network.kind != .offline { await reload() }
        await loader.loadAll(catalog)
    }

    /// Plays rows at once. With `addsRest` the tracks that haven't loaded
    /// follow when they have.
    private func play(_ rows: [Track], startAt index: Int, addsRest: Bool) {
        guard addsRest else { return player.play(rows, context: context, startAt: index) }
        let ids = rows.map(\.id)
        let loader = self.loader
        player.play(rows, context: context, startAt: index, rest: {
            await loadEverything()
            return rest(of: loader.items.map(\.track), after: ids, id: { $0.id })
        })
    }

    /// Removes one row from the playlist in Tidal, then from the page.
    private func remove(_ track: Track, at index: Int) async {
        do {
            if try await !removeKnown([index: track]) {
                guard let item = try await playlistItem(for: track, at: index) else {
                    navigation.showToast("\(track.title) isn't in \(shown.name) anymore")
                    await reload()
                    return
                }
                try await catalog.removeItems([item], fromPlaylist: summary.id)
            }
            navigation.showToast("Removed \(track.title) from \(shown.name)")
            guard loader.items.indices.contains(index), loader.items[index].track.id == track.id else {
                // The list changed while Tidal worked, so load it again.
                await reload()
                return
            }
            loader.remove(at: index)
            // The new lastModifiedAt keeps the saved list valid.
            if let fresh = try? await catalog.playlist(id: summary.id) { playlist = fresh }
            saveCache()
        } catch {
            navigation.showToast("Tidal didn't remove it: \(error.localizedDescription)")
        }
    }

    /// Removes rows with the ids that came with them. False when nothing was
    /// removed, because an id is missing or the playlist has changed, and the
    /// items have to be looked up.
    private func removeKnown(_ picked: [Int: Track]) async throws -> Bool {
        guard !loader.isFromCache || tracksAreCurrent, let items = loader.items.items(for: picked), !items.isEmpty else { return false }
        do {
            try await removeInTurn(items)
        } catch let refused as RefusedRemoval {
            // Once some are gone, another look could find the second copy of
            // a removed track.
            guard refused.removed == 0, case let TidalError.http(status, _) = refused.error, [400, 404, 409].contains(status) else {
                throw refused.error
            }
            return false
        }
        return true
    }

    private struct RefusedRemoval: Error {
        /// How many were removed before the failure.
        let removed: Int
        let error: Error
    }

    /// Tidal takes at most 20 items per request.
    private func removeInTurn(_ items: [PlaylistItem]) async throws {
        for start in stride(from: 0, to: items.count, by: 20) {
            do {
                try await catalog.removeItems(Array(items[start..<min(start + 20, items.count)]), fromPlaylist: summary.id)
            } catch {
                throw RefusedRemoval(removed: start, error: error)
            }
        }
    }

    /// Tidal's item for the row at `index`. A track can be in a playlist
    /// twice, so the item at the same place wins.
    private func playlistItem(for track: Track, at index: Int) async throws -> PlaylistItem? {
        var items: [PlaylistItem] = []
        var cursor: String?
        for _ in 0..<1000 {
            let page = try await catalog.playlistItems(id: summary.id, cursor: cursor)
            items += page.items
            if items.indices.contains(index), items[index].track.id == track.id { return items[index] }
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return items.first { $0.track.id == track.id }
    }

    private func delete() async {
        do {
            try await library.deletePlaylist(id: summary.id)
            DiskCache.remove(key: cacheKey)
            navigation.showToast("Deleted \(shown.name)")
            dismiss()
        } catch {
            navigation.showToast("Tidal didn't delete it: \(error.localizedDescription)")
        }
    }

    private func playAll(shuffle: Bool) async {
        let queueStart = player.queue.entries.first?.id
        if needsReload, network.kind != .offline { await reload() }
        // Something else started while the pages loaded.
        guard player.queue.entries.first?.id == queueStart else { return }
        // The first page is enough to start, when something in it can play.
        if !shuffle, !isNarrowed, !loader.isComplete, !player.playableNow(self.tracks).isEmpty {
            play(self.tracks, startAt: 0, addsRest: true)
            return
        }
        await loader.loadAll(catalog)
        guard player.queue.entries.first?.id == queueStart else { return }
        let tracks = isNarrowed ? rows.map(\.track) : self.tracks
        player.play(tracks, context: context, startAt: shuffle ? nil : 0, shuffle: shuffle)
    }

    /// Removes several rows at once. Each row's place finds its own item,
    /// so one copy of a track that's in the playlist twice stays.
    private func remove(_ picked: [Int: Track]) async {
        do {
            var removed = picked.count
            if try await !removeKnown(picked) {
                let chosen = try await playlistItems(for: picked)
                guard !chosen.isEmpty else {
                    navigation.showToast("Those tracks aren't in \(shown.name) anymore")
                    await reload()
                    return
                }
                do { try await removeInTurn(chosen) } catch let refused as RefusedRemoval { throw refused.error }
                removed = chosen.count
            }
            navigation.showToast("Removed \(trackCount(removed)) from \(shown.name)")
            if removed == picked.count, loader.items.holds(picked) {
                for index in picked.keys.sorted(by: >) { loader.remove(at: index) }
                if let fresh = try? await catalog.playlist(id: summary.id) { playlist = fresh }
                saveCache()
            } else {
                await reload()
            }
        } catch {
            navigation.showToast("Tidal didn't remove them: \(error.localizedDescription)")
            // Some may have gone before the failure.
            await reload()
        }
    }

    /// Tidal's items for the picked rows, looked up in the whole playlist.
    private func playlistItems(for picked: [Int: Track]) async throws -> [PlaylistItem] {
        var items: [PlaylistItem] = []
        var cursor: String?
        for _ in 0..<1000 {
            let page = try await catalog.playlistItems(id: summary.id, cursor: cursor)
            items += page.items
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        var chosen: [PlaylistItem] = []
        var used = Set<String>()
        for (index, track) in picked.sorted(by: { $0.key < $1.key }) {
            let item = items.indices.contains(index) && items[index].track.id == track.id && !used.contains(items[index].itemID)
                ? items[index]
                : items.first { $0.track.id == track.id && !used.contains($0.itemID) }
            if let item {
                chosen.append(item)
                used.insert(item.itemID)
            }
        }
        return chosen
    }
}

// MARK: - Liked tracks

struct FavoriteTracksView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @Environment(DownloadStore.self) private var downloads
    @Environment(NetworkMonitor.self) private var network
    @Environment(LibraryState.self) private var library
    @AppStorage("library.sort.likedTracks") private var sortValue = TrackSort.recent.rawValue
    @State private var list: SavedLoader<Track>
    @State private var query = ""
    @State private var rowCache = RowCache()
    @State private var selection = TrackSelection(context: .favorites)

    private static let sortKey = "library.sort.likedTracks"
    /// The id of the downloaded Liked tracks collection.
    static let downloadID = "liked"

    init() {
        let sort = UserDefaults.standard.string(forKey: Self.sortKey).flatMap(TrackSort.init) ?? .recent
        _list = State(initialValue: Self.makeList(sort))
    }

    private static func makeList(_ sort: TrackSort) -> SavedLoader<Track> {
        SavedLoader(key: "liked-tracks-\(sort.rawValue)", id: \.id) { catalog, cursor in
            try await catalog.favoriteTracks(cursor: cursor, sort: sort)
        }
    }

    private var sort: TrackSort { TrackSort(rawValue: sortValue) ?? .recent }
    private var loader: PagedLoader<Track> { list.loader }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var rows: [(index: Int, track: Track)] {
        rowCache.rows(of: loader.items, query: query, liked: library.knowsLikedTracks ? library.likedIDs : nil)
    }

    /// A track unliked here leaves the list at once.
    private func isStillLiked(_ track: Track) -> Bool {
        !library.knowsLikedTracks || library.isLiked(track.id)
    }

    var body: some View {
        DetailPage(title: "Liked tracks", hero: .symbol("heart.fill")) {
            PageTitle(text: "Liked tracks")
            CollectionDownloadStatus(kind: .liked, id: Self.downloadID)
            DetailActions(isDisabled: loader.items.isEmpty) {
                Task { await playAll(shuffle: false) }
            } shuffle: {
                Task { await playAll(shuffle: true) }
            } menuItems: {
                QueueMenuItems(context: .favorites) { await everyTrack() }
                Button {
                    withAnimation(.snappy) { selection.begin() }
                } label: {
                    Label("Select tracks", systemImage: "checkmark.circle")
                }
                Button {
                    Task {
                        navigation.addToPlaylist = AddToPlaylistRequest(tracks: await everyTrack(), title: "Liked tracks")
                    }
                } label: {
                    Label("Add to playlist", systemImage: "text.badge.plus")
                }
                CollectionDownloadItems(kind: .liked, id: Self.downloadID, name: "Liked tracks", cover: nil) {
                    // A saved list may be only its first pages.
                    await loader.reloadIfSaved(catalog)
                    await loader.loadAll(catalog)
                    return loader.isComplete && !loader.isFromCache ? loader.items.filter(isStillLiked) : nil
                }
            }
            .padding(.top, 4)
            ListFilterBar(query: $query, prompt: "Find in liked tracks") {
                SortPicker(selection: Binding(get: { sort }, set: { sortValue = $0.rawValue }))
            }
        } rows: {
            let shownRows = self.rows
            TrackRows(rows: shownRows, context: .favorites, onAppear: { index in
                if !isSearching { loader.loadMoreIfNeeded(at: index, catalog) }
            }) { index in
                play(shownRows.map(\.track), of: list, startAt: index, addsRest: !isSearching && (!loader.isComplete || loader.isFromCache))
            }
            if isSearching, shownRows.isEmpty, !loader.isLoading {
                Text("No liked tracks match \"\(query)\".")
                    .foregroundStyle(.secondary)
                    .padding(20)
            }
            // Offline, the saved list is on screen, and the banner on Home and
            // Library says why it can't refresh.
            LoadStateRow(isLoading: loader.isLoading, error: network.kind == .offline && !loader.items.isEmpty ? nil : loader.error) {
                Task { await loader.reload(catalog) }
            }
            .padding(20)
        }
        .trackSelection(selection)
        // The checkmarks are kept by row. A page from Tidal can move rows
        // that were saved, so they end when a picked one isn't in its place.
        .onChange(of: loader.items.map(\.id)) { _, new in
            if selection.isActive, !selection.selected.allSatisfy({ new.indices.contains($0.key) && new[$0.key] == $0.value.id }) {
                selection.end()
            }
        }
        .onChange(of: library.additions[.like]) { _, _ in
            // Liked elsewhere in Musa.
            let list = self.list
            Task {
                await list.loader.reload(catalog)
                save(list)
            }
        }
        .task {
            selection.allRows = { rows }
            await loadWithCache()
        }
        .onChange(of: sortValue) { _, _ in
            list = Self.makeList(sort)
            loader.wantsAll = isSearching
            // The checkmarks are kept by row, and the rows just moved.
            selection.end()
            Task { await loadWithCache() }
        }
        .onChange(of: isSearching, initial: true) { _, searching in
            loader.wantsAll = searching
            if searching { Task { await loader.loadAll(catalog) } }
        }
        .onChange(of: loader.isComplete) { _, complete in
            if complete { save(list) }
        }
        .refreshable {
            // Also finds tracks liked in another Tidal app.
            let list = self.list
            async let lists: Void = library.refresh(waitingFor: [.liked])
            await list.loader.reload(catalog)
            await lists
            save(list)
        }
    }

    /// Shows the saved list at once, then the first page from Tidal in front
    /// of it.
    private func loadWithCache() async {
        let list = self.list
        await list.showSaved()
        guard list.loader.isFromCache || list.loader.items.isEmpty else { return }
        await list.loader.reload(catalog)
        save(list)
    }

    private func save(_ list: SavedLoader<Track>) {
        list.save(known: library.knowsLikedTracks ? library.settledLikedIDs : nil)
        // Downloaded liked tracks follow likes and unlikes.
        if list.loader.isComplete, !list.loader.isFromCache, !list.loader.items.isEmpty, list.isOfThisLogin,
           let downloaded = downloads.collection(.liked, id: Self.downloadID) {
            let removed = Set(downloaded.removedIDs ?? [])
            let wanted = list.loader.items.filter { isStillLiked($0) && !removed.contains($0.id) }
            if Set(downloaded.trackIDs) != Set(wanted.filter(\.isStreamable).map(\.id)) {
                downloads.download(
                    .liked, id: Self.downloadID, name: "Liked tracks", cover: nil, tracks: wanted, keepsRemoved: true
                )
            }
        }
    }

    /// Every liked track in the page's order, for playing and adding them. A
    /// saved list that still holds every liked track doesn't load again.
    private func everyTrack() async -> [Track] {
        let list = self.list
        await loadEverything(list)
        return tracks(of: list).filter(isStillLiked)
    }

    /// Loads what is needed to have every track. A saved list may be only
    /// its first pages.
    private func loadEverything(_ list: SavedLoader<Track>) async {
        if network.kind != .offline { await list.loader.reloadIfSaved(catalog) }
        if !isWhole(list) { await list.loader.loadAll(catalog) }
    }

    /// Plays rows of `list` at once. With `addsRest` the tracks that haven't
    /// loaded follow when they have. The page can have another list by then,
    /// after a change of the sort order.
    private func play(_ rows: [Track], of list: SavedLoader<Track>, startAt index: Int, addsRest: Bool) {
        guard addsRest else { return player.play(rows, context: .favorites, startAt: index) }
        let ids = rows.map(\.id)
        player.play(rows, context: .favorites, startAt: index, rest: {
            await loadEverything(list)
            return rest(of: tracks(of: list), after: ids, id: { $0.id }).filter(isStillLiked)
        })
    }

    /// Without the saved rows that a failed page left behind, unless they are
    /// known to be right.
    private func tracks(of list: SavedLoader<Track>) -> [Track] {
        isWhole(list) ? list.loader.items : list.loader.confirmed
    }

    private func isWhole(_ list: SavedLoader<Track>) -> Bool {
        library.knowsLikedTracks && list.isWhole(known: library.likedIDs)
    }

    private func playAll(shuffle: Bool) async {
        let list = self.list
        let queueStart = player.queue.entries.first?.id
        if network.kind != .offline { await list.loader.reloadIfSaved(catalog) }
        // Something else started while the pages loaded.
        guard player.queue.entries.first?.id == queueStart else { return }
        if !isWhole(list) {
            // The first page is enough to start, when something in it can play.
            let first = list.loader.confirmed.filter(isStillLiked)
            if !shuffle, !isSearching, !list.loader.isComplete, !player.playableNow(first).isEmpty {
                play(first, of: list, startAt: 0, addsRest: true)
                return
            }
            await list.loader.loadAll(catalog)
            guard player.queue.entries.first?.id == queueStart else { return }
        }
        let wanted = isSearching ? rows.map(\.track) : tracks(of: list).filter(isStillLiked)
        player.play(wanted, context: .favorites, startAt: shuffle ? nil : 0, shuffle: shuffle)
    }
}

/// An artist's releases in two rows, newest first: albums, then singles and EPs.
struct ArtistReleases {
    let albums: [AlbumEdition]
    let singles: [AlbumEdition]

    init(_ editions: [AlbumEdition]) {
        // ISO dates sort as text. Releases without a date go last.
        let sorted = editions.sorted { ($0.album.releaseDate ?? "") > ($1.album.releaseDate ?? "") }
        albums = sorted.filter { !Self.isSingle($0.album) }
        singles = sorted.filter { Self.isSingle($0.album) }
    }

    /// Albums first, then singles and EPs.
    var all: [Album] { (albums + singles).map(\.album) }

    private static func isSingle(_ album: Album) -> Bool {
        album.albumType == "SINGLE" || album.albumType == "EP"
    }
}

/// Keeps an artist's sorted releases from one redraw to the next.
@MainActor
private final class ReleaseRows {
    private var source: [Album] = []
    private var releases = ArtistReleases([])

    func sorted(_ albums: [Album]) -> ArtistReleases {
        if albums != source {
            source = albums
            releases = ArtistReleases(AlbumEdition.distinct(albums))
        }
        return releases
    }
}

/// One album on an artist page. Tidal lists every edition of a release as an
/// album of its own, such as the clean and explicit versions and regional
/// ones: GNX came six times. The page shows each title and kind once, the
/// explicit edition when there is one.
struct AlbumEdition: Identifiable {
    let album: Album

    var id: String { album.id }

    static func distinct(_ albums: [Album]) -> [AlbumEdition] {
        var positions: [String: Int] = [:]
        var editions: [AlbumEdition] = []
        for album in albums {
            let key = album.title.lowercased() + "|" + (album.albumType ?? "")
            if let position = positions[key] {
                if album.explicit, !editions[position].album.explicit {
                    editions[position] = AlbumEdition(album: album)
                }
            } else {
                positions[key] = editions.count
                editions.append(AlbumEdition(album: album))
            }
        }
        return editions
    }
}
