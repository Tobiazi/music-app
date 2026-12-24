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

    /// The account whose collection this reads. Nil when nobody is logged in.
    var userID: Int? { auth.session?.userId }

    // MARK: - Search

    /// Tracks, albums, artists and playlists mixed in one list, most relevant
    /// first. One request, for the list shown while typing.
    func searchTopHits(_ text: String) async throws -> [SearchHit] {
        try await get("searchResults", [
            ("filter[query]", text),
            ("include", "topHits,topHits.artists,topHits.albums.coverArt,topHits.coverArt,topHits.profileArt"),
        ]) { document in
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
    }

    func search(_ text: String) async throws -> SearchResults {
        // Two requests, because one would need more than 10 include paths.
        async let tracksAndArtists = get("searchResults", [
            ("filter[query]", text),
            ("include", "tracks,tracks.artists,tracks.albums.coverArt,artists,artists.profileArt"),
        ]) { document -> SearchResults in
            var results = SearchResults()
            guard let result = document.primary.first else { return results }
            results.tracks = document.related(result, "tracks").compactMap { document.track($0) }
            results.artists = document.related(result, "artists").compactMap { document.artist($0) }
            return results
        }
        async let albumsAndPlaylists = get("searchResults", [
            ("filter[query]", text),
            ("include", "albums,albums.artists,albums.coverArt,playlists,playlists.coverArt"),
        ]) { document -> SearchResults in
            var results = SearchResults()
            guard let result = document.primary.first else { return results }
            results.albums = document.related(result, "albums").compactMap { document.album($0) }
            results.playlists = document.related(result, "playlists").compactMap { document.playlist($0) }
            return results
        }
        var results = try await tracksAndArtists
        let second = try await albumsAndPlaylists
        results.albums = second.albums
        results.playlists = second.playlists
        return results
    }

    // MARK: - Favorites

    func favoriteTracks(cursor: String?, sort: TrackSort = .recent) async throws -> Page<Track> {
        try await get("userCollectionTracks/me/relationships/items", [
            ("include", Include.trackDetails), ("sort", sort.rawValue),
        ], cursor: cursor) { document in
            let tracks = document.primaryResources(ofType: "tracks").compactMap { document.track($0.resource) }
            return Page(items: tracks, nextCursor: document.nextCursor)
        }
    }

    func favoriteAlbums(cursor: String?, sort: AlbumSort = .recent) async throws -> Page<Album> {
        try await get("userCollectionAlbums/me/relationships/items", [
            ("include", "items,items.artists,items.coverArt"), ("sort", sort.rawValue),
        ], cursor: cursor) { document in
            let albums = document.primaryResources(ofType: "albums").compactMap { document.album($0.resource) }
            return Page(items: albums, nextCursor: document.nextCursor)
        }
    }

    func favoriteArtists(cursor: String?, sort: ArtistSort = .recent) async throws -> Page<Artist> {
        try await get("userCollectionArtists/me/relationships/items", [
            ("include", "items,items.profileArt"), ("sort", sort.rawValue),
        ], cursor: cursor) { document in
            let artists = document.primaryResources(ofType: "artists").compactMap { document.artist($0.resource) }
            return Page(items: artists, nextCursor: document.nextCursor)
        }
    }

    /// The read of the followed artists that is running, and its account.
    @ObservationIgnored private var followedRead: (user: Int?, task: Task<[ArtistRef], Error>)?

    /// Every followed artist, for the Updates page and the library. Both ask
    /// at launch, and the second one waits for the first one's answer.
    func allFollowedArtists() async throws -> [ArtistRef] {
        if let followedRead, followedRead.user == userID { return try await followedRead.task.value }
        let task = Task { try await readFollowedArtists() }
        followedRead = (user: userID, task: task)
        defer { if followedRead?.task == task { followedRead = nil } }
        return try await task.value
    }

    private func readFollowedArtists() async throws -> [ArtistRef] {
        var artists: [ArtistRef] = []
        var cursor: String?
        for _ in 0..<200 {
            let page: Page<ArtistRef> = try await get("userCollectionArtists/me/relationships/items", [("include", "items")], cursor: cursor) { document in
                let refs = document.primaryResources(ofType: "artists").compactMap { document.artist($0.resource)?.ref }
                return Page(items: refs, nextCursor: document.nextCursor)
            }
            artists += page.items
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return artists
    }

    /// Playlists in the user's collection. Tidal lists the user's own
    /// playlists here too, next to the favorited ones.
    func collectionPlaylists(cursor: String?, sort: PlaylistSort = .recent) async throws -> Page<Playlist> {
        try await get("userCollectionPlaylists/me/relationships/items", [
            ("include", "items,items.coverArt"), ("sort", sort.rawValue),
        ], cursor: cursor) { document in
            let playlists = document.primaryResources(ofType: "playlists").compactMap { document.playlist($0.resource) }
            return Page(items: playlists, nextCursor: document.nextCursor)
        }
    }

    /// Ids of the playlists the user owns, used to split own and favorited playlists.
    func ownPlaylistIDs() async throws -> Set<String> {
        var ids = Set<String>()
        var cursor: String?
        for _ in 0..<100 {
            let page = try await get("playlists", [("filter[owners.id]", "me")], cursor: cursor, read: Self.ids(of:))
            ids.formUnion(page.items)
            guard let next = page.nextCursor else { break }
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
        try await get("\(kind.rawValue)/me", [("include", "items,items.coverArt")]) { document in
            guard let root = document.primary.first else { return [] }
            return document.related(root, "items").compactMap { document.playlist($0) }
        }
    }

    // MARK: - Details

    func track(id: String) async throws -> Track {
        try await get("tracks/\(id)", [("include", "artists,albums,albums.coverArt")]) { document in
            guard let resource = document.primary.first, let track = document.track(resource) else {
                throw TidalError.unexpected("Unexpected track response.")
            }
            return track
        }
    }

    /// Details of up to 20 tracks for musa-stats: genres, moods (tone tags),
    /// tempo, key, popularity and the album's release date. A track Tidal
    /// doesn't return comes back with the status `notFound`, so it's looked
    /// up once and flagged instead of asked about again.
    func trackDetails(ids: [String]) async throws -> [TrackDetails] {
        let ids = Array(ids.prefix(20))
        guard !ids.isEmpty else { return [] }
        let query = ids.map { ("filter[id]", $0) } + [("include", "genres,albums,albums.genres")]
        return try await get("tracks", query) { document in
            var found: [String: TrackDetails] = [:]
            for (resource, _) in document.primaryResources(ofType: "tracks") {
                guard let id = resource["id"] as? String else { continue }
                let attributes = resource["attributes"] as? [String: Any] ?? [:]
                let album = document.related(resource, "albums").first
                // A track without genres of its own takes its album's.
                var genres = Self.genreNames(document.related(resource, "genres"))
                if genres.isEmpty, let album { genres = Self.genreNames(document.related(album, "genres")) }
                let albumAttributes = album?["attributes"] as? [String: Any] ?? [:]
                found[id] = TrackDetails(
                    id: id,
                    status: genres.isEmpty ? .noGenres : .complete,
                    genres: genres,
                    toneTags: attributes["toneTags"] as? [String] ?? [],
                    bpm: Self.number(attributes["bpm"]),
                    key: attributes["key"] as? String,
                    keyScale: attributes["keyScale"] as? String,
                    popularity: Self.number(attributes["popularity"]),
                    album: (album?["id"] as? String).map {
                        TrackDetails.AlbumPart(id: $0, releaseDate: albumAttributes["releaseDate"] as? String)
                    }
                )
            }
            return ids.map { found[$0] ?? TrackDetails(id: $0, status: .notFound) }
        }
    }

    nonisolated private static func genreNames(_ resources: [[String: Any]]) -> [String] {
        resources.compactMap { ($0["attributes"] as? [String: Any])?["genreName"] as? String }
    }

    /// A JSON number, but not a JSON true or false, which also arrive as NSNumber.
    nonisolated private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value.doubleValue
    }

    func album(id: String) async throws -> Album {
        try await get("albums/\(id)", [("include", "artists,coverArt")]) { document in
            guard let resource = document.primary.first, let album = document.album(resource) else {
                throw TidalError.unexpected("Unexpected album response.")
            }
            return album
        }
    }

    /// Albums that Tidal finds similar, for "You may also like".
    func similarAlbums(id: String) async throws -> [Album] {
        try await get("albums/\(id)", [
            ("include", "similarAlbums,similarAlbums.coverArt,similarAlbums.artists"),
        ]) { document in
            guard let root = document.primary.first else { return [] }
            return document.related(root, "similarAlbums").compactMap { document.album($0) }
        }
    }

    func albumTracks(album: AlbumRef, cursor: String?) async throws -> Page<Track> {
        try await get("albums/\(album.id)/relationships/items", [
            ("include", "items,items.artists"),
        ], cursor: cursor) { document in
            let tracks = document.primaryResources(ofType: "tracks").compactMap {
                document.track($0.resource, meta: $0.meta, album: album)
            }
            return Page(items: tracks, nextCursor: document.nextCursor)
        }
    }

    func artist(id: String) async throws -> Artist {
        try await get("artists/\(id)", [("include", "profileArt")]) { document in
            guard let resource = document.primary.first, let artist = document.artist(resource) else {
                throw TidalError.unexpected("Unexpected artist response.")
            }
            return artist
        }
    }

    /// The biography and similar artists, in one request.
    func artistExtras(id: String) async throws -> ArtistExtras {
        try await get("artists/\(id)", [
            ("include", "biography,similarArtists,similarArtists.profileArt"),
        ]) { document in
            guard let root = document.primary.first else { return ArtistExtras() }
            let text = (document.related(root, "biography").first?["attributes"] as? [String: Any])?["text"] as? String
            return ArtistExtras(
                biography: text.map(Self.plainBiography).flatMap { $0.isEmpty ? nil : $0 },
                similarArtists: document.related(root, "similarArtists").compactMap { document.artist($0) }
            )
        }
    }

    /// Tidal's biographies have <br/> line breaks and [wimpLink] tags around
    /// names. Keeps the names and the paragraphs.
    nonisolated static func plainBiography(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "<br */?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        for pattern in ["\\[/?wimpLink[^\\]]*\\]", "<[^>]+>"] {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        result = result.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
        result = result.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everyone credited on a track, in Tidal's order.
    func credits(trackID: String) async throws -> [Credit] {
        var credits: [Credit] = []
        var cursor: String?
        for _ in 0..<50 {
            let page: Page<Credit> = try await get("tracks/\(trackID)/relationships/credits", [
                ("include", "credits,credits.artist"),
            ], cursor: cursor) { document in
                let credits = document.primaryResources(ofType: "credits").compactMap { entry -> Credit? in
                    let resource = entry.resource
                    guard let id = resource["id"] as? String,
                          let attributes = resource["attributes"] as? [String: Any],
                          let name = attributes["name"] as? String
                    else { return nil }
                    let artist = document.related(resource, "artist").first.flatMap { document.artist($0)?.ref }
                    return Credit(id: id, name: name, role: attributes["role"] as? String ?? "Other", artist: artist)
                }
                return Page(items: credits, nextCursor: document.nextCursor)
            }
            credits += page.items
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return credits
    }

    /// The artist's tracks, most popular first. FINGERPRINT folds duplicate releases into one.
    func artistTopTracks(id: String, cursor: String?) async throws -> Page<Track> {
        try await get("artists/\(id)/relationships/tracks", [
            ("collapseBy", "FINGERPRINT"),
            ("include", "tracks,tracks.artists,tracks.albums.coverArt"),
        ], cursor: cursor) { document in
            let tracks = document.primaryResources(ofType: "tracks").compactMap { document.track($0.resource) }
            return Page(items: tracks, nextCursor: document.nextCursor)
        }
    }

    func artistAlbums(id: String, cursor: String?) async throws -> Page<Album> {
        try await get("artists/\(id)/relationships/albums", [
            ("include", "albums,albums.coverArt,albums.artists"),
        ], cursor: cursor) { document in
            let albums = document.primaryResources(ofType: "albums").compactMap { document.album($0.resource) }
            return Page(items: albums, nextCursor: document.nextCursor)
        }
    }

    func playlist(id: String) async throws -> Playlist {
        try await get("playlists/\(id)", [("include", "coverArt")]) { document in
            guard let resource = document.primary.first, let playlist = document.playlist(resource) else {
                throw TidalError.unexpected("Unexpected playlist response.")
            }
            return playlist
        }
    }

    /// The radio mix that Tidal makes from a track or an artist. A mix is a
    /// playlist that Tidal fills, so it opens on the playlist page.
    func radio(for kind: RadioSource, id: String) async throws -> Playlist {
        try await get("\(kind.rawValue)/\(id)", [("include", "radio,radio.coverArt")]) { document in
            guard let root = document.primary.first,
                  let resource = document.related(root, "radio").first,
                  let playlist = document.playlist(resource)
            else {
                throw TidalError.unexpected("Tidal has no radio for this \(kind == .track ? "track" : "artist").")
            }
            return playlist
        }
    }

    enum RadioSource: String {
        case track = "tracks"
        case artist = "artists"
    }

    /// Playlist tracks. Videos in the playlist are skipped.
    func playlistTracks(id: String, cursor: String?) async throws -> Page<Track> {
        try await get("playlists/\(id)/relationships/items", [
            ("include", Include.trackDetails),
        ], cursor: cursor) { document in
            let tracks = document.primaryResources(ofType: "tracks").compactMap { document.track($0.resource) }
            return Page(items: tracks, nextCursor: document.nextCursor)
        }
    }

    /// The same tracks, each with Tidal's id for its place in the playlist.
    func listedTracks(playlistID id: String, cursor: String?) async throws -> Page<ListedTrack> {
        try await get("playlists/\(id)/relationships/items", [
            ("include", Include.trackDetails),
        ], cursor: cursor) { document in
            let tracks: [ListedTrack] = document.primaryResources(ofType: "tracks").compactMap { entry in
                document.track(entry.resource).map { ListedTrack(track: $0, itemID: entry.meta?["itemId"] as? String) }
            }
            return Page(items: tracks, nextCursor: document.nextCursor)
        }
    }

    // MARK: - Account

    /// The profile from v2 users/me and the subscription from v1. When only
    /// the subscription fails, the account comes back without it.
    func account() async throws -> TidalAccount {
        // Side by side: neither needs the other's answer.
        async let plan = try? subscription()
        var account = try await get("users/me", []) { document -> TidalAccount in
            let attributes = document.primary.first?["attributes"] as? [String: Any] ?? [:]
            func text(_ key: String) -> String? {
                (attributes[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
            }
            return TidalAccount(
                username: text("username"),
                firstName: text("firstName"),
                lastName: text("lastName"),
                email: text("email"),
                emailVerified: attributes["emailVerified"] as? Bool,
                country: text("country")
            )
        }
        account.subscription = await plan
        return account
    }

    private func subscription() async throws -> TidalSubscription {
        let token = try await auth.validAccessToken()
        guard let session = auth.session else { throw TidalError.notLoggedIn }
        let json = try await TidalAPI.getV1(
            "users/\(session.userId)/subscription",
            token: token,
            query: [("countryCode", session.countryCode)]
        )
        return TidalSubscription(
            type: (json["subscription"] as? [String: Any])?["type"] as? String,
            status: json["status"] as? String,
            startDate: TidalSubscription.date(json["startDate"]),
            validUntil: TidalSubscription.date(json["validUntil"]),
            highestSoundQuality: json["highestSoundQuality"] as? String,
            paymentType: json["paymentType"] as? String
        )
    }

    // MARK: - Browse

    /// Tidal asks for an app version with these pages. Any recent one works.
    private static let pageClient: [(String, String)] = [
        ("deviceType", "PHONE"), ("systemType", "IOS"), ("clientVersion", "2.170.0"), ("locale", "en-US"),
    ]

    enum BrowsePage: String {
        /// "For you": essentials, recommended new tracks.
        case forYou = "HOME_STATIC"
        /// "Staff picks": playlists and tracks Tidal's editors chose.
        case staffPicks = "HOME_EDITORIAL"
    }

    /// The sections of one of Tidal's home pages, each with its first items.
    func browse(_ page: BrowsePage) async throws -> [BrowseModule] {
        try await get("dynamicPages", Self.pageClient + [
            ("filter[pageType]", page.rawValue),
            ("filter[subject]", "users:me"),
            ("include", "modules,modules.items,modules.items.coverArt,modules.items.artists,modules.items.albums.coverArt,modules.items.profileArt"),
        ]) { document in
            guard let root = document.primary.first else { return [] }
            return document.related(root, "modules").compactMap { module -> BrowseModule? in
                guard let id = module["id"] as? String else { return nil }
                let attributes = module["attributes"] as? [String: Any] ?? [:]
                let items = document.related(module, "items").compactMap { document.browseItem($0) }
                guard !items.isEmpty else { return nil }
                let links = ((module["relationships"] as? [String: Any])?["items"] as? [String: Any])?["links"] as? [String: Any]
                let next = (links?["meta"] as? [String: Any])?["nextCursor"] as? String
                return BrowseModule(
                    id: id,
                    title: (attributes["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Picked for you",
                    layout: attributes["previewLayout"] as? String ?? "GRID",
                    items: items,
                    nextCursor: next
                )
            }
        }
    }

    /// More items of a Browse section, for its own page.
    func browseItems(module id: String, cursor: String?) async throws -> Page<BrowseItem> {
        try await get("dynamicModules/\(id)/relationships/items", Self.pageClient + [
            ("include", "items,items.coverArt,items.artists,items.albums.coverArt,items.profileArt"),
        ], cursor: cursor) { document in
            let items = document.primary.compactMap { document.resolve($0).flatMap(document.browseItem) }
            return Page(items: items, nextCursor: document.nextCursor)
        }
    }

    // MARK: - Collection

    /// Every id in one of the user's collections, read page by page without details.
    private func collectionIDs(_ collection: String) async throws -> Set<String> {
        var ids = Set<String>()
        var cursor: String?
        for _ in 0..<1000 {
            let page = try await get("\(collection)/me/relationships/items", [], cursor: cursor, read: Self.ids(of:))
            ids.formUnion(page.items)
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return ids
    }

    func likedTrackIDs() async throws -> Set<String> {
        try await collectionIDs("userCollectionTracks")
    }

    func savedAlbumIDs() async throws -> Set<String> {
        try await collectionIDs("userCollectionAlbums")
    }

    /// Saved playlists. Tidal lists the user's own playlists here too.
    func savedPlaylistIDs() async throws -> Set<String> {
        try await collectionIDs("userCollectionPlaylists")
    }

    /// Adds an album to the library, or removes it.
    func setSaved(_ saved: Bool, albumID: String) async throws {
        let token = try await auth.validAccessToken()
        try await TidalAPI.send(
            saved ? "POST" : "DELETE",
            "userCollectionAlbums/me/relationships/items",
            token: token,
            body: ["data": [["id": albumID, "type": "albums"]]]
        )
    }

    /// Adds someone else's playlist to the library, or removes it.
    func setSaved(_ saved: Bool, playlistID: String) async throws {
        let token = try await auth.validAccessToken()
        try await TidalAPI.send(
            saved ? "POST" : "DELETE",
            "userCollectionPlaylists/me/relationships/items",
            token: token,
            body: ["data": [["id": playlistID, "type": "playlists"]]]
        )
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
        // A read from before the change doesn't have it.
        followedRead = nil
        defer { followedRead = nil }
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
        for _ in 0..<100 {
            let page: Page<Playlist> = try await get("playlists", [("filter[owners.id]", "me"), ("include", "coverArt")], cursor: cursor) { document in
                Page(items: document.primary.compactMap { document.playlist($0) }, nextCursor: document.nextCursor)
            }
            playlists += page.items
            guard let next = page.nextCursor else { break }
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

    /// Changes the name and description, and with `isPublic` who can find it.
    func renamePlaylist(id: String, name: String, description: String?, isPublic: Bool? = nil) async throws {
        let token = try await auth.validAccessToken()
        var attributes: [String: Any] = ["name": name]
        // Nil leaves Tidal's description as it is.
        if let description { attributes["description"] = description }
        if let isPublic { attributes["accessType"] = isPublic ? "PUBLIC" : "UNLISTED" }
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
        try await get("playlists/\(id)/relationships/items", [
            ("include", Include.trackDetails),
        ], cursor: cursor) { document in
            let items: [PlaylistItem] = document.primaryResources(ofType: "tracks").compactMap { entry in
                guard let itemID = entry.meta?["itemId"] as? String, let track = document.track(entry.resource) else { return nil }
                return PlaylistItem(itemID: itemID, track: track)
            }
            return Page(items: items, nextCursor: document.nextCursor)
        }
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
        try await get("tracks/\(trackID)", [("include", "lyrics")]) { document -> Lyrics? in
            guard let track = document.primary.first,
                  let lyrics = document.related(track, "lyrics").first,
                  let attributes = lyrics["attributes"] as? [String: Any]
            else { return nil }
            let provider = (attributes["provider"] as? [String: Any])?["name"] as? String
            return Lyrics(lrc: attributes["lrcText"] as? String, text: attributes["text"] as? String, provider: provider)
        }
    }

    // MARK: - Requests

    // MARK: - Moving artwork

    /// The mp4 of an album's video cover, square, about 1080 pixels wide.
    /// Nil when the album has a still cover only.
    func albumVideoCover(albumID: String) async throws -> URL? {
        try await get("albums/\(albumID)", [("include", "coverArt")]) { document -> URL? in
            guard let album = document.primary.first.flatMap(document.resolve) else { return nil }
            return document.videoArtwork(of: album, "coverArt")?.url(width: 1080)
        }
    }

    /// The official music video of a track, found by searching for its
    /// artist and title. Audio-only and live versions are left out.
    func musicVideo(for track: Track) async throws -> MusicVideo? {
        let artist = track.artists.first?.name ?? ""
        return try await get("searchResults", [
            ("filter[query]", "\(artist) \(track.title)"),
            ("include", "videos,videos.artists"),
        ]) { document -> MusicVideo? in
            guard let result = document.primary.first.flatMap(document.resolve) else { return nil }
            let wantedTitle = MusicVideo.normalized(track.title)
            let artistIDs = Set(track.artists.map(\.id))
            for video in document.related(result, "videos") {
                guard let id = video["id"] as? String,
                      let attributes = video["attributes"] as? JSONAPIDocument.Object,
                      let title = attributes["title"] as? String
                else { continue }
                let version = (attributes["version"] as? String)?.lowercased() ?? ""
                if ["audio", "visualizer", "visualiser", "live", "lyric"].contains(where: version.contains) { continue }
                guard MusicVideo.normalized(title) == wantedTitle else { continue }
                let videoArtists = Set(document.artistRefs(of: video).map(\.id))
                guard !videoArtists.isDisjoint(with: artistIDs) else { continue }
                return MusicVideo(id: id, title: title, duration: TidalAPI.parseISODuration(attributes["duration"] as? String))
            }
            return nil
        }
    }

    /// The HLS playlist of a music video. Its variants list MPEG-TS segments.
    func musicVideoPlaylist(videoID: String) async throws -> URL {
        let token = try await auth.validAccessToken()
        guard let country = auth.session?.countryCode else { throw TidalError.notLoggedIn }
        let json = try await TidalAPI.get("videoManifests/\(videoID)", token: token, query: [
            ("countryCode", country), ("uriScheme", "HTTPS"), ("usage", "PLAYBACK"),
        ])
        guard let attributes = (json["data"] as? [String: Any])?["attributes"] as? [String: Any],
              let href = (attributes["link"] as? [String: Any])?["href"] as? String,
              let url = URL(string: href)
        else { throw TidalError.unexpected("The video manifest has no playlist.") }
        return url
    }

    /// The ids of a page's resources, whatever their kind.
    nonisolated private static func ids(of document: JSONAPIDocument) -> Page<String> {
        Page(items: document.primary.compactMap { $0["id"] as? String }, nextCursor: document.nextCursor)
    }

    /// GETs a path and makes something of the answer with `read`, which runs
    /// off the main thread: a page of tracks takes a few milliseconds to go
    /// through. It must capture plain values only.
    private func get<T>(
        _ path: String, _ query: [(String, String)], cursor: String? = nil,
        read: @escaping @Sendable (JSONAPIDocument) throws -> T
    ) async throws -> T {
        let token = try await auth.validAccessToken()
        guard let session = auth.session else { throw TidalError.notLoggedIn }
        var fullQuery = [("countryCode", session.countryCode)] + query
        if let cursor { fullQuery.append(("page[cursor]", cursor)) }
        let answer: T
        do {
            answer = try await TidalAPI.get(path, token: token, query: fullQuery, read: read)
        } catch TidalError.http(401, _) {
            // Tidal refused the token before it expired: once more with a new one.
            auth.invalidate(token: token)
            let fresh = try await auth.validAccessToken()
            try check(session.userId)
            answer = try await TidalAPI.get(path, token: fresh, query: fullQuery, read: read)
        }
        try check(session.userId)
        return answer
    }

    /// Throws when the account that asked has logged out meanwhile. Its
    /// answer mustn't end up in the next account's pages.
    private func check(_ user: Int) throws {
        guard userID == user else { throw TidalError.notLoggedIn }
    }
}
