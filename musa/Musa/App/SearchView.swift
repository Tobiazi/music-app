import SwiftUI

struct SearchView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(SearchHistory.self) private var history
    @Environment(AppNavigation.self) private var navigation
    @State private var query = ""
    @State private var results = SearchResults()
    @State private var resultsQuery = ""
    @State private var scope: Scope = .tracks
    @State private var isSearching = false
    @State private var error: String?

    enum Scope: String, CaseIterable, Identifiable {
        case tracks, albums, artists, playlists

        var id: String { rawValue }

        var title: String {
            switch self {
            case .tracks: "Tracks"
            case .albums: "Albums"
            case .artists: "Artists"
            case .playlists: "Playlists"
            }
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        List {
            if trimmedQuery.isEmpty {
                if history.queries.isEmpty {
                    ContentUnavailableView(
                        "Search Tidal",
                        systemImage: "magnifyingglass",
                        description: Text("Find tracks, albums, artists and playlists.")
                    )
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(history.queries, id: \.self) { past in
                            HStack(spacing: 12) {
                                Button {
                                    query = past
                                } label: {
                                    Label(past, systemImage: "clock.arrow.circlepath")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    withAnimation { history.remove(past) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(past) from recent searches")
                            }
                        }
                    } header: {
                        HStack {
                            Text("Recent searches")
                            Spacer()
                            Button("Clear") { withAnimation { history.clear() } }
                                .font(.footnote.weight(.semibold))
                        }
                    }
                }
            } else {
                Picker("Type", selection: $scope) {
                    ForEach(Scope.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                resultRows

                LoadStateRow(isLoading: isSearching, error: error) {
                    Task { await search(trimmedQuery, debounce: false) }
                }
                if !isSearching, error == nil, !resultsQuery.isEmpty, isScopeEmpty {
                    Text("No \(scope.title.lowercased()) found for \"\(resultsQuery)\".")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tracks, albums, artists")
        .autocorrectionDisabled()
        .onSubmit(of: .search) { history.add(trimmedQuery) }
        .task(id: trimmedQuery) {
            await search(trimmedQuery, debounce: true)
        }
        .onChange(of: trimmedQuery.isEmpty, initial: true) { _, isEmpty in
            navigation.searchLocksPaging = !isEmpty
        }
        // Opening a result keeps the search in the history. A tap gesture on
        // the rows did this before, but it took the taps from the links.
        .onChange(of: navigation.searchPath.count) { old, new in
            if new > old, !resultsQuery.isEmpty { history.add(resultsQuery) }
        }
    }

    @ViewBuilder private var resultRows: some View {
        let context = PlayContext(kind: .search, id: nil, name: resultsQuery)
        switch scope {
        case .tracks:
            ForEach(Array(results.tracks.enumerated()), id: \.offset) { index, track in
                TrackRow(track: track, context: context) {
                    history.add(resultsQuery)
                    player.play(results.tracks, context: context, startAt: index)
                }
            }
        case .albums:
            ForEach(results.albums) { album in
                NavigationLink(value: Route.album(album.ref)) { AlbumRow(album: album) }
            }
        case .artists:
            ForEach(results.artists) { artist in
                NavigationLink(value: Route.artist(artist.ref)) { ArtistRow(artist: artist) }
            }
        case .playlists:
            ForEach(results.playlists) { playlist in
                NavigationLink(value: Route.playlist(playlist)) { PlaylistRow(playlist: playlist) }
            }
        }
    }

    private var isScopeEmpty: Bool {
        switch scope {
        case .tracks: results.tracks.isEmpty
        case .albums: results.albums.isEmpty
        case .artists: results.artists.isEmpty
        case .playlists: results.playlists.isEmpty
        }
    }

    private func search(_ text: String, debounce: Bool) async {
        guard !text.isEmpty else {
            results = SearchResults()
            resultsQuery = ""
            error = nil
            isSearching = false
            return
        }
        if debounce {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
        }
        isSearching = true
        do {
            let found = try await catalog.search(text)
            guard !Task.isCancelled else { return }
            results = found
            resultsQuery = text
            error = nil
        } catch {
            if !Task.isCancelled, !PagedLoader<Track>.isCancellation(error) {
                self.error = error.localizedDescription
            }
        }
        if !Task.isCancelled { isSearching = false }
    }
}
