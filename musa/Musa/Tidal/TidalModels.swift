import Foundation

struct ImageFile: Hashable, Codable {
    let width: Int
    let url: URL
}

/// An image that Tidal offers in several sizes.
struct Artwork: Hashable, Codable {
    let files: [ImageFile]

    /// The smallest file at least as wide as asked, or the largest file.
    func url(width: Int) -> URL? {
        let sorted = files.sorted { $0.width < $1.width }
        return (sorted.first { $0.width >= width } ?? sorted.last)?.url
    }
}

struct ArtistRef: Hashable, Codable, Identifiable {
    let id: String
    let name: String
}

struct AlbumRef: Hashable, Codable, Identifiable {
    let id: String
    let title: String
    let cover: Artwork?
}

struct Track: Hashable, Codable, Identifiable {
    let id: String
    let title: String
    let version: String?
    /// Artists in credit order. The first one decides the reporting setting.
    let artists: [ArtistRef]
    let album: AlbumRef?
    let duration: Double
    let isrc: String?
    let explicit: Bool
    let mediaTags: [String]
    let isStreamable: Bool
    let trackNumber: Int?
    let volumeNumber: Int?

    var displayTitle: String {
        guard let version, !version.isEmpty else { return title }
        return "\(title) (\(version))"
    }

    var artistNames: String { artists.map(\.name).joined(separator: ", ") }

    func coverURL(width: Int) -> URL? { album?.cover?.url(width: width) }
}

struct Album: Hashable, Codable, Identifiable {
    let id: String
    let title: String
    let artists: [ArtistRef]
    let cover: Artwork?
    let releaseDate: String?
    let numberOfItems: Int
    let duration: Double
    let albumType: String?
    let mediaTags: [String]
    let explicit: Bool

    var year: String? { releaseDate.map { String($0.prefix(4)) } }
    var artistNames: String { artists.map(\.name).joined(separator: ", ") }
    var ref: AlbumRef { AlbumRef(id: id, title: title, cover: cover) }
}

struct Artist: Hashable, Codable, Identifiable {
    let id: String
    let name: String
    let picture: Artwork?

    var ref: ArtistRef { ArtistRef(id: id, name: name) }
}

struct Playlist: Hashable, Codable, Identifiable {
    let id: String
    let name: String
    let description: String?
    let cover: Artwork?
    let numberOfItems: Int
    let duration: Double
    let playlistType: String?
}

/// One page of a paged list. `nextCursor` is nil on the last page.
struct Page<Item> {
    var items: [Item]
    var nextCursor: String?
}

struct SearchResults {
    var tracks: [Track] = []
    var albums: [Album] = []
    var artists: [Artist] = []
    var playlists: [Playlist] = []

    var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty }
}

/// Where playback started from. Phase 4 logs this with every play.
struct PlayContext: Hashable, Codable {
    enum Kind: String, Codable {
        case album, playlist, artist, search, favorites, queue
    }

    let kind: Kind
    let id: String?
    let name: String?
    /// The album or playlist cover, for the Home grid of recently played.
    var cover: Artwork? = nil

    static let search = PlayContext(kind: .search, id: nil, name: "Search")
    static let favorites = PlayContext(kind: .favorites, id: nil, name: "Favorite tracks")
    static let queue = PlayContext(kind: .queue, id: nil, name: "Queue")
}
