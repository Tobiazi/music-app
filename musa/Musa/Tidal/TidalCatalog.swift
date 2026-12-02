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

    /// Tracks, albums, artists and playlists mixed in one list, most relevant
    /// first. One request, for the list shown while typing.
    func searchTopHits(_ text: String) async throws -> [SearchHit] {
        let document = try await get("searchResults", [
            ("filter[query]", text),
            ("include", "topHits,topHits.artists,topHits.albums.coverArt,topHits.coverArt,topHits.profileArt"),
        ])
        guard let result = document.primary.first else { return [] }
        return document.related(result, "topHits").compactMap { resource -> SearchHit? in
            switch resource["type"] as? String {
            case "tracks": document.track(resource).map(SearchHit.track)
            case "albums": document.album(resource).map(SearchHit.album)
            case "artists": document.artist(resource).map(SearchHit.artist)
            case "playlists": document.playlist(resource).map(SearchHit.playlist)
            default: nil
            }
        }
    }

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

    /// Every followed artist, for the Updates page.
    func allFollowedArtists() async throws -> [ArtistRef] {
        var artists: [ArtistRef] = []
        var cursor: String?
        for _ in 0..<50 {
            let document = try await get("userCollectionArtists/me/relationships/items", [("include", "items")], cursor: cursor)
            artists += document.primaryResources(ofType: "artists").compactMap { document.artist($0.resource)?.ref }
            guard let next = document.nextCursor else { break }
            cursor = next
        }
        return artists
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

    /// The radio mix that Tidal makes from a track or an artist. A mix is a
    /// playlist that Tidal fills, so it opens on the playlist page.
    func radio(for kind: RadioSource, id: String) async throws -> Playlist {
        let document = try await get("\(kind.rawValue)/\(id)", [("include", "radio,radio.coverArt")])
        guard let root = document.primary.first,
              let resource = document.related(root, "radio").first,
              let playlist = document.playlist(resource)
        else {
            throw TidalError.unexpected("Tidal has no radio for this \(kind == .track ? "track" : "artist").")
        }
        return playlist
    }

    enum RadioSource: String {
        case track = "tracks"
        case artist = "artists"
    }

    /// Playlist tracks. Videos in the playlist are skipped.
    func playlistTracks(id: String, cursor: String?) async throws -> Page<Track> {
        let document = try await get("playlists/\(id)/relationships/items", [
            ("include", Include.trackDetails),
        ], cursor: cursor)
        let tracks = document.primaryResources(ofType: "tracks").compactMap { document.track($0.resource) }
        return Page(items: tracks, nextCursor: document.nextCursor)
    }

    // MARK: - Account

    /// The user's first name, or the username when there is no first name.
    func displayName() async throws -> String? {
        let document = try await get("users/me", [])
        guard let attributes = document.primary.first?["attributes"] as? [String: Any] else { return nil }
        let first = (attributes["firstName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return first ?? (attributes["username"] as? String)
    }

    // MARK: - Liked tracks

    /// Every liked track id, read page by page without track details.
    func likedTrackIDs() async throws -> Set<String> {
        var ids = Set<String>()
        var cursor: String?
        for _ in 0..<200 {
            let document = try await get("userCollectionTracks/me/relationships/items", [], cursor: cursor)
            for resource in document.primary {
                if let id = resource["id"] as? String { ids.insert(id) }
            }
            guard let next = document.nextCursor else { break }
            cursor = next
        }
        return ids
    }

    func setLiked(_ liked: Bool, trackID: String) async throws {
        let token = try await auth.validAccessToken()
        try await TidalAPI.send(
            liked ? "POST" : "DELETE",
            "userCollectionTracks/me/relationships/items",
            token: token,
            body: ["data": [["id": trackID, "type": "tracks"]]]
        )
    }

    /// Follows or unfollows an artist. Followed artists are the Artists list in Library.
    func setFollowing(_ following: Bool, artistID: String) async throws {
        let token = try await auth.validAccessToken()
        try await TidalAPI.send(
            following ? "POST" : "DELETE",
            "userCollectionArtists/me/relationships/items",
            token: token,
            body: ["data": [["id": artistID, "type": "artists"]]]
        )
    }

    // MARK: - Own playlists

    /// The user's own playlists, newest first, with covers.
    func ownPlaylists() async throws -> [Playlist] {
        var playlists: [Playlist] = []
        var cursor: String?
        for _ in 0..<20 {
            let document = try await get("playlists", [("filter[owners.id]", "me"), ("include", "coverArt")], cursor: cursor)
            playlists += document.primary.compactMap { document.playlist($0) }
            guard let next = document.nextCursor else { break }
            cursor = next
        }
        return playlists
    }

    func createPlaylist(name: String, description: String?, isPublic: Bool) async throws -> Playlist {
        let token = try await auth.validAccessToken()
        var attributes: [String: Any] = ["name": name, "accessType": isPublic ? "PUBLIC" : "UNLISTED"]
        if let description, !description.isEmpty { attributes["description"] = description }
        let json = try await TidalAPI.send(
            "POST", "playlists", token: token,
            query: [("countryCode", auth.session?.countryCode ?? "US")],
            body: ["data": ["type": "playlists", "attributes": attributes]]
        )
        let document = JSONAPIDocument(json)
        if let resource = document.primary.first, let playlist = document.playlist(resource) {
            return playlist
        }
        throw TidalError.unexpected("Tidal created the playlist but sent no playlist back.")
    }

    func renamePlaylist(id: String, name: String, description: String?) async throws {
        let token = try await auth.validAccessToken()
        var attributes: [String: Any] = ["name": name]
        attributes["description"] = description ?? ""
        try await TidalAPI.send(
            "PATCH", "playlists/\(id)", token: token,
            body: ["data": ["id": id, "type": "playlists", "attributes": attributes]]
        )
    }

    func deletePlaylist(id: String) async throws {
        let token = try await auth.validAccessToken()
        try await TidalAPI.send("DELETE", "playlists/\(id)", token: token)
    }

    /// Adds tracks to the end of a playlist. Tracks already in it are skipped.
    func addTracks(_ trackIDs: [String], toPlaylist id: String) async throws {
        let token = try await auth.validAccessToken()
        // Tidal takes at most 20 items per request.
        for start in stride(from: 0, to: trackIDs.count, by: 20) {
            let chunk = trackIDs[start..<min(start + 20, trackIDs.count)]
            try await TidalAPI.send(
                "POST", "playlists/\(id)/relationships/items", token: token,
                body: [
                    "data": chunk.map { ["id": $0, "type": "tracks"] },
                    "meta": ["onDuplicates": "SKIP"],
                ]
            )
        }
    }

    /// Playlist tracks with the item ids that removing and moving need.
    func playlistItems(id: String, cursor: String?) async throws -> Page<PlaylistItem> {
        let document = try await get("playlists/\(id)/relationships/items", [
            ("include", Include.trackDetails),
        ], cursor: cursor)
        let items: [PlaylistItem] = document.primaryResources(ofType: "tracks").compactMap { entry in
            guard let itemID = entry.meta?["itemId"] as? String, let track = document.track(entry.resource) else { return nil }
            return PlaylistItem(itemID: itemID, track: track)
        }
        return Page(items: items, nextCursor: document.nextCursor)
    }

    func removeItems(_ items: [PlaylistItem], fromPlaylist id: String) async throws {
        let token = try await auth.validAccessToken()
        try await TidalAPI.send(
            "DELETE", "playlists/\(id)/relationships/items", token: token,
            body: ["data": items.map { ["id": $0.track.id, "type": "tracks", "meta": ["itemId": $0.itemID]] }]
        )
    }

    /// Moves an item in front of another item, or to the end when `before` is nil.
    func moveItem(_ item: PlaylistItem, before: PlaylistItem?, inPlaylist id: String) async throws {
        let token = try await auth.validAccessToken()
        let meta: [String: Any] = before.map { ["positionBefore": $0.itemID] } ?? ["mode": "INCREMENTAL"]
        try await TidalAPI.send(
            "PATCH", "playlists/\(id)/relationships/items", token: token,
            body: [
                "data": [["id": item.track.id, "type": "tracks", "meta": ["itemId": item.itemID]]],
                "meta": meta,
            ]
        )
    }

    // MARK: - Lyrics

    /// The track's lyrics, or nil when Tidal has none.
    func lyrics(trackID: String) async throws -> Lyrics? {
        let document = try await get("tracks/\(trackID)", [("include", "lyrics")])
        guard let track = document.primary.first,
              let lyrics = document.related(track, "lyrics").first,
              let attributes = lyrics["attributes"] as? [String: Any]
        else { return nil }
        let provider = (attributes["provider"] as? [String: Any])?["name"] as? String
        return Lyrics(lrc: attributes["lrcText"] as? String, text: attributes["text"] as? String, provider: provider)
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
