import Foundation
import Observation

/// What Musa knows about the user's collection across screens: liked tracks,
/// own playlists and the name for Home's greeting.
@MainActor
@Observable
final class LibraryState {
    private(set) var likedIDs: Set<String> = []
    private(set) var followedArtistIDs: Set<String> = []
    private(set) var ownPlaylists: [Playlist] = []
    private(set) var displayName: String?

    @ObservationIgnored private let catalog: TidalCatalog

    init(catalog: TidalCatalog) {
        self.catalog = catalog
    }

    func refresh() async {
        async let liked = try? catalog.likedTrackIDs()
        async let own = try? catalog.ownPlaylists()
        async let name = try? catalog.displayName()
        async let followed = try? catalog.allFollowedArtists()
        if let found = await followed { followedArtistIDs = Set(found.map(\.id)) }
        if let found = await liked { likedIDs = found }
        if let found = await own { ownPlaylists = found }
        if let found = (await name) ?? nil { displayName = found }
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

    func isOwn(_ playlistID: String) -> Bool {
        ownPlaylists.contains { $0.id == playlistID }
    }

    func createPlaylist(name: String, isPublic: Bool) async throws -> Playlist {
        let playlist = try await catalog.createPlaylist(name: name, description: nil, isPublic: isPublic)
        ownPlaylists.insert(playlist, at: 0)
        return playlist
    }

    func deletePlaylist(id: String) async throws {
        try await catalog.deletePlaylist(id: id)
        ownPlaylists.removeAll { $0.id == id }
    }

    func add(_ tracks: [Track], to playlist: Playlist) async throws {
        try await catalog.addTracks(tracks.map(\.id), toPlaylist: playlist.id)
    }
}

/// Recent searches, newest first, stored on the phone.
@MainActor
@Observable
final class SearchHistory {
    private(set) var queries: [String]

    private static let key = "search.history"
    private static let limit = 30

    init() {
        queries = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    func add(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queries.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        queries.insert(trimmed, at: 0)
        if queries.count > Self.limit { queries.removeLast(queries.count - Self.limit) }
        save()
    }

    func remove(_ query: String) {
        queries.removeAll { $0 == query }
        save()
    }

    func clear() {
        queries = []
        save()
    }

    private func save() {
        UserDefaults.standard.set(queries, forKey: Self.key)
    }
}
