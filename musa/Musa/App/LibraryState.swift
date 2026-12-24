import Foundation
import Observation

/// What LibraryState reads and changes in Tidal. A protocol, so tests can
/// answer in Tidal's place.
@MainActor
protocol LibrarySource: AnyObject {
    /// Nil when nobody is logged in.
    var userID: Int? { get }

    func likedTrackIDs() async throws -> Set<String>
    func savedAlbumIDs() async throws -> Set<String>
    func savedPlaylistIDs() async throws -> Set<String>
    func allFollowedArtists() async throws -> [ArtistRef]
    func ownPlaylists() async throws -> [Playlist]
    func account() async throws -> TidalAccount

    func setLiked(_ liked: Bool, trackID: String) async throws
    func setFollowing(_ following: Bool, artistID: String) async throws
    func setSaved(_ saved: Bool, albumID: String) async throws
    func setSaved(_ saved: Bool, playlistID: String) async throws
    func createPlaylist(name: String, description: String?, isPublic: Bool) async throws -> Playlist
    func deletePlaylist(id: String) async throws
    func addTracks(_ trackIDs: [String], toPlaylist id: String) async throws
}

extension TidalCatalog: LibrarySource {}

/// What Musa knows about the user's collection across screens: liked tracks,
/// own playlists and the name for Home's greeting.
@MainActor
@Observable
final class LibraryState {
    /// The lists that load from Tidal, each on its own.
    enum Part: CaseIterable {
        case liked, ownPlaylists, account, followed, albums, playlists
    }

    private(set) var likedIDs: Set<String> = []
    private(set) var followedArtistIDs: Set<String> = []
    private(set) var savedAlbumIDs: Set<String> = []
    /// Saved playlists, the user's own included.
    private(set) var savedPlaylistIDs: Set<String> = []
    /// True once the ids have loaded from Tidal, so lists don't hide
    /// everything before then. The ids saved on the phone don't count.
    private(set) var knowsLikedTracks = false
    /// Whether the liked ids came from Tidal in the last ten minutes. Older
    /// ones may lack a like from another device.
    var likedIDsAreRecent: Bool { knowsLikedTracks && loadedAt[.liked].map { (0..<600).contains(Date().timeIntervalSince($0)) } ?? false }
    private(set) var knowsFollowedArtists = false
    private(set) var knowsSavedAlbums = false
    private(set) var knowsSavedPlaylists = false
    /// True once `ownPlaylists` has loaded.
    private(set) var knowsOwnPlaylists = false
    private(set) var ownPlaylists: [Playlist] = []
    /// The Tidal profile and plan, for Settings. Nil until it loads.
    private(set) var account: TidalAccount?

    /// Goes up when something new is in the collection and Tidal has it: added
    /// here, or found by a refresh. The open lists load again then. Not when
    /// the ids first load at launch.
    private(set) var additions: [Kind: Int] = [:]

    /// The first name for Home's greeting, or the username.
    var displayName: String? { account?.firstName ?? account?.username }

    /// When each list last loaded, so they load again after a while: items
    /// saved in another Tidal app show up then.
    @ObservationIgnored private var loadedAt: [Part: Date] = [:]
    /// When each refresh that is still running started.
    @ObservationIgnored private var refreshStarts: [Date] = []
    /// The refresh of every list under way, so the launch and the opening
    /// app share one.
    @ObservationIgnored private var running: (id: Int, task: Task<Void, Never>)?
    @ObservationIgnored private var lastRefreshID = 0
    /// Goes up when another account logs in. An answer for the account before
    /// is dropped.
    @ObservationIgnored private var generation = 0
    /// The ids saved on the phone are read once per account.
    @ObservationIgnored private var hasAskedForSavedIDs = false
    @ObservationIgnored private var hasReadSavedIDs = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    @ObservationIgnored private let catalog: any LibrarySource

    init(catalog: any LibrarySource) {
        self.catalog = catalog
        AccountData.onChange { [weak self] in self?.forget() }
    }

    // MARK: - Loading

    /// Loads every list again.
    func refresh() async {
        lastRefreshID += 1
        let id = lastRefreshID
        let task = Task {
            await load(Set(Part.allCases))
            // Cleared here, before anyone who waits for the task goes on.
            if running?.id == id { running = nil }
        }
        running = (id, task)
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Loads every list again, for pulling a page down. Returns when `parts`,
    /// which that page shows, are in. The other lists load on.
    func refresh(waitingFor parts: Set<Part>) async {
        Task { await load(Set(Part.allCases).subtracting(parts)) }
        await load(parts)
    }

    /// Loads the lists again when they never fully loaded, as after a
    /// launch without a connection, or loaded over ten minutes ago.
    func refreshIfStale() async {
        while let running { await running.task.value }
        guard isStale else { return }
        await refresh()
    }

    private var isStale: Bool {
        // Settings loads the account by itself.
        Part.allCases.contains { part in
            part != .account && loadedAt[part].map { Date().timeIntervalSince($0) >= 600 } ?? true
        }
    }

    /// Loads the lists side by side. Each one shows as soon as it's in, so a
    /// slow one doesn't hold back the others.
    private func load(_ parts: Set<Part>) async {
        let started = Date(), generation = self.generation
        refreshStarts.append(started)
        // The first refresh also reads the ids saved on the phone.
        let savedIDsUser = hasAskedForSavedIDs ? nil : catalog.userID
        if savedIDsUser != nil { hasAskedForSavedIDs = true }
        await withTaskGroup(of: Void.self) { group in
            if let user = savedIDsUser {
                group.addTask { @MainActor in await self.showSavedIDs(of: user, generation) }
            }
            for part in Part.allCases where parts.contains(part) {
                group.addTask { @MainActor in await self.load(part, since: started, generation) }
            }
        }
        guard generation == self.generation else { return }
        if let index = refreshStarts.firstIndex(of: started) { refreshStarts.remove(at: index) }
        // A slower refresh may still bring a list from before the change.
        let oldest = min(started, refreshStarts.min() ?? started)
        changedAt = changedAt.filter { $0.value >= oldest || sending[$0.key] != nil }
        saveIDs(after: 0)
    }

    private func load(_ part: Part, since started: Date, _ generation: Int) async {
        switch part {
        case .liked:
            guard let found = try? await catalog.likedTrackIDs(), generation == self.generation else { return }
            show(found, in: \.likedIDs, .like, wasKnown: knowsLikedTracks, since: started)
            knowsLikedTracks = true
        case .followed:
            guard let found = try? await catalog.allFollowedArtists(), generation == self.generation else { return }
            show(Set(found.map(\.id)), in: \.followedArtistIDs, .follow, wasKnown: knowsFollowedArtists, since: started)
            knowsFollowedArtists = true
        case .albums:
            guard let found = try? await catalog.savedAlbumIDs(), generation == self.generation else { return }
            show(found, in: \.savedAlbumIDs, .album, wasKnown: knowsSavedAlbums, since: started)
            knowsSavedAlbums = true
        case .playlists:
            guard let found = try? await catalog.savedPlaylistIDs(), generation == self.generation else { return }
            show(found, in: \.savedPlaylistIDs, .playlist, wasKnown: knowsSavedPlaylists, since: started)
            knowsSavedPlaylists = true
        case .ownPlaylists:
            let found = try? await catalog.ownPlaylists()
            guard generation == self.generation else { return }
            if ownPlaylistsChanged >= started {
                // One was made or deleted meanwhile, so this list is out of date.
                await refreshPlaylists()
                guard generation == self.generation else { return }
            } else if let found {
                ownPlaylists = found
                knowsOwnPlaylists = true
            }
            guard found != nil else { return }
        case .account:
            guard let found = try? await catalog.account(), generation == self.generation else { return }
            account = found
        }
        loadedAt[part] = Date()
    }

    /// Puts a list from Tidal in place. What changed here while it loaded
    /// stays as it is now.
    private func show(
        _ found: Set<String>, in set: ReferenceWritableKeyPath<LibraryState, Set<String>>, _ kind: Kind,
        wasKnown: Bool, since started: Date
    ) {
        let now = kept(found, set, kind, since: started)
        let before = self[keyPath: set]
        guard now != before else { return }
        self[keyPath: set] = now
        if wasKnown, !now.isSubset(of: before) { additions[kind, default: 0] += 1 }
    }

    func refreshAccount() async {
        let generation = self.generation
        if let found = try? await catalog.account(), generation == self.generation { account = found }
    }

    func refreshPlaylists() async {
        let started = Date(), generation = self.generation
        if let found = try? await catalog.ownPlaylists(), generation == self.generation, ownPlaylistsChanged < started {
            ownPlaylists = found
            knowsOwnPlaylists = true
        }
    }

    // MARK: - The ids on the phone

    /// The ids as they were last, so hearts, Follow and Save are right from
    /// the start. Tidal sends them 20 at a time.
    struct SavedIDs: Codable, Sendable {
        var liked: [String]
        var albums: [String]
        var playlists: [String]
        var followed: [String]
    }

    static func savedIDsKey(_ user: Int) -> String { "library-ids-\(user)" }

    private func showSavedIDs(of user: Int, _ generation: Int) async {
        let saved = await DiskCache.loadLater(SavedIDs.self, key: Self.savedIDsKey(user))
        guard generation == self.generation else { return }
        hasReadSavedIDs = true
        guard let saved else { return }
        // Under what changed here since Musa started, and only until Tidal
        // has answered.
        if !knowsLikedTracks { likedIDs = kept(Set(saved.liked), \.likedIDs, .like, since: .distantPast) }
        if !knowsSavedAlbums { savedAlbumIDs = kept(Set(saved.albums), \.savedAlbumIDs, .album, since: .distantPast) }
        if !knowsSavedPlaylists { savedPlaylistIDs = kept(Set(saved.playlists), \.savedPlaylistIDs, .playlist, since: .distantPast) }
        if !knowsFollowedArtists { followedArtistIDs = kept(Set(saved.followed), \.followedArtistIDs, .follow, since: .distantPast) }
    }

    private func saveIDs(after seconds: Double) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled, let self, self.hasReadSavedIDs, let user = self.catalog.userID else { return }
            DiskCache.saveLater(
                SavedIDs(
                    liked: Array(self.likedIDs), albums: Array(self.savedAlbumIDs),
                    playlists: Array(self.savedPlaylistIDs), followed: Array(self.followedArtistIDs)
                ),
                key: Self.savedIDsKey(user)
            )
        }
    }

    /// Another account logged in, so nothing known here is true anymore.
    func forget() {
        generation += 1
        running?.task.cancel()
        running = nil
        saveTask?.cancel()
        likedIDs = []
        followedArtistIDs = []
        savedAlbumIDs = []
        savedPlaylistIDs = []
        knowsLikedTracks = false
        knowsFollowedArtists = false
        knowsSavedAlbums = false
        knowsSavedPlaylists = false
        knowsOwnPlaylists = false
        ownPlaylists = []
        account = nil
        loadedAt = [:]
        refreshStarts = []
        changedAt = [:]
        ownPlaylistsChanged = .distantPast
        sending = [:]
        inTidal = [:]
        hasAskedForSavedIDs = false
        hasReadSavedIDs = false
    }

    // MARK: - Asking and changing

    func isLiked(_ trackID: String) -> Bool { likedIDs.contains(trackID) }

    /// Likes or unlikes a track. The heart changes at once.
    @discardableResult
    func toggleLike(_ track: Track) async -> String? {
        let liked = !likedIDs.contains(track.id)
        if let error = await change(track.id, in: \.likedIDs, .like, to: liked, send: { [catalog] in
            try await catalog.setLiked($0, trackID: track.id)
        }) {
            return "Tidal didn't save that: \(error.localizedDescription)"
        }
        return liked ? "Added to Liked tracks" : "Removed from Liked tracks"
    }

    func isFollowing(_ artistID: String) -> Bool { followedArtistIDs.contains(artistID) }

    /// Follows or unfollows an artist. The button changes at once.
    func toggleFollow(_ artist: ArtistRef) async -> String {
        let following = !followedArtistIDs.contains(artist.id)
        if let error = await change(artist.id, in: \.followedArtistIDs, .follow, to: following, send: { [catalog] in
            try await catalog.setFollowing($0, artistID: artist.id)
        }) {
            return "Tidal didn't save that: \(error.localizedDescription)"
        }
        return following ? "Following \(artist.name)" : "Unfollowed \(artist.name)"
    }

    func isSaved(albumID: String) -> Bool { savedAlbumIDs.contains(albumID) }

    func isSaved(playlistID: String) -> Bool { savedPlaylistIDs.contains(playlistID) }

    /// Adds an album to the library or removes it. The button changes at once.
    func toggleSaved(albumID: String, title: String) async -> String {
        let saved = !savedAlbumIDs.contains(albumID)
        if let error = await change(albumID, in: \.savedAlbumIDs, .album, to: saved, send: { [catalog] in
            try await catalog.setSaved($0, albumID: albumID)
        }) {
            return "Tidal didn't save that: \(error.localizedDescription)"
        }
        return saved ? "Added \(title) to your library" : "Removed \(title) from your library"
    }

    /// Adds a playlist to the library or removes it. The button changes at once.
    func toggleSaved(playlist: Playlist) async -> String {
        let saved = !savedPlaylistIDs.contains(playlist.id)
        if let error = await change(playlist.id, in: \.savedPlaylistIDs, .playlist, to: saved, send: { [catalog] in
            try await catalog.setSaved($0, playlistID: playlist.id)
        }) {
            return "Tidal didn't save that: \(error.localizedDescription)"
        }
        return saved ? "Added \(playlist.name) to your library" : "Removed \(playlist.name) from your library"
    }

    func isOwn(_ playlistID: String) -> Bool {
        ownPlaylists.contains { $0.id == playlistID }
    }

    func createPlaylist(name: String, description: String? = nil, isPublic: Bool) async throws -> Playlist {
        let generation = self.generation
        let playlist = try await catalog.createPlaylist(name: name, description: description, isPublic: isPublic)
        guard generation == self.generation else { throw TidalError.notLoggedIn }
        ownPlaylists.insert(playlist, at: 0)
        ownPlaylistsChanged = Date()
        savedPlaylistIDs.insert(playlist.id)
        changedAt[Kind.playlist.key(playlist.id)] = Date()
        additions[.playlist, default: 0] += 1
        saveIDs(after: 1)
        return playlist
    }

    func deletePlaylist(id: String) async throws {
        let generation = self.generation
        try await catalog.deletePlaylist(id: id)
        guard generation == self.generation else { return }
        ownPlaylists.removeAll { $0.id == id }
        ownPlaylistsChanged = Date()
        savedPlaylistIDs.remove(id)
        changedAt[Kind.playlist.key(id)] = Date()
        saveIDs(after: 1)
    }

    // MARK: - Changes sent to Tidal

    enum Kind: String {
        case like, follow, album, playlist

        fileprivate func key(_ id: String) -> String { "\(rawValue)/\(id)" }
    }

    /// When each item was last changed here, so a refresh that started
    /// before that doesn't undo it.
    @ObservationIgnored private var changedAt: [String: Date] = [:]
    @ObservationIgnored private var ownPlaylistsChanged = Date.distantPast
    /// Per item, the last change being sent. Quick taps are sent in order.
    @ObservationIgnored private var sending: [String: (id: UUID, task: Task<Error?, Never>)] = [:]
    /// Per item with changes being sent, what Tidal has.
    @ObservationIgnored private var inTidal: [String: Bool] = [:]

    /// Puts `id` in the set or takes it out at once, and sends that to
    /// Tidal after the changes before it. When Tidal refuses the last one,
    /// the set goes back to what Tidal has. Returns Tidal's error, if any.
    private func change(
        _ id: String, in set: ReferenceWritableKeyPath<LibraryState, Set<String>>, _ kind: Kind, to wanted: Bool,
        send: @escaping (Bool) async throws -> Void
    ) async -> Error? {
        let key = kind.key(id)
        let previous = sending[key]
        // With nothing being sent, what shows is what Tidal has.
        if previous == nil { inTidal[key] = self[keyPath: set].contains(id) }
        put(id, in: set, wanted)
        changedAt[key] = Date()
        let mine = UUID()
        let generation = self.generation, user = catalog.userID
        let task = Task { () -> Error? in
            _ = await previous?.task.value
            do {
                // A change that waited until another account logged in isn't
                // that account's change.
                guard generation == self.generation, user == self.catalog.userID else { throw TidalError.notLoggedIn }
                try await send(wanted)
                if generation == self.generation { self.inTidal[key] = wanted }
                return nil
            } catch {
                // A later tap decides what shows once it's sent.
                if self.sending[key]?.id == mine, let has = self.inTidal[key] { self.put(id, in: set, has) }
                return error
            }
        }
        sending[key] = (mine, task)
        let error = await task.value
        if sending[key]?.id == mine {
            sending[key] = nil
            inTidal[key] = nil
            // A list read while this was on its way may lack it.
            changedAt[key] = Date()
            // Only now, so a list that loads again for it has it.
            if error == nil, wanted { additions[kind, default: 0] += 1 }
            saveIDs(after: 1)
        }
        return error
    }

    private func put(_ id: String, in set: ReferenceWritableKeyPath<LibraryState, Set<String>>, _ member: Bool) {
        if member { self[keyPath: set].insert(id) } else { self[keyPath: set].remove(id) }
    }

    /// `found` from Tidal, with the items changed here since `started`, or
    /// still being sent, as they show now.
    private func kept(_ found: Set<String>, _ set: KeyPath<LibraryState, Set<String>>, _ kind: Kind, since started: Date) -> Set<String> {
        var result = found
        let prefix = kind.key("")
        for (key, date) in changedAt where key.hasPrefix(prefix) && (date >= started || sending[key] != nil) {
            let id = String(key.dropFirst(prefix.count))
            if self[keyPath: set].contains(id) { result.insert(id) } else { result.remove(id) }
        }
        return result
    }

    /// The liked tracks without those liked here a moment ago, which a list
    /// that loaded before may lack.
    var settledLikedIDs: Set<String> {
        let prefix = Kind.like.key("")
        return likedIDs.subtracting(changedAt.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    func add(_ tracks: [Track], to playlist: Playlist) async throws {
        try await catalog.addTracks(tracks.map(\.id), toPlaylist: playlist.id)
    }
}

/// One entry in the recent searches: typed text, or a result that was opened.
enum SearchHistoryEntry: Codable, Hashable, Identifiable {
    case query(String)
    case track(Track)
    case album(Album)
    case artist(Artist)
    case playlist(Playlist)

    init(_ hit: SearchHit) {
        switch hit {
        case let .track(track): self = .track(track)
        case let .album(album): self = .album(album)
        case let .artist(artist): self = .artist(artist)
        case let .playlist(playlist): self = .playlist(playlist)
        }
    }

    var id: String {
        switch self {
        case let .query(text): "query-\(text.lowercased())"
        case let .track(track): "track-\(track.id)"
        case let .album(album): "album-\(album.id)"
        case let .artist(artist): "artist-\(artist.id)"
        case let .playlist(playlist): "playlist-\(playlist.id)"
        }
    }
}

/// Recent searches, newest first, stored on the phone. Opening a result
/// keeps the result instead of the text that found it.
@MainActor
@Observable
final class SearchHistory {
    private(set) var entries: [SearchHistoryEntry]

    private static let key = "search.history.entries"
    /// Where 0.6 and earlier kept typed searches as plain strings.
    private static let oldKey = "search.history"
    private static let limit = 30

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode([SearchHistoryEntry].self, from: data) {
            entries = stored
        } else {
            entries = (defaults.stringArray(forKey: Self.oldKey) ?? []).map(SearchHistoryEntry.query)
        }
    }

    func add(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        add(.query(trimmed))
    }

    /// Keeps an opened result and drops the text that found it.
    func add(_ hit: SearchHit, foundWith query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        entries.removeAll { $0.id == SearchHistoryEntry.query(trimmed).id }
        add(SearchHistoryEntry(hit))
    }

    private func add(_ entry: SearchHistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
    }

    func remove(_ entry: SearchHistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func clear() {
        entries = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
