import XCTest
@testable import Musa

/// The library's logic that runs without Tidal: picking, finding and sorting
/// tracks, artist releases, recent searches and saved lists.
@MainActor
final class LibraryTests: XCTestCase {
    private func track(
        _ id: String, _ title: String = "Title", version: String? = nil, artist: String = "Artist",
        album: String? = nil, duration: Double = 180
    ) -> Track {
        Track(
            id: id, title: title, version: version, artists: [ArtistRef(id: "a-\(artist)", name: artist)],
            album: album.map { AlbumRef(id: "al-\($0)", title: $0, cover: nil) }, duration: duration,
            isrc: nil, explicit: false, mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
        )
    }

    private func album(_ id: String, _ title: String, type: String? = "ALBUM", date: String? = nil, explicit: Bool = false) -> Album {
        Album(
            id: id, title: title, artists: [], cover: nil, releaseDate: date, numberOfItems: 1, duration: 60,
            albumType: type, mediaTags: [], explicit: explicit
        )
    }

    private func rows(_ tracks: [Track]) -> [(index: Int, track: Track)] {
        tracks.enumerated().map { (index: $0.offset, track: $0.element) }
    }

    // MARK: - Finding

    func testFindIgnoresCaseAndOuterSpaces() {
        let song = track("1", "Get Lucky", version: "Radio Edit", artist: "Daft Punk", album: "Random Access Memories")
        for query in ["", "   ", "get", " LUCKY ", "radio edit", "daft", "memories"] {
            XCTAssertTrue(song.matches(query), query)
        }
        XCTAssertFalse(song.matches("discovery"))
        XCTAssertFalse(track("2").matches("memories"), "a track without an album")
    }

    /// The search compares accents.
    func testFindIgnoresAccents() {
        XCTAssertTrue(track("1", "Halo", artist: "Beyoncé").matches("beyonce"))
        XCTAssertTrue(track("2", "Déjà Vu").matches("deja vu"))
        XCTAssertTrue(album("3", "Café del Mar").matches("cafe"))
    }

    /// The keyboard may type a curly apostrophe.
    func testFindTreatsApostrophesAlike() {
        XCTAssertTrue(track("1", "Don't Stop").matches("don\u{2019}t"))
        XCTAssertTrue(track("2", "Don\u{2019}t Stop").matches("don't"))
    }

    // MARK: - Sorting

    func testSortKeepsPlacesOfRepeatedTracks() {
        let list = [track("x", "b"), track("y", "a"), track("x", "b"), track("z", "a")]
        XCTAssertEqual(TrackOrder.original.sorted(rows(list)).map(\.index), [0, 1, 2, 3])
        // Rows that compare equal stay in playlist order.
        XCTAssertEqual(TrackOrder.title.sorted(rows(list)).map(\.index), [1, 3, 0, 2])
    }

    func testSortFoldsCaseAndAccents() {
        let list = [track("1", "Zebra"), track("2", "état"), track("3", "Eagle"), track("4", "apple")]
        XCTAssertEqual(TrackOrder.title.sorted(rows(list)).map(\.track.id), ["4", "3", "2", "1"])
    }

    func testSortByAlbumArtistAndLength() {
        let list = [
            track("1", artist: "B", album: "Z", duration: 300), track("2", artist: "a", duration: 0),
            track("3", artist: "C", album: "m", duration: 100),
        ]
        XCTAssertEqual(TrackOrder.album.sorted(rows(list)).map(\.track.id), ["2", "3", "1"])
        XCTAssertEqual(TrackOrder.artist.sorted(rows(list)).map(\.track.id), ["2", "1", "3"])
        XCTAssertEqual(TrackOrder.duration.sorted(rows(list)).map(\.track.id), ["2", "3", "1"])
        for order in TrackOrder.allCases { XCTAssertTrue(order.sorted([]).isEmpty) }
    }

    // MARK: - Picking

    func testPickedTracksComeInPageOrderAndCopiesArePickedApart() {
        let selection = TrackSelection(context: .queue)
        selection.begin()
        selection.toggle(4, track("same"))
        selection.toggle(1, track("same"))
        selection.toggle(3, track("other"))
        XCTAssertEqual(selection.tracks.map(\.id), ["same", "other", "same"])
        selection.toggle(1, track("same"))
        XCTAssertFalse(selection.isSelected(1))
        XCTAssertTrue(selection.isSelected(4))
        selection.end()
        XCTAssertFalse(selection.isActive)
        XCTAssertTrue(selection.tracks.isEmpty)
    }

    func testBeginStartsOver() {
        let selection = TrackSelection(context: .queue)
        selection.begin(with: 2, track: track("a"))
        XCTAssertEqual(selection.tracks.map(\.id), ["a"])
        selection.begin(with: 5)
        XCTAssertTrue(selection.isActive)
        XCTAssertTrue(selection.tracks.isEmpty, "an index without a track picks nothing")
    }

    func testSelectAllAndNone() {
        let list = [track("a"), track("b"), track("a")]
        let selection = TrackSelection(context: .queue)
        selection.allRows = { list.enumerated().map { (index: $0.offset, track: $0.element) } }
        selection.begin()
        selection.selectAll()
        XCTAssertEqual(selection.tracks.map(\.id), ["a", "b", "a"])
        selection.selectAll()
        XCTAssertTrue(selection.selected.isEmpty)
    }

    /// As many rows are found as were picked
    /// before the search, so Select all clears the picks.
    func testSelectAllPicksTheFoundRowsWhenAsManyOthersArePicked() {
        let selection = TrackSelection(context: .queue)
        selection.begin()
        for index in 0..<3 { selection.toggle(index, track("old\(index)")) }
        let found = (5..<8).map { (index: $0, track: self.track("new\($0)")) }
        selection.allRows = { found }
        selection.selectAll()
        for index in 5..<8 { XCTAssertTrue(selection.isSelected(index), "row \(index)") }
    }

    /// Select all in a search drops the rows
    /// picked before it.
    func testSelectAllKeepsRowsPickedInAnEarlierSearch() {
        let selection = TrackSelection(context: .queue)
        selection.begin()
        selection.toggle(0, track("old"))
        let found = (5..<8).map { (index: $0, track: self.track("new\($0)")) }
        selection.allRows = { found }
        selection.selectAll()
        XCTAssertTrue(selection.isSelected(0))
        XCTAssertEqual(selection.selected.count, 4)
    }

    // MARK: - Releases

    func testEditionsKeepTheExplicitOneInTheFirstPlace() {
        let editions = AlbumEdition.distinct([
            album("1", "GNX"), album("2", "Other"), album("3", "gnx", explicit: true), album("4", "GNX", explicit: true),
            album("5", "GNX", type: "SINGLE"), album("6", "GNX", type: nil),
        ])
        XCTAssertEqual(editions.map(\.id), ["3", "2", "5", "6"])
        XCTAssertTrue(AlbumEdition.distinct([]).isEmpty)
    }

    func testReleasesNewestFirstAndDatelessLast() {
        let releases = ArtistReleases(AlbumEdition.distinct([
            album("1", "No date"), album("2", "Old", date: "1999-01-01"), album("3", "New", date: "2024-05-01"),
            album("4", "Single", type: "SINGLE", date: "2023-01-01"), album("5", "EP", type: "EP", date: "2025-01-01"),
        ]))
        XCTAssertEqual(releases.albums.map(\.id), ["3", "2", "1"])
        XCTAssertEqual(releases.singles.map(\.id), ["5", "4"])
        XCTAssertEqual(releases.all.map(\.id), ["3", "2", "1", "5", "4"])
    }

    // MARK: - Saved lists

    func testASavedListCountsAsCompleteUntilItReloads() {
        let loader = PagedLoader<Track> { _, _ in throw CancellationError() }
        loader.show(cached: [track("a"), track("b"), track("c")])
        XCTAssertTrue(loader.isComplete)
        XCTAssertTrue(loader.isFromCache)
        loader.show(cached: [track("z")])
        XCTAssertEqual(loader.items.map(\.id), ["a", "b", "c"], "a second saved list doesn't replace the first")
        loader.remove(at: 3)
        loader.remove(at: -1)
        XCTAssertEqual(loader.items.count, 3)
        loader.remove(at: 1)
        XCTAssertEqual(loader.items.map(\.id), ["a", "c"])
    }

    func testCachedPlaylistKeepsRepeatedTracks() throws {
        let playlist = Playlist(
            id: "p", name: "Näin", description: nil, cover: nil, numberOfItems: 2, duration: 360,
            playlistType: "USER", lastModifiedAt: "2026-12-01T10:00:00Z", accessType: "UNLISTED"
        )
        let saved = CachedPlaylist(playlist: playlist, tracks: [track("a"), track("a")], isComplete: false)
        let read = try JSONDecoder().decode(CachedPlaylist.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(read.playlist, playlist)
        XCTAssertFalse(read.playlist.isPublic)
        XCTAssertEqual(read.tracks.map(\.id), ["a", "a"])
        XCTAssertFalse(read.isComplete)
    }

    // MARK: - Pages

    /// Answers pages by cursor, and counts the requests.
    @MainActor
    private final class Pages {
        var pages: [String?: Page<Int>] = [:]
        var requests: [String?] = []
        var failsNext = false
        var delay = Duration.zero

        func loader() -> PagedLoader<Int> {
            PagedLoader<Int> { [self] _, cursor in
                requests.append(cursor)
                if delay > .zero { try await Task.sleep(for: delay) }
                if failsNext {
                    failsNext = false
                    throw URLError(.timedOut)
                }
                return pages[cursor] ?? Page(items: [], nextCursor: nil)
            }
        }
    }

    private lazy var catalog = TidalCatalog(auth: TidalAuth())

    func testPagesWithoutItemsAreSkipped() async {
        let source = Pages()
        source.pages = [
            nil: Page(items: [], nextCursor: "a"), "a": Page(items: [1], nextCursor: "b"),
            "b": Page(items: [], nextCursor: "c"), "c": Page(items: [2], nextCursor: nil),
        ]
        let loader = source.loader()
        await loader.loadFirst(catalog)
        XCTAssertEqual(loader.items, [1])
        XCTAssertFalse(loader.isComplete)
        await loader.loadMore(catalog)
        XCTAssertEqual(loader.items, [1, 2])
        XCTAssertTrue(loader.isComplete)
    }

    /// A page that failed earlier stopped "Play" at the pages before it.
    func testLoadingAllTriesAFailedPageAgain() async {
        let source = Pages()
        source.pages = [nil: Page(items: [1], nextCursor: "a"), "a": Page(items: [2], nextCursor: nil)]
        let loader = source.loader()
        await loader.loadFirst(catalog)
        source.failsNext = true
        await loader.loadMore(catalog)
        XCTAssertNotNil(loader.error)
        await loader.loadAll(catalog)
        XCTAssertEqual(loader.items, [1, 2])
        XCTAssertNil(loader.error)
    }

    /// "Play" pressed while a saved list is being replaced waits for the real one.
    func testLoadingAllWaitsForTheRealList() async {
        let source = Pages()
        source.delay = .milliseconds(300)
        source.pages = [nil: Page(items: [1, 2], nextCursor: "a"), "a": Page(items: [3], nextCursor: nil)]
        let loader = source.loader()
        loader.show(cached: [1])
        let reload = Task { await loader.reload(catalog) }
        while !loader.isLoading { await Task.yield() }
        await loader.loadAll(catalog)
        await reload.value
        XCTAssertEqual(loader.items, [1, 2, 3])
        XCTAssertFalse(loader.isFromCache)
    }

    /// Reloads asked for during a load share one that starts after it.
    func testManyReloadsShareOne() async {
        let source = Pages()
        source.delay = .milliseconds(300)
        source.pages = [nil: Page(items: [1], nextCursor: nil)]
        let loader = source.loader()
        let first = Task { await loader.reload(catalog) }
        while !loader.isLoading { await Task.yield() }
        let others = (0..<5).map { _ in Task { await loader.reload(catalog) } }
        await first.value
        for other in others { await other.value }
        XCTAssertEqual(source.requests.count, 2)
        XCTAssertEqual(loader.items, [1])
    }

    // MARK: - Words

    func testCountsAndTypes() {
        XCTAssertEqual([0, 1, 2].map { trackCount($0) }, ["0 tracks", "1 track", "2 tracks"])
        XCTAssertEqual(album("1", "A", type: "EP").typeName, "EP")
        XCTAssertEqual(album("1", "A", type: "SINGLE").typeName, "Single")
        XCTAssertNil(album("1", "A", type: nil).typeName)
    }

    // MARK: - Recent searches

    func testHistoryEntriesOfDifferentKindsDoNotCollide() throws {
        let entries: [SearchHistoryEntry] = [
            .query("1"), .track(track("1")), .album(album("1", "A")), .artist(Artist(id: "1", name: "A", picture: nil)),
        ]
        XCTAssertEqual(Set(entries.map(\.id)).count, 4)
        XCTAssertEqual(SearchHistoryEntry.query("ABBA").id, SearchHistoryEntry.query("abba").id)
        let read = try JSONDecoder().decode([SearchHistoryEntry].self, from: JSONEncoder().encode(entries))
        XCTAssertEqual(read, entries)
    }

    func testSearchHistoryDropsRepeatsAndStopsAtThirty() {
        let key = "search.history.entries"
        let before = UserDefaults.standard.data(forKey: key)
        defer {
            if let before { UserDefaults.standard.set(before, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let history = SearchHistory()
        history.clear()
        history.add("   ")
        XCTAssertTrue(history.entries.isEmpty)
        for number in 0..<35 { history.add("search \(number)") }
        XCTAssertEqual(history.entries.count, 30)
        XCTAssertEqual(history.entries.first, .query("search 34"))
        history.add(" SEARCH 20 ")
        XCTAssertEqual(history.entries.count, 30)
        XCTAssertEqual(history.entries.first, .query("SEARCH 20"))
        history.add(.track(track("t")), foundWith: "search 20")
        XCTAssertEqual(history.entries.first?.id, "track-t")
        XCTAssertFalse(history.entries.contains { $0.id == "query-search 20" })
        XCTAssertEqual(SearchHistory().entries, history.entries, "read again from the phone")
    }
}
