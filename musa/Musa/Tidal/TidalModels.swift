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
    /// Changes whenever the playlist's tracks change. The track cache uses it.
    var lastModifiedAt: String? = nil
}

/// One page of a paged list. `nextCursor` is nil on the last page.
struct Page<Item> {
    var items: [Item]
    var nextCursor: String?
}

/// One result in Tidal's mixed top hits.
enum SearchHit: Identifiable, Hashable {
    case track(Track)
    case album(Album)
    case artist(Artist)
    case playlist(Playlist)

    var id: String {
        switch self {
        case let .track(track): "track-\(track.id)"
        case let .album(album): "album-\(album.id)"
        case let .artist(artist): "artist-\(artist.id)"
        case let .playlist(playlist): "playlist-\(playlist.id)"
        }
    }
}

struct SearchResults {
    /// All kinds mixed, most relevant first, as Tidal ranks them.
    var topHits: [SearchHit] = []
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

/// A track in a playlist. `itemID` identifies this entry, so the same track
/// can be in a playlist twice.
struct PlaylistItem: Identifiable, Hashable {
    let itemID: String
    let track: Track

    var id: String { itemID }
}

/// Lyrics from Tidal. `lines` is empty when only unsynced text exists.
struct Lyrics {
    struct Line: Identifiable, Hashable {
        let id: Int
        let time: Double
        let text: String
    }

    let lines: [Line]
    let text: String?
    let provider: String?

    var isSynced: Bool { !lines.isEmpty }

    init(lrc: String?, text: String?, provider: String?) {
        self.text = text
        self.provider = provider
        lines = Lyrics.parse(lrc ?? "")
    }

    /// Reads LRC lines such as "[01:02.35] text". Lines without a time are skipped.
    static func parse(_ lrc: String) -> [Line] {
        var lines: [Line] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let stamp = line[line.index(after: line.startIndex)..<close]
            let parts = stamp.split(separator: ":")
            guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { continue }
            let text = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            lines.append(Line(id: lines.count, time: minutes * 60 + seconds, text: text))
        }
        return lines.sorted { $0.time < $1.time }
    }

    /// The index of the line that is current at the given time.
    func lineIndex(at time: Double) -> Int? {
        guard let first = lines.first, time >= first.time else { return nil }
        var low = 0, high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].time <= time { low = mid } else { high = mid - 1 }
        }
        return low
    }
}
