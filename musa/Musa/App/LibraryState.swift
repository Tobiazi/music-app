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
        async let liked = try? catalog.likedTrackIDs()
        async let own = try? catalog.ownPlaylists()
        async let account = try? catalog.account()
        async let followed = try? catalog.allFollowedArtists()
        async let albums = try? catalog.savedAlbumIDs()
        async let playlists = try? catalog.savedPlaylistIDs()
        if let found = await followed { followedArtistIDs = Set(found.map(\.id)) }
        let savedAlbums = await albums
        let savedPlaylists = await playlists
        if let savedAlbums { savedAlbumIDs = savedAlbums }
        if let savedPlaylists { savedPlaylistIDs = savedPlaylists }
        if savedAlbums != nil, savedPlaylists != nil { knowsSavedItems = true }
        if let found = await liked { likedIDs = found }
        if let found = await own { ownPlaylists = found }
        if let found = await account { self.account = found }
    }

    func refreshAccount() async {
        if let found = try? await catalog.account() { account = found }
    }

    func refreshPlaylists() async {
        if let found = try? await catalog.ownPlaylists() { ownPlaylists = found }
    }

    func isLiked(_ trackID: String) -> Bool { likedIDs.contains(trackID) }

    /// Likes or unlikes a track. The heart changes at once and changes back if Tidal refuses.
    @discardableResult
    func toggleLike(_ track: Track) async -> String? {
        let liked = !likedIDs.contains(track.id)
        if liked { likedIDs.insert(track.id) } else { likedIDs.remove(track.id) }
        do {
            try await catalog.setLiked(liked, trackID: track.id)
            return liked ? "Added to Liked tracks" : "Removed from Liked tracks"
        } catch {
            if liked { likedIDs.remove(track.id) } else { likedIDs.insert(track.id) }
            return "Tidal didn't save that: \(error.localizedDescription)"
        }
    }

    func isFollowing(_ artistID: String) -> Bool { followedArtistIDs.contains(artistID) }

    /// Follows or unfollows an artist. The button changes at once and changes back if Tidal refuses.
    func toggleFollow(_ artist: ArtistRef) async -> String {
        let following = !followedArtistIDs.contains(artist.id)
        if following { followedArtistIDs.insert(artist.id) } else { followedArtistIDs.remove(artist.id) }
        do {
            try await catalog.setFollowing(following, artistID: artist.id)
            return following ? "Following \(artist.name)" : "Unfollowed \(artist.name)"
        } catch {
            if following { followedArtistIDs.remove(artist.id) } else { followedArtistIDs.insert(artist.id) }
            return "Tidal didn't save that: \(error.localizedDescription)"
        }
    }

    func isSaved(albumID: String) -> Bool { savedAlbumIDs.contains(albumID) }

    func isSaved(playlistID: String) -> Bool { savedPlaylistIDs.contains(playlistID) }

    /// Adds an album to the library or removes it. Changes back if Tidal refuses.
    func toggleSaved(albumID: String, title: String) async -> String {
        let saved = !savedAlbumIDs.contains(albumID)
        if saved { savedAlbumIDs.insert(albumID) } else { savedAlbumIDs.remove(albumID) }
        do {
            try await catalog.setSaved(saved, albumID: albumID)
            return saved ? "Added \(title) to your library" : "Removed \(title) from your library"
        } catch {
            if saved { savedAlbumIDs.remove(albumID) } else { savedAlbumIDs.insert(albumID) }
            return "Tidal didn't save that: \(error.localizedDescription)"
        }
    }

    /// Adds a playlist to the library or removes it. Changes back if Tidal refuses.
    func toggleSaved(playlist: Playlist) async -> String {
        let saved = !savedPlaylistIDs.contains(playlist.id)
        if saved { savedPlaylistIDs.insert(playlist.id) } else { savedPlaylistIDs.remove(playlist.id) }
        do {
            try await catalog.setSaved(saved, playlistID: playlist.id)
            return saved ? "Added \(playlist.name) to your library" : "Removed \(playlist.name) from your library"
        } catch {
            if saved { savedPlaylistIDs.remove(playlist.id) } else { savedPlaylistIDs.insert(playlist.id) }
            return "Tidal didn't save that: \(error.localizedDescription)"
        }
    }

    func isOwn(_ playlistID: String) -> Bool {
        ownPlaylists.contains { $0.id == playlistID }
    }

    func createPlaylist(name: String, description: String? = nil, isPublic: Bool) async throws -> Playlist {
        let playlist = try await catalog.createPlaylist(name: name, description: description, isPublic: isPublic)
        ownPlaylists.insert(playlist, at: 0)
        savedPlaylistIDs.insert(playlist.id)
        return playlist
    }

    func deletePlaylist(id: String) async throws {
        try await catalog.deletePlaylist(id: id)
        ownPlaylists.removeAll { $0.id == id }
        savedPlaylistIDs.remove(id)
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
