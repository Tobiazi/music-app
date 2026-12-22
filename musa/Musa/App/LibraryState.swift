import Foundation
import Observation

/// What Musa knows about the user's collection across screens: liked tracks,
/// own playlists and the name for Home's greeting.
@MainActor
@Observable
final class LibraryState {
    private(set) var likedIDs: Set<String> = []
    private(set) var followedArtistIDs: Set<String> = []
    private(set) var savedAlbumIDs: Set<String> = []
    /// Saved playlists, the user's own included.
    private(set) var savedPlaylistIDs: Set<String> = []
    /// True once the saved albums and playlists have loaded, so lists don't
    /// hide everything before then.
    private(set) var knowsSavedItems = false
    /// True once the followed artists have loaded.
    private(set) var knowsFollowedArtists = false
    /// True once the liked tracks' ids have loaded.
    private(set) var knowsLikedTracks = false
    /// When every list last loaded, so they load again after a while:
    /// items saved in another Tidal app show up then.
    @ObservationIgnored private var refreshedAt: Date?
    /// When each refresh that is still running started.
    @ObservationIgnored private var refreshStarts: [Date] = []
    private(set) var ownPlaylists: [Playlist] = []
    /// The Tidal profile and plan, for Settings. Nil until it loads.
    private(set) var account: TidalAccount?

    /// The first name for Home's greeting, or the username.
    var displayName: String? { account?.firstName ?? account?.username }

    @ObservationIgnored private let catalog: TidalCatalog

    init(catalog: TidalCatalog) {
        self.catalog = catalog
    }

    func refresh() async {
        let started = Date()
        refreshStarts.append(started)
        async let liked = try? catalog.likedTrackIDs()
        async let own = try? catalog.ownPlaylists()
        async let account = try? catalog.account()
        async let followed = try? catalog.allFollowedArtists()
        async let albums = try? catalog.savedAlbumIDs()
        async let playlists = try? catalog.savedPlaylistIDs()
        // What changed here while the lists loaded stays as it is now.
        let foundFollowed = await followed
        if let found = foundFollowed {
            followedArtistIDs = kept(Set(found.map(\.id)), \.followedArtistIDs, .follow, since: started)
            knowsFollowedArtists = true
        }
        let savedAlbums = await albums
        let savedPlaylists = await playlists
        if let savedAlbums { savedAlbumIDs = kept(savedAlbums, \.savedAlbumIDs, .album, since: started) }
        if let savedPlaylists { savedPlaylistIDs = kept(savedPlaylists, \.savedPlaylistIDs, .playlist, since: started) }
        if savedAlbums != nil, savedPlaylists != nil { knowsSavedItems = true }
        let foundLiked = await liked
        if let found = foundLiked {
            likedIDs = kept(found, \.likedIDs, .like, since: started)
            knowsLikedTracks = true
        }
        let foundOwn = await own
        if ownPlaylistsChanged >= started {
            // One was made or deleted meanwhile, so this list is out of date.
            await refreshPlaylists()
        } else if let foundOwn {
            ownPlaylists = foundOwn
        }
        if let found = await account { self.account = found }
        if let index = refreshStarts.firstIndex(of: started) { refreshStarts.remove(at: index) }
        // A slower refresh may still bring a list from before the change.
        let oldest = min(started, refreshStarts.min() ?? started)
        changedAt = changedAt.filter { $0.value >= oldest || sending[$0.key] != nil }
        if foundOwn != nil, foundFollowed != nil, savedAlbums != nil, savedPlaylists != nil, foundLiked != nil {
            refreshedAt = Date()
        }
    }

    /// Loads the lists again when they never fully loaded, as after a
    /// launch without a connection, or loaded over ten minutes ago.
    func refreshIfStale() async {
        if let refreshedAt, Date().timeIntervalSince(refreshedAt) < 600 { return }
        await refresh()
    }

    func refreshAccount() async {
        if let found = try? await catalog.account() { account = found }
    }

    func refreshPlaylists() async {
        let started = Date()
        if let found = try? await catalog.ownPlaylists(), ownPlaylistsChanged < started { ownPlaylists = found }
    }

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
        let playlist = try await catalog.createPlaylist(name: name, description: description, isPublic: isPublic)
        ownPlaylists.insert(playlist, at: 0)
        ownPlaylistsChanged = Date()
        savedPlaylistIDs.insert(playlist.id)
        changedAt[Kind.playlist.key(playlist.id)] = Date()
        return playlist
    }

    func deletePlaylist(id: String) async throws {
        try await catalog.deletePlaylist(id: id)
        ownPlaylists.removeAll { $0.id == id }
        ownPlaylistsChanged = Date()
        savedPlaylistIDs.remove(id)
        changedAt[Kind.playlist.key(id)] = Date()
    }

    // MARK: - Changes sent to Tidal

    private enum Kind: String {
        case like, follow, album, playlist

        func key(_ id: String) -> String { "\(rawValue)/\(id)" }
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
        let task = Task { () -> Error? in
            _ = await previous?.task.value
            do {
                try await send(wanted)
                self.inTidal[key] = wanted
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
