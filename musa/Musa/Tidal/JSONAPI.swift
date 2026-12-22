import Foundation

/// Reads a JSON:API response from the v2 API.
///
/// Relationship lists (`relationships.<name>.data`) keep Tidal's order, while
/// `included` has no order, so lists are always built from the relationship
/// ids and looked up in `included`.
struct JSONAPIDocument {
    typealias Object = [String: Any]

    /// The primary data as a list. A single resource becomes a list of one.
    let primary: [Object]
    let nextCursor: String?
    private let index: [String: Object]

    init(_ json: Object) {
        if let list = json["data"] as? [Object] {
            primary = list
        } else if let one = json["data"] as? Object {
            primary = [one]
        } else {
            primary = []
        }
        var index: [String: Object] = [:]
        let included = (json["included"] as? [Object]) ?? []
        for resource in included + primary where resource["attributes"] != nil {
            if let type = resource["type"] as? String, let id = resource["id"] as? String {
                index["\(type)/\(id)"] = resource
            }
        }
        self.index = index

        let links = json["links"] as? Object
        let meta = links?["meta"] as? Object
        nextCursor = (meta?["nextCursor"] as? String) ?? Self.cursor(fromNext: links?["next"] as? String)
    }

    private static func cursor(fromNext next: String?) -> String? {
        guard let next, let components = URLComponents(string: next) else { return nil }
        return components.queryItems?.first { $0.name == "page[cursor]" }?.value
    }

    /// Turns a linkage such as `{"id": "1", "type": "tracks"}` into the full resource.
    func resolve(_ linkage: Object) -> Object? {
        if linkage["attributes"] != nil { return linkage }
        guard let type = linkage["type"] as? String, let id = linkage["id"] as? String else { return nil }
        return index["\(type)/\(id)"]
    }

    static func linkages(_ object: Object, _ name: String) -> [Object] {
        let relationships = object["relationships"] as? Object
        let related = relationships?[name] as? Object
        // A to-one relationship, such as an artist's biography, has one
        // object as its data instead of a list.
        if let list = related?["data"] as? [Object] { return list }
        if let one = related?["data"] as? Object { return [one] }
        return []
    }

    /// The related resources of one relationship, in Tidal's order.
    func related(_ object: Object, _ name: String) -> [Object] {
        Self.linkages(object, name).compactMap(resolve)
    }

    /// The primary data resolved to full resources, with each linkage's meta.
    func primaryResources(ofType type: String) -> [(resource: Object, meta: Object?)] {
        primary.compactMap { linkage in
            guard linkage["type"] as? String == type, let resource = resolve(linkage) else { return nil }
            return (resource: resource, meta: linkage["meta"] as? Object)
        }
    }

    // MARK: - Models

    /// The still image of a relationship such as coverArt. An album with a
    /// video cover has a second artwork with mediaType VIDEO, which is skipped.
    func artwork(of object: Object, _ name: String) -> Artwork? {
        artwork(of: object, name, mediaType: "IMAGE")
    }

    /// The moving cover of an album, as mp4 files in several sizes.
    func videoArtwork(of object: Object, _ name: String) -> Artwork? {
        artwork(of: object, name, mediaType: "VIDEO")
    }

    private func artwork(of object: Object, _ name: String, mediaType: String) -> Artwork? {
        let candidates = related(object, name)
        let matching = candidates.first { ($0["attributes"] as? Object)?["mediaType"] as? String == mediaType }
        // Artworks without a mediaType are images.
        let chosen = matching ?? (mediaType == "IMAGE"
            ? candidates.first { ($0["attributes"] as? Object)?["mediaType"] == nil }
            : nil)
        guard let artwork = chosen,
              let files = (artwork["attributes"] as? Object)?["files"] as? [Object]
        else { return nil }
        let images: [ImageFile] = files.compactMap { file in
            guard let href = file["href"] as? String, let url = URL(string: href) else { return nil }
            let width = ((file["meta"] as? Object)?["width"] as? Int) ?? 0
            return ImageFile(width: width, url: url)
        }
        return images.isEmpty ? nil : Artwork(files: images)
    }

    func artistRefs(of object: Object) -> [ArtistRef] {
        related(object, "artists").compactMap { artist in
            guard let id = artist["id"] as? String,
                  let name = (artist["attributes"] as? Object)?["name"] as? String
            else { return nil }
            return ArtistRef(id: id, name: name)
        }
    }

    /// Builds a track. `album` fills in the album when the response doesn't
    /// include it, as in an album's own track list.
    func track(_ resource: Object, meta: Object? = nil, album fallbackAlbum: AlbumRef? = nil) -> Track? {
        guard resource["type"] as? String == "tracks",
              let id = resource["id"] as? String,
              let attributes = resource["attributes"] as? Object,
              let title = attributes["title"] as? String
        else { return nil }

        var album = fallbackAlbum
        if let albumResource = related(resource, "albums").first,
           let albumID = albumResource["id"] as? String,
           let albumTitle = (albumResource["attributes"] as? Object)?["title"] as? String {
            album = AlbumRef(id: albumID, title: albumTitle, cover: artwork(of: albumResource, "coverArt") ?? fallbackAlbum?.cover)
        }
        let availability = attributes["availability"] as? [String]

        return Track(
            id: id,
            title: title,
            version: attributes["version"] as? String,
            artists: artistRefs(of: resource),
            album: album,
            duration: TidalAPI.parseISODuration(attributes["duration"] as? String),
            isrc: attributes["isrc"] as? String,
            explicit: (attributes["explicit"] as? Bool) ?? false,
            mediaTags: (attributes["mediaTags"] as? [String]) ?? [],
            isStreamable: availability.map { $0.contains("STREAM") } ?? true,
            trackNumber: meta?["trackNumber"] as? Int,
            volumeNumber: meta?["volumeNumber"] as? Int
        )
    }

    func album(_ resource: Object) -> Album? {
        guard resource["type"] as? String == "albums",
              let id = resource["id"] as? String,
              let attributes = resource["attributes"] as? Object,
              let title = attributes["title"] as? String
        else { return nil }
        return Album(
            id: id,
            title: title,
            artists: artistRefs(of: resource),
            cover: artwork(of: resource, "coverArt"),
            releaseDate: attributes["releaseDate"] as? String,
            // `numberOfItems` counts videos too.
            numberOfItems: (attributes["numberOfTrackItems"] as? Int) ?? (attributes["numberOfItems"] as? Int) ?? 0,
            duration: TidalAPI.parseISODuration(attributes["duration"] as? String),
            albumType: (attributes["albumType"] as? String) ?? (attributes["type"] as? String),
            mediaTags: (attributes["mediaTags"] as? [String]) ?? [],
            explicit: (attributes["explicit"] as? Bool) ?? false,
            copyright: ((attributes["copyright"] as? Object)?["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    func artist(_ resource: Object) -> Artist? {
        guard resource["type"] as? String == "artists",
              let id = resource["id"] as? String,
              let name = (resource["attributes"] as? Object)?["name"] as? String
        else { return nil }
        return Artist(id: id, name: name, picture: artwork(of: resource, "profileArt"))
    }

    func playlist(_ resource: Object) -> Playlist? {
        guard resource["type"] as? String == "playlists",
              let id = resource["id"] as? String,
              let attributes = resource["attributes"] as? Object,
              let name = attributes["name"] as? String
        else { return nil }
        let description = (attributes["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Playlist(
            id: id,
            name: name,
            description: description,
            cover: artwork(of: resource, "coverArt"),
            // `numberOfItems` counts videos too.
            numberOfItems: (attributes["numberOfTrackItems"] as? Int) ?? (attributes["numberOfItems"] as? Int) ?? 0,
            duration: TidalAPI.parseISODuration(attributes["duration"] as? String),
            playlistType: attributes["playlistType"] as? String,
            lastModifiedAt: attributes["lastModifiedAt"] as? String,
            accessType: attributes["accessType"] as? String
        )
    }

    /// A track, album, artist or playlist, for lists that mix them.
    func browseItem(_ resource: Object) -> BrowseItem? {
        switch resource["type"] as? String {
        case "tracks": track(resource).map(BrowseItem.track)
        case "albums": album(resource).map(BrowseItem.album)
        case "artists": artist(resource).map(BrowseItem.artist)
        case "playlists": playlist(resource).map(BrowseItem.playlist)
        default: nil
        }
    }
}
