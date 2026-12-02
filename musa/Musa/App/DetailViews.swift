import SwiftUI

/// Cover, title and subtitle at the top of a detail screen.
private struct DetailHeader<Subtitle: View>: View {
    let artworkURL: URL?
    var circle = false
    let title: String
    @ViewBuilder let subtitle: Subtitle

    var body: some View {
        VStack(spacing: 8) {
            ArtworkView(url: artworkURL, size: circle ? 160 : 220, circle: circle)
                .shadow(radius: 8, y: 4)
            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            subtitle
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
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

    private var context: PlayContext {
        PlayContext(kind: .album, id: summary.id, name: album?.title ?? summary.title)
    }

    private var volumes: [Int] {
        Array(Set(tracks.map { $0.volumeNumber ?? 1 })).sorted()
    }

    var body: some View {
        List {
            Section {
                DetailHeader(artworkURL: (album?.cover ?? summary.cover)?.url(width: 640), title: album?.title ?? summary.title) {
                    if let album {
                        VStack(spacing: 4) {
                            HStack(spacing: 8) {
                                ForEach(album.artists) { artist in
                                    Button(artist.name) { navigation.open(.artist(artist)) }
                                        .buttonStyle(.borderless)
                                }
                            }
                            .font(.headline)
                            Text(details(album))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                PlayButtons(isDisabled: tracks.isEmpty) {
                    player.play(tracks, context: context, startAt: 0)
                } shuffle: {
                    player.play(tracks, context: context, startAt: nil, shuffle: true)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            ForEach(volumes, id: \.self) { volume in
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                        if (track.volumeNumber ?? 1) == volume {
                            TrackRow(track: track, context: context, number: track.trackNumber ?? index + 1) {
                                player.play(tracks, context: context, startAt: index)
                            }
                        }
                    }
                } header: {
                    if volumes.count > 1 { Text("Disc \(volume)") }
                }
            }

            LoadStateRow(isLoading: isLoading, error: error) {
                Task { await load() }
            }
        }
        .navigationTitle(album?.title ?? summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if album == nil { await load() }
        }
    }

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

    private func load() async {
        isLoading = true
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
        } catch {
            if !PagedLoader<Track>.isCancellation(error) { self.error = error.localizedDescription }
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

    private var context: PlayContext {
        PlayContext(kind: .artist, id: summary.id, name: artist?.name ?? summary.name)
    }

    var body: some View {
        List {
            Section {
                DetailHeader(artworkURL: artist?.picture?.url(width: 640), circle: true, title: artist?.name ?? summary.name) {
                    EmptyView()
                }
                PlayButtons(isDisabled: topTracks.isEmpty) {
                    player.play(topTracks, context: context, startAt: 0)
                } shuffle: {
                    player.play(topTracks, context: context, startAt: nil, shuffle: true)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section {
                Picker("Report plays to Tidal", selection: reportBinding) {
                    ForEach(ArtistReportSetting.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            } footer: {
                Text(settings.reportPlays
                    ? "The overall switch in Settings is on. For a track with several artists, the first listed artist decides."
                    : "The overall switch in Settings is off. For a track with several artists, the first listed artist decides.")
            }

            if !topTracks.isEmpty {
                Section("Top tracks") {
                    let shown = showsAllTracks ? topTracks : Array(topTracks.prefix(5))
                    ForEach(Array(shown.enumerated()), id: \.offset) { index, track in
                        TrackRow(track: track, context: context) {
                            player.play(topTracks, context: context, startAt: index)
                        }
                    }
                    if topTracks.count > 5 {
                        Button(showsAllTracks ? "Show fewer" : "Show all \(topTracks.count)") {
                            showsAllTracks.toggle()
                        }
                    }
                }
            }

            Section("Albums and singles") {
                ForEach(Array(albums.items.enumerated()), id: \.element.id) { index, album in
                    NavigationLink(value: Route.album(album.ref)) { AlbumRow(album: album, showsArtist: false) }
                        .onAppear { albums.loadMoreIfNeeded(at: index, catalog) }
                }
                LoadStateRow(isLoading: albums.isLoading, error: albums.error) {
                    Task { await albums.reload(catalog) }
                }
            }

            LoadStateRow(isLoading: isLoading, error: error) {
                Task { await load() }
            }
        }
        .navigationTitle(artist?.name ?? summary.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if artist == nil { await load() }
            await albums.loadFirst(catalog)
        }
    }

    private var reportBinding: Binding<ArtistReportSetting> {
        let ref = artist?.ref ?? summary
        return Binding(
            get: { settings.reportSetting(for: ref.id) },
            set: { settings.setReportSetting($0, for: ref) }
        )
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            async let details = catalog.artist(id: summary.id)
            async let tracks = catalog.artistTopTracks(id: summary.id, cursor: nil)
            artist = try await details
            topTracks = try await tracks.items
        } catch {
            if !PagedLoader<Track>.isCancellation(error) { self.error = error.localizedDescription }
        }
        isLoading = false
    }
}

// MARK: - Playlist

struct PlaylistView: View {
    let summary: Playlist

    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @State private var playlist: Playlist?
    @State private var loader: PagedLoader<Track>

    init(summary: Playlist) {
        self.summary = summary
        let id = summary.id
        _loader = State(initialValue: PagedLoader { catalog, cursor in
            try await catalog.playlistTracks(id: id, cursor: cursor)
        })
    }

    private var shown: Playlist { playlist ?? summary }

    private var context: PlayContext {
        PlayContext(kind: .playlist, id: summary.id, name: shown.name)
    }

    var body: some View {
        List {
            Section {
                DetailHeader(artworkURL: shown.cover?.url(width: 640), title: shown.name) {
                    VStack(spacing: 4) {
                        if let description = shown.description {
                            Text(description)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                        }
                        Text("\(shown.numberOfItems) tracks · \(formatTotal(shown.duration))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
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
                    TrackRow(track: track, context: context) {
                        player.play(loader.items, context: context, startAt: index)
                    }
                    .onAppear { loader.loadMoreIfNeeded(at: index, catalog) }
                }
                LoadStateRow(isLoading: loader.isLoading, error: loader.error) {
                    Task { await loader.reload(catalog) }
                }
            }
        }
        .navigationTitle(shown.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loader.loadFirst(catalog)
            if playlist == nil { playlist = try? await catalog.playlist(id: summary.id) }
        }
        .refreshable { await loader.reload(catalog) }
    }

    private func playAll(shuffle: Bool) async {
        await loader.loadAll(catalog)
        player.play(loader.items, context: context, startAt: shuffle ? nil : 0, shuffle: shuffle)
    }
}
