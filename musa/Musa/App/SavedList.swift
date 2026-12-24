import Foundation

/// A list of the user's collection as it's saved on the phone.
struct SavedList<Item: Codable & Sendable>: Codable, Sendable {
    var items: [Item]
    /// Ids that the library had and the whole list lacked. Tidal doesn't send
    /// every liked track.
    var absent: [String] = []
    /// When every page was last read.
    var wholeAt: Date?

    init(items: [Item], absent: [String], wholeAt: Date?) {
        self.items = items
        self.absent = absent
        self.wholeAt = wholeAt
    }

    init(from decoder: Decoder) throws {
        // 0.14.3 and earlier saved the items alone.
        guard let fields = try? decoder.container(keyedBy: CodingKeys.self) else {
            items = try [Item](from: decoder)
            return
        }
        items = try fields.decode([Item].self, forKey: .items)
        absent = try fields.decodeIfPresent([String].self, forKey: .absent) ?? []
        wholeAt = try fields.decodeIfPresent(Date.self, forKey: .wholeAt)
    }
}

/// One of the user's collections in one sort order: its pages from Tidal and
/// its copy on the phone. A page makes a new one when its sort order changes,
/// so rows and saves of the old order can't end up in the new one.
@MainActor
final class SavedLoader<Item: Codable & Sendable> {
    let loader: PagedLoader<Item>

    private let key: String
    private let id: (Item) -> String
    /// Saves are dropped once another account has logged in.
    private let account = DiskCache.account
    private var savedIDs: [String] = []
    private var absent: Set<String> = []
    private var wholeAt: Date?
    /// The loader's `wholeReads` when `absent` was last worked out.
    private var savedReads = 0

    init(key: String, id: @escaping (Item) -> String, fetch: @escaping PagedLoader<Item>.Fetch) {
        self.key = key
        self.id = id
        loader = PagedLoader(fetch: fetch)
        // A collection holds each item once.
        loader.rowID = id
    }

    /// False once another account has logged in.
    var isOfThisLogin: Bool { account == DiskCache.account }

    /// Shows the copy on the phone, unless Tidal's list is there already.
    func showSaved() async {
        guard loader.items.isEmpty, !loader.isComplete,
              let saved = await DiskCache.loadLater(SavedList<Item>.self, key: key),
              // Tidal may have answered meanwhile, also with an empty list.
              loader.items.isEmpty, !loader.isComplete else { return }
        loader.show(cached: saved.items)
        savedIDs = saved.items.map(id)
        absent = Set(saved.absent)
        wholeAt = saved.wholeAt
    }

    /// Saves the list when it's whole, and after a page that changed it.
    /// The saved rows whose page hasn't come yet stay in it. `known` are the
    /// ids that the library has, once they have loaded.
    func save(known: Set<String>? = nil) {
        guard !loader.isFromCache, !loader.items.isEmpty else { return }
        let ids = loader.items.map(id)
        // A reload that failed leaves the list complete, but wasn't a new read.
        let isNewlyWhole = loader.isComplete && loader.wholeReads != savedReads
        guard isNewlyWhole || ids != savedIDs else { return }
        if isNewlyWhole {
            wholeAt = Date()
            if let known {
                absent = known.subtracting(ids)
                savedReads = loader.wholeReads
            }
        }
        savedIDs = ids
        DiskCache.saveLater(SavedList(items: loader.items, absent: Array(absent), wholeAt: wholeAt), key: key, account: account)
    }

    /// True when the rows are the whole list although not every page has come
    /// again: they were whole within a day, and `known`, every id that the
    /// library has now, are all among them. For playing the list at once.
    /// Scrolling still reads each page, which refreshes titles and covers.
    func isWhole(known: Set<String>) -> Bool {
        guard !loader.isComplete, !loader.isFromCache, let wholeAt,
              Date().timeIntervalSince(wholeAt) < 24 * 3600 else { return false }
        return known.isSubset(of: absent.union(loader.items.map(id)))
    }
}
