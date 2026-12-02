import Foundation
import Observation

/// Search, favorites and detail pages from the v2 API, read with the logged-in user's token.
@MainActor
@Observable
final class TidalCatalog {
    private let auth: TidalAuth

    /// Tidal allows at most 10 include paths per request.
    private enum Include {
        static let trackDetails = "items,items.artists,items.albums.coverArt"
    }

    init(auth: TidalAuth) {
        self.auth = auth
    }

    // MARK: - Search

    func search(_ text: String) async throws -> SearchResults {
        // Two requests, because one would need more than 10 include paths.
        async let tracksAndArtists = get("searchResults", [
            ("filter[query]", text),
            ("include", "tracks,tracks.artists,tracks.albums.coverArt,artists,artists.profileArt"),
        ])
        async let albumsAndPlaylists = get("searchResults", [
            ("filter[query]", text),
            ("include", "albums,albums.artists,albums.coverArt,playlists,playlists.coverArt"),
        ])
        let first = try await tracksAndArtists
        let second = try await albumsAndPlaylists

        var results = SearchResults()
        if let result = first.primary.first {
            results.tracks = first.related(result, "tracks").compactMap { first.track($0) }
            results.artists = first.related(result, "artists").compactMap { first.artist($0) }
        }
        if let result = second.primary.first {
            results.albums = second.related(result, "albums").compactMap { second.album($0) }
            results.playlists = second.related(result, "playlists").compactMap { second.playlist($0) }
        }
        return results
    }

    // MARK: - Favorites

    func favoriteTracks(cursor: String?) async throws -> Page<Track> {
        let document = try await get("userCollectionTracks/me/relationships/items", [
            ("include", Include.trackDetails), ("sort", "-addedAt"),
        ], cursor: cursor)
        let tracks = document.primaryResources(ofType: "tracks").compactMap { document.track($0.resource) }
        return Page(items: tracks, nextCursor: document.nextCursor)
    }

    func favoriteAlbums(cursor: String?) async throws -> Page<Album> {
        let document = try await get("userCollectionAlbums/me/relationships/items", [
            ("include", "items,items.artists,items.coverArt"), ("sort", "-addedAt"),
        ], cursor: cursor)
        let albums = document.primaryResources(ofType: "albums").compactMap { document.album($0.resource) }
        return Page(items: albums, nextCursor: document.nextCursor)
    }

    func favoriteArtists(cursor: String?) async throws -> Page<Artist> {
        let document = try await get("userCollectionArtists/me/relationships/items", [
            ("include", "items,items.profileArt"), ("sort", "-addedAt"),
        ], cursor: cursor)
        let artists = document.primaryResources(ofType: "artists").compactMap { document.artist($0.resource) }
        return Page(items: artists, nextCursor: document.nextCursor)
    }

    /// Playlists in the user's collection. Tidal lists the user's own
    /// playlists here too, next to the favorited ones.
    func collectionPlaylists(cursor: String?) async throws -> Page<Playlist> {
        let document = try await get("userCollectionPlaylists/me/relationships/items", [
            ("include", "items,items.coverArt"), ("sort", "-addedAt"),
        ], cursor: cursor)
        let playlists = document.primaryResources(ofType: "playlists").compactMap { document.playlist($0.resource) }
        return Page(items: playlists, nextCursor: document.nextCursor)
    }

    /// Ids of the playlists the user owns, used to split own and favorited playlists.
    func ownPlaylistIDs() async throws -> Set<String> {
        var ids = Set<String>()
        var cursor: String?
        for _ in 0..<20 {
            let document = try await get("playlists", [("filter[owners.id]", "me")], cursor: cursor)
            for resource in document.primary {
                if let id = resource["id"] as? String { ids.insert(id) }
            }
            guard let next = document.nextCursor else { break }
            cursor = next
        }
        return ids
    }

    // MARK: - Mixes

    /// Tidal's personal mixes. Each one is a playlist that Musa opens like any other.
    enum MixKind: String {
        case daily = "userDailyMixes"
        case discovery = "userDiscoveryMixes"
        case newReleases = "userNewReleaseMixes"
    }

    func mixes(_ kind: MixKind) async throws -> [Playlist] {
        let document = try await get("\(kind.rawValue)/me", [("include", "items,items.coverArt")])
        guard let root = document.primary.first else { return [] }
        return document.related(root, "items").compactMap { document.playlist($0) }
    }

    // MARK: - Details

    func track(id: String) async throws -> Track {
        let document = try await get("tracks/\(id)", [("include", "artists,albums,albums.coverArt")])
        guard let resource = document.primary.first, let track = document.track(resource) else {
            throw TidalError.unexpected("Unexpected track response.")
        }
        return track
    }

    func album(id: String) async throws -> Album {
        let document = try await get("albums/\(id)", [("include", "artists,coverArt")])
        guard let resource = document.primary.first, let album = document.album(resource) else {
            throw TidalError.unexpected("Unexpected album response.")
        }
        return album
    }

    func albumTracks(album: AlbumRef, cursor: String?) async throws -> Page<Track> {
        let document = try await get("albums/\(album.id)/relationships/items", [
            ("include", "items,items.artists"),
        ], cursor: cursor)
        let tracks = document.primaryResources(ofType: "tracks").compactMap {
            document.track($0.resource, meta: $0.meta, album: album)
        }
        return Page(items: tracks, nextCursor: document.nextCursor)
    }

    func artist(id: String) async throws -> Artist {
        let document = try await get("artists/\(id)", [("include", "profileArt")])
        guard let resource = document.primary.first, let artist = document.artist(resource) else {
            throw TidalError.unexpected("Unexpected artist response.")
        }
        return artist
    }

    /// The artist's tracks, most popular first. FINGERPRINT folds duplicate releases into one.
    func artistTopTracks(id: String, cursor: String?) async throws -> Page<Track> {
        let document = try await get("artists/\(id)/relationships/tracks", [
            ("collapseBy", "FINGERPRINT"),
            ("include", "tracks,tracks.artists,tracks.albums.coverArt"),
        ], cursor: cursor)
        let tracks = document.primaryResources(ofType: "tracks").compactMap { document.track($0.resource) }
        return Page(items: tracks, nextCursor: document.nextCursor)
    }

    func artistAlbums(id: String, cursor: String?) async throws -> Page<Album> {
        let document = try await get("artists/\(id)/relationships/albums", [
            ("include", "albums,albums.coverArt,albums.artists"),
        ], cursor: cursor)
        let albums = document.primaryResources(ofType: "albums").compactMap { document.album($0.resource) }
        return Page(items: albums, nextCursor: document.nextCursor)
    }

    func playlist(id: String) async throws -> Playlist {
        let document = try await get("playlists/\(id)", [("include", "coverArt")])
        guard let resource = document.primary.first, let playlist = document.playlist(resource) else {
            throw TidalError.unexpected("Unexpected playlist response.")
        }
        return playlist
    }

    /// Playlist tracks. Videos in the playlist are skipped.
    func playlistTracks(id: String, cursor: String?) async throws -> Page<Track> {
        let document = try await get("playlists/\(id)/relationships/items", [
            ("include", Include.trackDetails),
        ], cursor: cursor)
        let tracks = document.primaryResources(ofType: "tracks").compactMap { document.track($0.resource) }
        return Page(items: tracks, nextCursor: document.nextCursor)
    }

    // MARK: - Requests

    private func get(_ path: String, _ query: [(String, String)], cursor: String? = nil) async throws -> JSONAPIDocument {
        let token = try await auth.validAccessToken()
        guard let country = auth.session?.countryCode else { throw TidalError.notLoggedIn }
        var fullQuery = [("countryCode", country)] + query
        if let cursor { fullQuery.append(("page[cursor]", cursor)) }
        let json = try await TidalAPI.get(path, token: token, query: fullQuery)
        return JSONAPIDocument(json)
    }
}
