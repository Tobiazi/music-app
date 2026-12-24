import Observation
import SwiftUI

/// New albums, EPs and singles from the artists the user follows. Tidal has
/// no feed for this in its open API, so Musa reads the first page of each
/// followed artist's albums, which Tidal lists newest first.
@MainActor
@Observable
final class UpdatesStore {
    private(set) var releases: [Album] = []
    private(set) var isLoading = false
    private(set) var lastChecked: Date?
    private(set) var error: String?

    /// Album ids the user has seen on the Updates page. The bell shows a dot
    /// while a release is missing from it.
    @ObservationIgnored private var seenIDs: Set<String>

    @ObservationIgnored private let catalog: TidalCatalog

    /// Releases from the last 120 days are shown.
    private static let window: TimeInterval = 120 * 24 * 3600
    private static let maxAge: TimeInterval = 6 * 3600
    nonisolated private static let cacheKey = "updates"
    private static let seenKey = "updates.seen"

    struct Saved: Codable {
        let releases: [Album]
        let checked: Date
    }

    /// Reads the saved list on another thread, for `init` a moment later.
    static func startLoading() -> EarlyLoad<Saved> { EarlyLoad { UpdatesStore.readSaved() } }

    nonisolated private static func readSaved() -> Saved? { DiskCache.load(Saved.self, key: cacheKey) }

    init(catalog: TidalCatalog, early: EarlyLoad<Saved>? = nil) {
        self.catalog = catalog
        seenIDs = Set(UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? [])
        let saved: Saved? = if let early { early.wait() } else { Self.readSaved() }
        if let saved {
            releases = saved.releases
            // A partial check was saved without a time, so it runs again.
            lastChecked = saved.checked == .distantPast ? nil : saved.checked
        }
        unseenCount = releases.filter { !seenIDs.contains($0.id) }.count
        AccountData.onChange { [weak self] in self?.forgetAccount() }
    }

    private(set) var unseenCount = 0

    func isNew(_ album: Album) -> Bool { !seenIDs.contains(album.id) }

    /// Checks again when the last check is older than 6 hours.
    func refreshIfStale() async {
        if let lastChecked, Date().timeIntervalSince(lastChecked) < Self.maxAge { return }
        // An artist that fails each time mustn't start a check at every opening.
        if let lastPartialCheck, Date().timeIntervalSince(lastPartialCheck) < 600 { return }
        await refresh()
    }

    /// Runs on its own task, so leaving Home doesn't cut a check short and
    /// save only the artists it got to.
    func refresh() async {
        // A second caller waits for the check that is already running.
        if let running { return await running.value }
        let started = accountChanges
        let task = Task {
            await check()
            if accountChanges == started { running = nil }
        }
        running = task
        await task.value
    }

    @ObservationIgnored private var running: Task<Void, Never>?

    /// True when the last check reached every artist, so ids missing from
    /// the list really left the window.
    @ObservationIgnored private var lastCheckComplete = false
    /// When a check last missed some artists.
    @ObservationIgnored private var lastPartialCheck: Date?

    /// How often another account has logged in. A check from before that
    /// must not bring in the releases of the artists followed there.
    @ObservationIgnored private var accountChanges = 0

    private func check() async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        let started = accountChanges, account = DiskCache.account
        defer { if accountChanges == started { isLoading = false } }
        do {
            let artists = try await catalog.allFollowedArtists()
            let cutoff = Self.dayString(Date().addingTimeInterval(-Self.window))
            var found: [String: Album] = [:]
            var failures = 0
            // Four artists at a time, to stay well under Tidal's rate limit.
            let answers = await Self.answers(for: artists, atOnce: 4) { [catalog] artist in
                await Self.albums(of: artist, in: catalog)
            }
            for albums in answers {
                guard let albums else {
                    failures += 1
                    continue
                }
                for album in albums where (album.releaseDate ?? "") >= cutoff {
                    found[album.id] = album
                }
            }
            guard accountChanges == started else { return }
            if failures == artists.count, !artists.isEmpty {
                error = "Couldn't reach Tidal. Pull down to try again."
                return
            }
            // Never seen anything: a first launch, not a cleared cache.
            let firstCheck = UserDefaults.standard.object(forKey: Self.seenKey) == nil
            lastCheckComplete = failures == 0
            lastPartialCheck = failures == 0 ? nil : Date()
            if failures > 0 {
                // Artists that failed keep their releases from before, and
                // the check runs again next time Home shows.
                for old in releases where found[old.id] == nil && (old.releaseDate ?? "") >= cutoff {
                    found[old.id] = old
                }
            }
            releases = found.values.sorted { ($0.releaseDate ?? "", $0.title) > ($1.releaseDate ?? "", $1.title) }
            lastChecked = failures == 0 ? Date() : nil
            // On the first check everything counts as seen, so the bell
            // doesn't start with a pile of old releases.
            if firstCheck, failures == 0 { markAllSeen() }
            unseenCount = firstCheck ? 0 : releases.filter { !seenIDs.contains($0.id) }.count
            DiskCache.saveLater(Saved(releases: releases, checked: lastChecked ?? .distantPast), key: Self.cacheKey, account: account)
        } catch {
            if accountChanges == started, !PagedLoader<Album>.isCancellation(error) { self.error = error.localizedDescription }
        }
    }

    /// The first page of an artist's albums. Nil when it couldn't be read.
    private static func albums(of artist: ArtistRef, in catalog: TidalCatalog) async -> [Album]? {
        do {
            return try await catalog.artistAlbums(id: artist.id, cursor: nil).items
        } catch TidalError.http(404, _) {
            // Gone from Tidal: no releases, not a failure.
            return []
        } catch {
            return nil
        }
    }

    /// Asks for each item with at most `limit` questions under way. The next
    /// one starts as soon as any of them has its answer. The answers come in
    /// no fixed order.
    static func answers<Item: Sendable, Answer: Sendable>(
        for items: [Item], atOnce limit: Int, ask: @escaping @MainActor (Item) async -> Answer
    ) async -> [Answer] {
        await withTaskGroup(of: Answer.self) { group in
            var answers: [Answer] = []
            var waiting = items[...]
            for item in waiting.prefix(limit) {
                group.addTask { await ask(item) }
            }
            waiting = waiting.dropFirst(limit)
            while let answer = await group.next() {
                answers.append(answer)
                if let item = waiting.popFirst() {
                    group.addTask { await ask(item) }
                }
            }
            return answers
        }
    }

    func markAllSeen() {
        seenIDs.formUnion(releases.map(\.id))
        // Ids of releases that left the window aren't needed anymore. After
        // a partial check, a missing id may only be from an artist that failed.
        if lastCheckComplete { seenIDs.formIntersection(releases.map(\.id)) }
        UserDefaults.standard.set(Array(seenIDs), forKey: Self.seenKey)
        unseenCount = 0
    }

    /// Clearing the cache forgets the saved list but keeps what was seen.
    func forgetSaved() {
        releases = []
        lastChecked = nil
        lastCheckComplete = false
        lastPartialCheck = nil
        unseenCount = 0
    }

    /// Another account logged in. What was seen goes too, so the first check
    /// counts everything as seen instead of showing a dot for old releases.
    private func forgetAccount() {
        accountChanges += 1
        running = nil
        isLoading = false
        error = nil
        forgetSaved()
        seenIDs = []
        UserDefaults.standard.removeObject(forKey: Self.seenKey)
    }

    /// Made once, since making one takes longer than using it.
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func dayString(_ date: Date, in zone: TimeZone = .current) -> String {
        // The phone may be in another time zone than at the last call.
        if dayFormatter.timeZone != zone { dayFormatter.timeZone = zone }
        return dayFormatter.string(from: date)
    }
}

/// The Updates page, opened from the bell at the top of Home.
struct UpdatesView: View {
    @Environment(UpdatesStore.self) private var updates
    @Environment(TidalCatalog.self) private var catalog
    /// Releases that were new when the page opened keep their dot until it closes.
    @State private var newOnOpen: Set<String> = []

    var body: some View {
        List {
            if updates.releases.isEmpty, !updates.isLoading {
                ContentUnavailableView(
                    updates.error == nil ? "No new releases" : "Couldn't check",
                    systemImage: "bell",
                    description: Text(updates.error ?? "Nothing from the artists you follow in the last 120 days.")
                )
                .listRowBackground(Color.clear)
            }
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.albums) { album in
                        NavigationLink(value: Route.album(album.ref)) {
                            HStack {
                                AlbumRow(album: album)
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 4) {
                                    if newOnOpen.contains(album.id) {
                                        Circle().fill(.tint).frame(width: 8, height: 8)
                                    }
                                    Text(dateText(album))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .musaRows()
            }
            if let error = updates.error, !updates.releases.isEmpty {
                Text(error).font(.footnote).foregroundStyle(.red).listRowBackground(Color.clear)
            }
            if let checked = updates.lastChecked {
                Text("Checked \(checked.formatted(.relative(presentation: .named)))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
        }
        .musaPage()
        .overlay {
            if updates.isLoading, updates.releases.isEmpty { ProgressView() }
        }
        .navigationTitle("Updates")
        .refreshable {
            await updates.refresh()
            if !Task.isCancelled { showNew() }
        }
        .task {
            showNew()
            await updates.refreshIfStale()
            // Left before the check ended: the bell shows what it found.
            if !Task.isCancelled { showNew() }
        }
    }

    private func showNew() {
        newOnOpen.formUnion(updates.releases.filter(updates.isNew).map(\.id))
        updates.markAllSeen()
    }

    private struct ReleaseSection {
        let title: String
        let albums: [Album]
    }

    private var sections: [ReleaseSection] {
        let today = UpdatesStore.dayString(Date())
        let weekAgo = UpdatesStore.dayString(Date().addingTimeInterval(-7 * 24 * 3600))
        let monthAgo = UpdatesStore.dayString(Date().addingTimeInterval(-30 * 24 * 3600))
        var upcoming: [Album] = [], week: [Album] = [], month: [Album] = [], earlier: [Album] = []
        for album in updates.releases {
            let date = album.releaseDate ?? ""
            if date > today { upcoming.append(album) }
            else if date >= weekAgo { week.append(album) }
            else if date >= monthAgo { month.append(album) }
            else { earlier.append(album) }
        }
        return [
            ReleaseSection(title: "Coming soon", albums: upcoming.reversed()),
            ReleaseSection(title: "This week", albums: week),
            ReleaseSection(title: "This month", albums: month),
            ReleaseSection(title: "Earlier", albums: earlier),
        ].filter { !$0.albums.isEmpty }
    }

    private func dateText(_ album: Album) -> String {
        guard let raw = album.releaseDate,
              let date = try? Date(raw, strategy: .iso8601.year().month().day())
        else { return "" }
        return date.formatted(Date.FormatStyle(timeZone: .gmt).day().month(.abbreviated))
    }
}
