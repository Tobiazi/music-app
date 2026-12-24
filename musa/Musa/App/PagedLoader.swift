import Foundation
import Observation

/// Loads a paged list one page at a time.
@MainActor
@Observable
final class PagedLoader<Item> {
    typealias Fetch = (TidalCatalog, String?) async throws -> Page<Item>

    private(set) var items: [Item] = []
    private(set) var isLoading = false
    private(set) var isComplete = false
    private(set) var error: String?
    /// True while the items are a saved list from `show(cached:)`.
    private(set) var isFromCache = false
    /// How many of `items`, from the start, Tidal has sent since the last
    /// reload. The rest are saved rows whose page hasn't come yet.
    private(set) var confirmedCount = 0
    /// How often the last page has come, so how often the whole list was read.
    @ObservationIgnored private(set) var wholeReads = 0

    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private let fetch: Fetch
    /// Set while the list is searched or sorted on the phone, which needs
    /// every page. A reload then loads them all again, not just the first.
    @ObservationIgnored var wantsAll = false
    /// How many reloads have started.
    @ObservationIgnored private var reloads = 0
    /// An item's id, set on lists that hold each item once. A reload then
    /// keeps the rows after the pages that have come until theirs come too.
    /// Not for playlists, which can hold a track twice.
    @ObservationIgnored var rowID: ((Item) -> String)?
    /// The place of the row that came on screen last.
    @ObservationIgnored private var lastShown = -1
    /// Calls that wait for the running load to end.
    @ObservationIgnored private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// How many rows before the end the next page is asked for: about a page.
    private static var ahead: Int { 20 }

    init(fetch: @escaping Fetch) {
        self.fetch = fetch
    }

    /// The items that Tidal has sent, or the saved list while it hasn't
    /// answered.
    var confirmed: [Item] {
        isFromCache || confirmedCount == items.count ? items : Array(items.prefix(confirmedCount))
    }

    /// Shows a saved list while the real one loads. It counts as complete,
    /// so scrolling doesn't fetch pages after it; `reload` replaces it.
    func show(cached: [Item]) {
        guard items.isEmpty else { return }
        items = cached
        isComplete = true
        isFromCache = true
        cursor = nil
    }

    /// Loads the first page unless items are already there.
    func loadFirst(_ catalog: TidalCatalog) async {
        guard items.isEmpty, !isComplete else { return }
        await loadMore(catalog)
    }

    /// Loads the first page again. When that fails, the items shown before
    /// stay, with their cursor, so later pages don't append to the wrong list.
    func reload(_ catalog: TidalCatalog) async {
        let before = reloads
        while isLoading {
            guard !Task.isCancelled else { return }
            await loadEnds()
        }
        // Another one that waited too has loaded it since.
        guard reloads == before else { return }
        reloads += 1
        let previous = (cursor: cursor, isComplete: isComplete)
        error = nil
        isLoading = true
        do {
            let page = try await fetchPage(catalog, from: nil)
            put(page, after: [], before: items)
            // The rows after the first page are gone from the screen.
            if rowID == nil { lastShown = -1 }
        } catch {
            cursor = previous.cursor
            isComplete = previous.isComplete
            if !Self.isCancellation(error) { self.error = error.localizedDescription }
        }
        endLoad()
        if wantsAll, error == nil { await loadAll(catalog) } else { loadIfNearEnd(catalog) }
    }

    func loadMore(_ catalog: TidalCatalog) async {
        guard !isLoading, !isComplete else { return }
        isLoading = true
        do {
            let page = try await fetchPage(catalog, from: cursor)
            // Read after the request, since a row can be removed meanwhile.
            put(page, after: items[..<confirmedCount], before: items[confirmedCount...])
            error = nil
        } catch {
            if !Self.isCancellation(error) { self.error = error.localizedDescription }
        }
        endLoad()
    }

    /// Puts a page between the rows that Tidal has sent and the saved ones.
    private func put(_ page: Page<Item>, after sent: some Collection<Item>, before saved: some Collection<Item>) {
        var list = Array(sent)
        list += page.items
        let count = list.count
        if let rowID, page.nextCursor != nil, !saved.isEmpty {
            let known = Set(list.map(rowID))
            list += saved.filter { !known.contains(rowID($0)) }
        }
        items = list
        confirmedCount = count
        cursor = page.nextCursor
        isComplete = page.nextCursor == nil
        if isComplete { wholeReads += 1 }
        isFromCache = false
    }

    /// One page, skipping pages without items, such as a playlist's page of
    /// only videos: no row would load the next one.
    private func fetchPage(_ catalog: TidalCatalog, from cursor: String?) async throws -> Page<Item> {
        var page = try await fetch(catalog, cursor)
        for _ in 0..<50 {
            guard page.items.isEmpty, let next = page.nextCursor else { break }
            page = try await fetch(catalog, next)
        }
        return page
    }

    /// Replaces a saved list, which may be only its first pages, with the
    /// real one. Waits when that is loading already.
    func reloadIfSaved(_ catalog: TidalCatalog) async {
        while isFromCache, isLoading, !Task.isCancelled { await loadEnds() }
        if isFromCache { await reload(catalog) }
    }

    /// Takes the item at `index` out of the list on screen, after Tidal removed it.
    func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
        if index < confirmedCount { confirmedCount -= 1 }
    }

    /// Loads every page, up to `maxPages`, for example before playing the whole list.
    func loadAll(_ catalog: TidalCatalog, maxPages: Int = 1000) async {
        // A page that failed earlier is tried again.
        if !isComplete { error = nil }
        var pages = 0
        // A saved list counts as complete, but not while the real one loads.
        while !isComplete || (isFromCache && isLoading), pages < maxPages, error == nil, !Task.isCancelled {
            if isLoading {
                await loadEnds()
                continue
            }
            await loadMore(catalog)
            pages += 1
        }
    }

    /// Call from a row's onAppear: loads the next page about a page before
    /// the rows that have come run out, so scrolling doesn't wait for it.
    func loadMoreIfNeeded(at index: Int, _ catalog: TidalCatalog) {
        lastShown = index
        loadIfNearEnd(catalog)
    }

    private func loadIfNearEnd(_ catalog: TidalCatalog) {
        guard lastShown >= 0, lastShown >= confirmedCount - Self.ahead,
              !isComplete, !isLoading, error == nil else { return }
        Task {
            await loadMore(catalog)
            // Rows that came on screen during the load don't ask again.
            loadIfNearEnd(catalog)
        }
    }

    // MARK: - Waiting

    private func endLoad() {
        isLoading = false
        let ready = waiting.values
        waiting = [:]
        for one in ready { one.resume() }
    }

    /// Returns when the running load ends, or at once when the caller is
    /// cancelled.
    private func loadEnds() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isLoading, !Task.isCancelled { waiting[id] = continuation } else { continuation.resume() }
            }
        } onCancel: {
            Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume() }
        }
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
