import XCTest
@testable import Musa

/// Lists that load page by page under their saved rows.
@MainActor
final class SavedListTests: XCTestCase {
    /// Answers pages by cursor, counts the requests, and can hold them back.
    @MainActor
    private final class Pages<Item> {
        var pages: [String?: Page<Item>] = [:]
        var requests: [String?] = []
        var failsNext = false
        var isHeld = false

        /// `list` in pages of 20.
        init(_ list: [Item]) {
            var start = 0
            repeat {
                let end = min(start + 20, list.count)
                pages[start == 0 ? nil : "\(start)"] = Page(items: Array(list[start..<end]), nextCursor: end < list.count ? "\(end)" : nil)
                start = end
            } while start < list.count
        }

        func answer(_ cursor: String?) async throws -> Page<Item> {
            requests.append(cursor)
            while isHeld { try await Task.sleep(for: .milliseconds(2)) }
            if failsNext {
                failsNext = false
                throw URLError(.timedOut)
            }
            return pages[cursor] ?? Page(items: [], nextCursor: nil)
        }

        func loader() -> PagedLoader<Item> { PagedLoader { [self] _, cursor in try await answer(cursor) } }
    }

    private lazy var catalog = TidalCatalog(auth: TidalAuth())

    /// Waits up to five seconds for something that another task does.
    private func settle(_ message: String = "", _ done: () -> Bool) async throws {
        for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), message)
    }

    // MARK: - Waiting for a load

    func testACancelledCallerDoesNotWaitForTheLoad() async throws {
        let source = Pages(Array(1...5))
        source.isHeld = true
        let loader = source.loader()
        let first = Task { await loader.reload(catalog) }
        try await settle { loader.isLoading }
        let waiters = [
            Task { await loader.reload(catalog) }, Task { await loader.loadAll(catalog) }, Task { await loader.reloadIfSaved(catalog) },
        ]
        await Task.yield()
        for waiter in waiters { waiter.cancel() }
        for waiter in waiters { await waiter.value }
        XCTAssertTrue(loader.isLoading, "they returned while the page still loads")
        source.isHeld = false
        await first.value
        XCTAssertEqual(loader.items, Array(1...5))
        XCTAssertEqual(source.requests.count, 1)
    }

    // MARK: - Saved rows

    /// 60 saved rows. Tidal has two new ones on top and one less.
    func testAReloadPutsItsPagesInFrontOfTheSavedRows() async {
        let source = Pages([100, 101] + Array(1...60).filter { $0 != 30 })
        let loader = source.loader()
        loader.rowID = { "\($0)" }
        loader.show(cached: Array(1...60))
        await loader.reload(catalog)
        XCTAssertEqual(loader.items, [100, 101] + Array(1...60))
        XCTAssertEqual(loader.confirmed, [100, 101] + Array(1...18))
        XCTAssertFalse(loader.isComplete)
        XCTAssertFalse(loader.isFromCache)
        loader.remove(at: 0)
        XCTAssertEqual(loader.confirmedCount, 19)
        await loader.loadMore(catalog)
        XCTAssertEqual(loader.confirmed, [101] + Array(1...39).filter { $0 != 30 })
        XCTAssertEqual(Array(loader.items[loader.confirmedCount...]), [30] + Array(40...60), "row 30 waits for the last page")
        await loader.loadAll(catalog)
        XCTAssertEqual(loader.items, [101] + Array(1...60).filter { $0 != 30 }, "the last page drops what Tidal doesn't have")
        XCTAssertEqual(loader.confirmed, loader.items)
    }

    /// A playlist can hold a track twice, so its reload starts over.
    func testWithoutARowIDTheFirstPageReplacesTheList() async {
        let source = Pages(Array(1...60))
        let loader = source.loader()
        loader.show(cached: Array(1...60))
        await loader.reload(catalog)
        XCTAssertEqual(loader.items, Array(1...20))
        XCTAssertFalse(loader.isComplete)
    }

    func testAFailedReloadKeepsTheSavedRows() async {
        let source = Pages(Array(1...60))
        source.failsNext = true
        let loader = source.loader()
        loader.rowID = { "\($0)" }
        loader.show(cached: Array(1...50))
        await loader.reload(catalog)
        XCTAssertEqual(loader.items, Array(1...50))
        XCTAssertEqual(loader.confirmed, Array(1...50))
        XCTAssertTrue(loader.isFromCache && loader.isComplete)
        XCTAssertNotNil(loader.error)
    }

    // MARK: - Loading ahead

    func testTheNextPageLoadsBeforeTheRowsRunOut() async throws {
        let source = Pages(Array(1...200))
        let loader = source.loader()
        await loader.loadFirst(catalog)
        XCTAssertEqual(loader.items.count, 20)
        loader.loadMoreIfNeeded(at: 5, catalog)
        try await settle { loader.items.count == 40 && !loader.isLoading }
        loader.loadMoreIfNeeded(at: 12, catalog)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(loader.items.count, 40, "a page and more is still ahead")
        // Rows that pass while a page loads count when it's in.
        source.isHeld = true
        loader.loadMoreIfNeeded(at: 25, catalog)
        try await settle { loader.isLoading }
        loader.loadMoreIfNeeded(at: 45, catalog)
        source.isHeld = false
        try await settle { loader.items.count == 80 }
    }

    /// A jump deep into the saved rows loads up to that place.
    func testAJumpIntoSavedRowsLoadsUpToThere() async throws {
        let source = Pages(Array(1...400))
        let loader = source.loader()
        loader.rowID = { "\($0)" }
        loader.show(cached: Array(1...400))
        await loader.reload(catalog)
        source.isHeld = true
        loader.loadMoreIfNeeded(at: 300, catalog)
        try await settle { loader.isLoading }
        // Scrolled back before the page came, so no more pages follow it.
        loader.loadMoreIfNeeded(at: 5, catalog)
        source.isHeld = false
        try await settle { !loader.isLoading }
        XCTAssertEqual(loader.confirmedCount, 40)
        loader.loadMoreIfNeeded(at: 300, catalog)
        try await settle { loader.confirmedCount == 340 && !loader.isLoading }
        XCTAssertEqual(loader.items, Array(1...400))
    }

    func testAFailedPageStopsLoadingAhead() async throws {
        let source = Pages(Array(1...200))
        let loader = source.loader()
        await loader.loadFirst(catalog)
        source.failsNext = true
        loader.loadMoreIfNeeded(at: 19, catalog)
        try await settle { loader.error != nil }
        loader.loadMoreIfNeeded(at: 19, catalog)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(source.requests.count, 2, "Try again is the user's")
    }

    // MARK: - The copy on the phone

    private let key = "test-\(UUID().uuidString)"

    override func tearDown() async throws {
        DiskCache.remove(key: key)
    }

    private func artists(_ numbers: some Sequence<Int>) -> [Artist] {
        numbers.map { Artist(id: "\($0)", name: "Artist \($0)", picture: nil) }
    }

    private func list(_ source: Pages<Artist>) -> SavedLoader<Artist> {
        SavedLoader(key: key, id: \.id) { _, cursor in try await source.answer(cursor) }
    }

    private func ids(_ loader: PagedLoader<Artist>) -> [Int] { loader.items.compactMap { Int($0.id) } }

    /// Saved by 0.14.3 as the items alone.
    func testAListFromBeforeThisVersionStillOpens() async {
        DiskCache.save(artists(1...50), key: key)
        let source = Pages(artists(1...50))
        source.failsNext = true
        let list = list(source)
        await list.showSaved()
        XCTAssertEqual(ids(list.loader), Array(1...50))
        XCTAssertTrue(list.loader.isFromCache)
        await list.loader.reload(catalog)
        list.save()
        XCTAssertEqual(ids(list.loader), Array(1...50), "offline the whole list stays")
        XCTAssertFalse(list.isWhole(known: []), "nobody knows whether the old copy was whole")
    }

    /// Each visit used to save only its first page.
    func testAVisitDoesNotShortenTheSavedList() async {
        DiskCache.save(artists(1...50), key: key)
        let visit = list(Pages(artists([0] + Array(1...50))))
        await visit.showSaved()
        await visit.loader.reload(catalog)
        visit.save()
        // The next visit is offline.
        let source = Pages(artists([]))
        source.failsNext = true
        let next = list(source)
        await next.showSaved()
        await next.loader.reload(catalog)
        XCTAssertEqual(ids(next.loader), Array(0...50))
    }

    func testAListIsWholeOnlyWhenEveryKnownIDIsInIt() async {
        let source = Pages(artists(1...50))
        let first = list(source)
        await first.loader.reload(catalog)
        await first.loader.loadAll(catalog)
        // Tidal counts 99 as liked but doesn't send it.
        first.save(known: Set((1...50).map(String.init) + ["99"]))

        let second = list(source)
        await second.showSaved()
        XCTAssertFalse(second.isWhole(known: []), "Tidal hasn't answered yet")
        await second.loader.reload(catalog)
        XCTAssertFalse(second.loader.isComplete)
        XCTAssertTrue(second.isWhole(known: Set((1...50).map(String.init) + ["99"])))
        XCTAssertTrue(second.isWhole(known: Set((2...50).map(String.init))), "one was unliked elsewhere")
        XCTAssertFalse(second.isWhole(known: Set((1...51).map(String.init))), "one was liked elsewhere")
    }

    /// 0 was liked in another Tidal app. The pull that finds its id fails to
    /// load the tracks, which must not make it one that Tidal doesn't send.
    func testAFailedPullDoesNotMakeAnOldListWhole() async {
        let source = Pages(artists(1...50))
        let first = list(source)
        await first.loader.reload(catalog)
        await first.loader.loadAll(catalog)
        first.save(known: Set((1...50).map(String.init)))
        source.failsNext = true
        await first.loader.reload(catalog)
        XCTAssertTrue(first.loader.isComplete)
        first.save(known: Set((0...50).map(String.init)))

        let second = list(source)
        await second.showSaved()
        await second.loader.reload(catalog)
        XCTAssertTrue(second.isWhole(known: Set((1...50).map(String.init))))
        XCTAssertFalse(second.isWhole(known: Set((0...50).map(String.init))))
    }

    func testAListWholeLongAgoLoadsEveryPage() async {
        DiskCache.save(SavedList(items: artists(1...50), absent: [], wholeAt: Date().addingTimeInterval(-25 * 3600)), key: key)
        let list = list(Pages(artists(1...50)))
        await list.showSaved()
        await list.loader.reload(catalog)
        XCTAssertFalse(list.isWhole(known: ["1"]))
    }

    /// The copy is read on another thread, so Tidal can be first.
    func testTheCopyDoesNotReplaceWhatTidalSent() async {
        DiskCache.save(artists(1...5), key: key)
        let list = list(Pages(artists([])))
        await list.loader.reload(catalog)
        await list.showSaved()
        XCTAssertTrue(list.loader.items.isEmpty, "the user removed everything")
    }

    func testAListOfTheAccountBeforeIsNotSaved() async {
        let list = list(Pages(artists(1...5)))
        await list.loader.reload(catalog)
        DiskCache.startNewAccount()
        list.save()
        let saved = await DiskCache.loadLater(SavedList<Artist>.self, key: key)
        XCTAssertNil(saved)
    }

    // MARK: - Rows

    private static let words = [
        "Love", "love", "LOVE", "\u{c9}lan", "elan", "Y\u{f6}", "yo", "Don\u{2019}t", "don't", "\u{c4}", "a", "\u{df}", "ss",
        "\u{130}", "i", "\u{2026}", "\u{fb01}", "fi", "\u{6771}\u{4eac}", "", "\u{f8}", "o",
    ]

    private func awkwardTracks(_ count: Int) -> [Track] {
        var random = SystemRandomNumberGenerator()
        func words(_ most: Int) -> String {
            (0..<Int.random(in: 0...most, using: &random)).map { _ in Self.words.randomElement(using: &random)! }.joined(separator: " ")
        }
        return (0..<count).map { number in
            Track(
                id: "\(number)", title: words(3), version: Bool.random() ? words(1) : nil,
                artists: [ArtistRef(id: "a", name: words(1))],
                album: Bool.random() ? AlbumRef(id: "b", title: words(2), cover: nil) : nil,
                duration: Double(Int.random(in: 0...4)), isrc: nil, explicit: false, mediaTags: [],
                isStreamable: true, trackNumber: nil, volumeNumber: nil
            )
        }
    }

    /// How the rows were searched and sorted before: sorted first, each text
    /// folded again for each comparison.
    private func rowsAsBefore(_ tracks: [Track], _ query: String, _ order: TrackOrder) -> [Int] {
        func fold(_ value: String) -> String { value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        func finds(_ value: String, _ query: String) -> Bool {
            value.replacingOccurrences(of: "\u{2019}", with: "'")
                .localizedStandardContains(query.replacingOccurrences(of: "\u{2019}", with: "'"))
        }
        let all = tracks.enumerated().map { (index: $0.offset, track: $0.element) }
        let sorted = switch order {
        case .original: all
        case .title: all.sorted { fold($0.track.displayTitle) < fold($1.track.displayTitle) }
        case .artist: all.sorted { fold($0.track.artistNames) < fold($1.track.artistNames) }
        case .album: all.sorted { fold($0.track.album?.title ?? "") < fold($1.track.album?.title ?? "") }
        case .duration: all.sorted { $0.track.duration < $1.track.duration }
        }
        let query = query.trimmingCharacters(in: .whitespaces)
        return sorted.filter { row in
            query.isEmpty || finds(row.track.displayTitle, query) || finds(row.track.artistNames, query)
                || (row.track.album.map { finds($0.title, query) } ?? false)
        }.map(\.index)
    }

    func testRowsComeAsTheyDidBefore() {
        for _ in 0..<4 {
            let tracks = awkwardTracks(40)
            let cache = RowCache()
            for query in Self.words + ["  love ", "\u{2019}", "t d", " "] {
                for order in TrackOrder.allCases {
                    XCTAssertEqual(cache.rows(of: tracks, query: query, order: order).map(\.index), rowsAsBefore(tracks, query, order), "\"\(query)\" by \(order)")
                }
            }
        }
    }

    func testKeptRowsFollowTheListAndTheLikes() {
        let tracks = awkwardTracks(5)
        let cache = RowCache()
        XCTAssertTrue(cache.rows(of: [], query: "").isEmpty)
        XCTAssertEqual(cache.rows(of: tracks, query: "", liked: nil).map(\.index), [0, 1, 2, 3, 4])
        XCTAssertEqual(cache.rows(of: tracks, query: "", liked: ["1", "3"]).map(\.index), [1, 3])
        XCTAssertEqual(cache.rows(of: tracks, query: "", liked: []).map(\.index), [])
        XCTAssertEqual(cache.rows(of: Array(tracks.dropFirst()), query: "", liked: ["1", "3"]).map(\.index), [0, 2])
        XCTAssertEqual(cache.rows(of: Array(tracks.dropFirst()), query: "", liked: nil).map(\.track.id), ["1", "2", "3", "4"])
    }

    // MARK: - Playing before every page has come

    /// Play starts with the first page, and what the loader brings later goes
    /// after it, also when a like puts a new row on top meanwhile.
    func testTheFirstPageAndTheRestAreTheWholeList() async throws {
        for likesMeanwhile in [false, true] {
            let whole = (0..<500).map { "\($0)" }
            let source = Pages(whole)
            let loader = source.loader()
            loader.rowID = { $0 }
            await loader.reload(catalog)
            let played = loader.confirmed
            XCTAssertEqual(source.requests.count, 1, "one request before the music starts")
            XCTAssertEqual(played, Array(whole.prefix(20)))

            source.isHeld = true
            let everything = Task { await loader.loadAll(catalog) }
            try await settle { source.requests.count == 2 }
            if likesMeanwhile { source.pages = Pages(["new"] + whole).pages }
            let again = likesMeanwhile ? Task { await loader.reload(catalog) } : nil
            source.isHeld = false
            await again?.value
            await everything.value
            await loader.loadAll(catalog)
            XCTAssertEqual(loader.items.count, likesMeanwhile ? 501 : 500)
            XCTAssertEqual(played + rest(of: loader.items, after: played, id: { $0 }), whole)
        }
    }

    // MARK: - Playlists

    private func track(_ id: String) throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data(#"{"id":"\#(id)","title":"Title \#(id)","artists":[],"duration":60,"explicit":false,"mediaTags":[],"isStreamable":true}"#.utf8))
    }

    func testAPlaylistSavedBeforeThisVersionStillOpens() throws {
        let file = Data(#"{"playlist":{"id":"p","name":"Mix","numberOfItems":2,"duration":120,"lastModifiedAt":"2026-01-01"},"tracks":[{"id":"a","title":"A","artists":[],"duration":60,"explicit":false,"mediaTags":[],"isStreamable":true},{"id":"a","title":"A","artists":[],"duration":60,"explicit":false,"mediaTags":[],"isStreamable":true}],"isComplete":true}"#.utf8)
        let old = try JSONDecoder().decode(CachedPlaylist.self, from: file)
        XCTAssertTrue(old.isComplete)
        XCTAssertEqual(old.listed.map(\.track.id), ["a", "a"])
        XCTAssertNil(old.listed.allItems, "without ids they are looked up in Tidal")
        XCTAssertNil(old.listed.items(for: [0: old.tracks[0]]))
    }

    func testPlaylistRowsKeepTheirItemIDs() throws {
        let old = try JSONDecoder().decode(
            Playlist.self, from: Data(#"{"id":"p","name":"Mix","numberOfItems":3,"duration":180}"#.utf8))
        let listed = try [
            ListedTrack(track: track("a"), itemID: "1"), ListedTrack(track: track("b"), itemID: nil), ListedTrack(track: track("a"), itemID: "3"),
        ]
        let saved = CachedPlaylist(playlist: old, listed: listed, isComplete: false)
        var read = try JSONDecoder().decode(CachedPlaylist.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(read.listed, listed)
        read.itemIDs?.removeLast()
        XCTAssertEqual(read.listed.map(\.itemID), [nil, nil, nil], "ids that don't line up with the tracks aren't used")
    }

    /// The second copy of a track has its own id. A row that moved, or has no
    /// id, is looked up in Tidal.
    func testPickedRowsGiveTheirOwnItems() throws {
        let (a, b) = (try track("a"), try track("b"))
        let listed = [ListedTrack(track: a, itemID: "1"), ListedTrack(track: b, itemID: nil), ListedTrack(track: a, itemID: "3")]
        XCTAssertEqual(listed.items(for: [2: a])?.map(\.itemID), ["3"])
        XCTAssertEqual(listed.items(for: [2: a, 0: a])?.map(\.itemID), ["1", "3"])
        XCTAssertNil(listed.items(for: [0: a, 1: b]))
        XCTAssertNil(listed.items(for: [0: b]))
        XCTAssertNil(listed.items(for: [3: a]))
        XCTAssertNil(listed.allItems)
        XCTAssertEqual([listed[0], listed[2]].allItems?.map(\.itemID), ["1", "3"])
    }

    // MARK: - Small things that rows and pages ask for often

    func testACoverIsTheSameFileAsBefore() {
        for _ in 0..<2000 {
            let files = (0..<Int.random(in: 0...6)).map { index in
                ImageFile(width: [0, 80, 160, 320, 640, 1080].randomElement()!, url: URL(string: "https://example.com/\(index)")!)
            }
            for width in [0, 1, 160, 320, 1080, 2000] {
                let sorted = files.sorted { $0.width < $1.width }
                let before = (sorted.first { $0.width >= width } ?? sorted.last)?.url
                XCTAssertEqual(Artwork(files: files).url(width: width), before, "\(files.map(\.width)) at \(width)")
            }
        }
    }

    /// Also over the days when the clocks change.
    func testPlaysGroupByTheirDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Helsinki")!
        var time = Date(timeIntervalSince1970: 1_793_000_000)
        var plays: [Date] = []
        for _ in 0..<2000 {
            plays.append(time)
            time -= Double([0, 60, 1800, 3600, 7200, 90_000].randomElement()!)
        }
        // On the border, and one out of order.
        plays.append(calendar.startOfDay(for: time))
        plays.append(calendar.startOfDay(for: time).addingTimeInterval(-1))
        plays.append(plays[0])
        var before: [(day: Date, plays: [Date])] = []
        for play in plays {
            let day = calendar.startOfDay(for: play)
            if before.last?.day == day { before[before.count - 1].plays.append(play) } else { before.append((day, [play])) }
        }
        let groups = groupedByDay(plays, calendar: calendar) { $0 }
        XCTAssertEqual(groups.map(\.day), before.map(\.day))
        XCTAssertEqual(groups.map(\.plays), before.map(\.plays))
        XCTAssertTrue(groupedByDay([Date](), date: { $0 }).isEmpty)
    }

    func testAnswersAreKeptForAWhile() {
        let start = Date()
        var answers = RecentAnswers<Int>(limit: 2, maxAge: 600)
        XCTAssertNil(answers.answer(for: "a", at: start))
        answers.keep(1, for: "a", at: start)
        XCTAssertEqual(answers.answer(for: "a", at: start + 599), 1)
        XCTAssertNil(answers.answer(for: "a", at: start + 600))
        answers.keep(2, for: "b", at: start + 1)
        answers.keep(3, for: "a", at: start + 2)
        answers.keep(4, for: "c", at: start + 3)
        XCTAssertNil(answers.answer(for: "b", at: start + 4), "the oldest one leaves")
        XCTAssertEqual(answers.answer(for: "a", at: start + 4), 3)
        XCTAssertEqual(answers.answer(for: "c", at: start + 4), 4)
    }
}
