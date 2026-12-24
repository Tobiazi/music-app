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
}
