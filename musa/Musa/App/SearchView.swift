import SwiftUI

/// Search in two steps. While typing, one list mixes tracks, artists, albums
/// and playlists, most relevant first. Pressing Search keeps that list and
/// pins a bar above it that narrows it to one kind.
struct SearchView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(SearchHistory.self) private var history
    @Environment(AppNavigation.self) private var navigation
    @State private var query = ""
    /// The mixed list for `hitsQuery`.
    @State private var hits: [SearchHit] = []
    @State private var hitsQuery = ""
    /// Longer lists of each kind, loaded when Search is pressed.
    @State private var results = SearchResults()
    @State private var resultsQuery = ""
    /// The query that Search was pressed for. Typing again clears it.
    @State private var submittedQuery: String?
    @State private var filter: Filter = .all
    @State private var isSearching = false
    @State private var error: String?

    enum Filter: String, CaseIterable, Identifiable {
        case all, tracks, artists, albums, playlists

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "All"
            case .tracks: "Tracks"
            case .artists: "Artists"
            case .albums: "Albums"
            case .playlists: "Playlists"
            }
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSubmitted: Bool {
        submittedQuery != nil && submittedQuery == trimmedQuery
    }

    var body: some View {
        List {
            if trimmedQuery.isEmpty {
                historyRows
            } else {
                if isSubmitted {
                    // A row of the list rather than a bar pinned over it, which
                    // left a dark strip between the filters and the results.
                    filterBar
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                let shown = shownHits
                ForEach(shown) { hit in
                    hitRow(hit, in: shown)
                }
                LoadStateRow(isLoading: isSearching, error: error) {
                    Task { await loadHits(trimmedQuery, debounce: false) }
                }
                if !isSearching, error == nil, hitsQuery == trimmedQuery, shown.isEmpty {
                    Text(emptyText)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .animation(.snappy, value: isSubmitted)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tracks, albums, artists")
        .autocorrectionDisabled()
        .onSubmit(of: .search) { submit(trimmedQuery) }
        .task(id: trimmedQuery) {
            await loadHits(trimmedQuery, debounce: true)
        }
        .onChange(of: trimmedQuery.isEmpty, initial: true) { _, isEmpty in
            navigation.searchLocksPaging = !isEmpty
        }
        // Opening a result keeps the search in the history.
        .onChange(of: navigation.searchPath.count) { old, new in
            if new > old, !trimmedQuery.isEmpty { history.add(trimmedQuery) }
        }
    }

    // MARK: - Pieces

    @ViewBuilder private var historyRows: some View {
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
                            submit(past)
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
    }

    /// All, Tracks, Artists, Albums and Playlists, pinned above the results.
    private var filterBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { option in
                    let isSelected = filter == option
                    Button {
                        withAnimation(.snappy) { filter = option }
                    } label: {
                        Text(option.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background {
                                if isSelected { Capsule().fill(.tint.opacity(0.22)) }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
        .transition(.opacity)
    }

    @ViewBuilder private func hitRow(_ hit: SearchHit, in shown: [SearchHit]) -> some View {
        switch hit {
        case let .track(track):
            TrackRow(track: track, context: context) {
                let tracks = shown.compactMap { hit -> Track? in
                    if case let .track(track) = hit { return track }
                    return nil
                }
                let index = tracks.firstIndex { $0.id == track.id } ?? 0
                history.add(trimmedQuery)
                player.play(tracks, context: context, startAt: index)
            }
        case let .album(album):
            NavigationLink(value: Route.album(album.ref)) {
                ResultRow(
                    imageURL: album.cover?.url(width: 160),
                    title: album.title,
                    subtitle: [albumKind(album), album.artistNames, album.year].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                )
            }
        case let .artist(artist):
            NavigationLink(value: Route.artist(artist.ref)) {
                ResultRow(imageURL: artist.picture?.url(width: 160), title: artist.name, subtitle: "Artist", circle: true)
            }
        case let .playlist(playlist):
            NavigationLink(value: Route.playlist(playlist)) {
                ResultRow(
                    imageURL: playlist.cover?.url(width: 160),
                    title: playlist.name,
                    subtitle: playlist.numberOfItems > 0 ? "Playlist · \(playlist.numberOfItems) tracks" : "Playlist"
                )
            }
        }
    }

    private func albumKind(_ album: Album) -> String {
        switch album.albumType {
        case "SINGLE": "Single"
        case "EP": "EP"
        default: "Album"
        }
    }

    private var context: PlayContext {
        PlayContext(kind: .search, id: nil, name: trimmedQuery)
    }

    /// The mixed list, narrowed to one kind when a filter is chosen. A kind
    /// shows its top hits first, then the rest of its own list.
    private var shownHits: [SearchHit] {
        guard hitsQuery == trimmedQuery else { return [] }
        guard isSubmitted, filter != .all else { return hits }
        let typed: [SearchHit]
        let matches: (SearchHit) -> Bool
        let current = resultsQuery == trimmedQuery
        switch filter {
        case .all:
            return hits
        case .tracks:
            typed = current ? results.tracks.map(SearchHit.track) : []
            matches = { if case .track = $0 { true } else { false } }
        case .artists:
            typed = current ? results.artists.map(SearchHit.artist) : []
            matches = { if case .artist = $0 { true } else { false } }
        case .albums:
            typed = current ? results.albums.map(SearchHit.album) : []
            matches = { if case .album = $0 { true } else { false } }
        case .playlists:
            typed = current ? results.playlists.map(SearchHit.playlist) : []
            matches = { if case .playlist = $0 { true } else { false } }
        }
        var list = hits.filter(matches)
        var seen = Set(list.map(\.id))
        for hit in typed where !seen.contains(hit.id) {
            list.append(hit)
            seen.insert(hit.id)
        }
        return list
    }

    private var emptyText: String {
        isSubmitted && filter != .all
            ? "No \(filter.title.lowercased()) found for \"\(trimmedQuery)\"."
            : "Nothing found for \"\(trimmedQuery)\"."
    }

    // MARK: - Loading

    private func submit(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        history.add(text)
        submittedQuery = text
        filter = .all
        Task { await loadResults(text) }
    }

    private func loadHits(_ text: String, debounce: Bool) async {
        guard !text.isEmpty else {
            hits = []
            hitsQuery = ""
            error = nil
            isSearching = false
            return
        }
        if debounce, text != submittedQuery {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
        }
        isSearching = true
        do {
            let found = try await catalog.searchTopHits(text)
            guard !Task.isCancelled else { return }
            hits = found
            hitsQuery = text
            error = nil
        } catch {
            if !Task.isCancelled, !PagedLoader<Track>.isCancellation(error) {
                self.error = error.localizedDescription
            }
        }
        if !Task.isCancelled { isSearching = false }
    }

    private func loadResults(_ text: String) async {
        guard resultsQuery != text else { return }
        if let found = try? await catalog.search(text), submittedQuery == text {
            results = found
            resultsQuery = text
        }
    }
}

/// An album, artist or playlist in the search results.
private struct ResultRow: View {
    let imageURL: URL?
    let title: String
    let subtitle: String
    var circle = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: imageURL, size: 48, circle: circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
