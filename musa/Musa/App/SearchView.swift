import SwiftUI

/// Search in two steps. While typing, one list mixes tracks, artists, albums
/// and playlists, most relevant first. Pressing Search keeps that list and
/// pins a bar above it that narrows it to one kind.
struct SearchView: View {
    @Environment(TidalCatalog.self) private var catalog
    @Environment(MusaPlayer.self) private var player
    @Environment(SearchHistory.self) private var history
    @Environment(AppNavigation.self) private var navigation
    @Environment(BrowseStore.self) private var browse
    @State private var query = ""
    /// The mixed list for `hitsQuery`.
    @State private var hits: [SearchHit] = []
    @State private var hitsQuery = ""
    /// The lists of the last searches, so typing or tapping one again
    /// doesn't ask Tidal.
    @State private var answers = RecentAnswers<[SearchHit]>(limit: 30, maxAge: 600)
    /// The text whose list Tidal is being asked for.
    @State private var requested: String?
    /// Longer lists of each kind, loaded when Search is pressed.
    @State private var results = SearchResults()
    @State private var resultsQuery = ""
    /// The query that Search was pressed for. Typing again clears it.
    @State private var submittedQuery: String?
    @State private var filter: Filter = .all
    @State private var isSearching = false
    @State private var error: String?
    /// Why the longer lists of a submitted search didn't load.
    @State private var resultsError: String?
    @FocusState private var searchFieldIsFocused: Bool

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
        MusaList(rows: .page) {
            if trimmedQuery.isEmpty {
                historyRows
                BrowseSections(modules: browse.modules)
                if browse.modules.isEmpty {
                    LoadStateRow(isLoading: browse.isLoading, error: browse.error) {
                        Task { await browse.refresh(catalog) }
                    }
                }
            } else if let link = TidalLink(text: trimmedQuery) {
                Button {
                    Task { await navigation.open(link, catalog: catalog, player: player) }
                } label: {
                    Label("Open this Tidal link", systemImage: "link")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                }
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
                    if isSubmitted, filter != .all, resultsQuery != trimmedQuery {
                        LoadStateRow(isLoading: resultsError == nil, error: resultsError) {
                            Task { await loadResults(trimmedQuery) }
                        }
                    } else {
                        Text(emptyText)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .animation(.snappy, value: isSubmitted)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tracks, albums, artists")
        .searchFocused($searchFieldIsFocused)
        .autocorrectionDisabled()
        // A second tap on the Search tab brings up the keyboard.
        .onChange(of: navigation.searchFocusRequest) { _, _ in
            searchFieldIsFocused = true
        }
        .onSubmit(of: .search) {
            searchFieldIsFocused = false
            if let link = TidalLink(text: trimmedQuery) {
                Task { await navigation.open(link, catalog: catalog, player: player) }
            } else {
                submit(trimmedQuery)
            }
        }
        .task(id: trimmedQuery) {
            guard TidalLink(text: trimmedQuery) == nil else { return }
            await loadHits(trimmedQuery, debounce: true)
        }
        .task { await browse.refreshIfStale(catalog) }
        .refreshable {
            if trimmedQuery.isEmpty { await browse.refresh(catalog) }
        }
        .onChange(of: trimmedQuery.isEmpty, initial: true) { _, isEmpty in
            navigation.searchLocksPaging = !isEmpty
        }
    }

    // MARK: - Pieces

    @ViewBuilder private var historyRows: some View {
        if history.entries.isEmpty, browse.modules.isEmpty, !browse.isLoading {
            ContentUnavailableView(
                "Search Tidal",
                systemImage: "magnifyingglass",
                description: Text("Find tracks, albums, artists and playlists, or paste a Tidal link.")
            )
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if !history.entries.isEmpty {
            Section {
                ForEach(history.entries.prefix(browse.modules.isEmpty ? 30 : 8)) { entry in
                    HStack(spacing: 12) {
                        if case let .track(track) = entry {
                            // The full track row, so a swipe right queues the
                            // track and a long press opens its menu.
                            TrackRow(track: track, context: context) {
                                openEntry(entry)
                            }
                        } else {
                            Button {
                                openEntry(entry)
                            } label: {
                                entryLabel(entry)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            withAnimation { history.remove(entry) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove from recent searches")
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

    @ViewBuilder private func entryLabel(_ entry: SearchHistoryEntry) -> some View {
        switch entry {
        case let .query(text):
            Label(text, systemImage: "clock.arrow.circlepath")
        case let .track(track):
            resultLabel(.track(track))
        case let .album(album):
            resultLabel(.album(album))
        case let .artist(artist):
            resultLabel(.artist(artist))
        case let .playlist(playlist):
            resultLabel(.playlist(playlist))
        }
    }

    private func openEntry(_ entry: SearchHistoryEntry) {
        switch entry {
        case let .query(text):
            query = text
            submit(text)
        case let .track(track): open(.track(track), tracks: [track])
        case let .album(album): open(.album(album), tracks: [])
        case let .artist(artist): open(.artist(artist), tracks: [])
        case let .playlist(playlist): open(.playlist(playlist), tracks: [])
        }
    }

    /// Plays a track or opens a page, and keeps the result in the history in
    /// place of the text that found it.
    private func open(_ hit: SearchHit, tracks: [Track]) {
        history.add(hit, foundWith: trimmedQuery)
        switch hit {
        case let .track(track):
            let index = tracks.firstIndex { $0.id == track.id } ?? 0
            player.play(tracks.isEmpty ? [track] : tracks, context: context, startAt: index)
        case let .album(album): navigation.open(.album(album.ref))
        case let .artist(artist): navigation.open(.artist(artist.ref))
        case let .playlist(playlist): navigation.open(.playlist(playlist))
        }
    }

    /// An album, artist, playlist or track as a row with its kind.
    private func resultLabel(_ hit: SearchHit) -> ResultRow {
        switch hit {
        case let .track(track):
            ResultRow(imageURL: track.coverURL(width: 160), title: track.displayTitle, subtitle: "Track · \(track.artistNames)")
        case let .album(album):
            ResultRow(
                imageURL: album.cover?.url(width: 160),
                title: album.title,
                subtitle: [albumKind(album), album.artistNames, album.year].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            )
        case let .artist(artist):
            ResultRow(imageURL: artist.picture?.url(width: 160), title: artist.name, subtitle: "Artist", circle: true)
        case let .playlist(playlist):
            ResultRow(
                imageURL: playlist.cover?.url(width: 160),
                title: playlist.name,
                subtitle: playlist.numberOfItems > 0 ? "Playlist · \(trackCount(playlist.numberOfItems))" : "Playlist"
            )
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
                open(.track(track), tracks: tracks)
            }
        case .album, .artist, .playlist:
            // A button rather than a NavigationLink, so the result goes into
            // the history as it opens.
            Button {
                open(hit, tracks: [])
            } label: {
                HStack {
                    resultLabel(hit)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
        trimmedQuery.isEmpty ? .search : PlayContext(kind: .search, id: nil, name: trimmedQuery)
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
        // Doesn't wait for the pause after typing, or for the request that
        // typing has started already.
        Task { await loadHits(text, debounce: false) }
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
        if showAnswer(for: text) { return }
        if debounce, text != submittedQuery {
            try? await Task.sleep(for: .milliseconds(350))
            // Search may have been pressed during the pause.
            guard !Task.isCancelled, !showAnswer(for: text) else { return }
        }
        guard requested != text else { return }
        requested = text
        defer { if requested == text { requested = nil } }
        isSearching = true
        error = nil
        do {
            let found = try await catalog.searchTopHits(text)
            answers.keep(found, for: text)
            // A Retry for text that has since changed mustn't replace newer hits.
            guard !Task.isCancelled, text == trimmedQuery else { return }
            hits = found
            hitsQuery = text
            error = nil
        } catch {
            if !Task.isCancelled, text == trimmedQuery, !PagedLoader<Track>.isCancellation(error) {
                self.error = error.localizedDescription
            }
        }
        if !Task.isCancelled, text == trimmedQuery { isSearching = false }
    }

    /// Shows the list kept from an earlier search for `text`. False when
    /// there is none.
    private func showAnswer(for text: String) -> Bool {
        guard text == trimmedQuery, let found = answers.answer(for: text) else { return false }
        hits = found
        hitsQuery = text
        error = nil
        // A request for other text, cut short by typing, leaves it true.
        isSearching = false
        return true
    }

    private func loadResults(_ text: String) async {
        guard resultsQuery != text else { return }
        resultsError = nil
        do {
            let found = try await catalog.search(text)
            guard submittedQuery == text else { return }
            results = found
            resultsQuery = text
        } catch {
            if submittedQuery == text { resultsError = error.localizedDescription }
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
