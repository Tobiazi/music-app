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
        var fitting: ImageFile?
        var widest: ImageFile?
        for file in files {
            if file.width >= width, file.width < fitting?.width ?? .max { fitting = file }
            if file.width >= widest?.width ?? .min { widest = file }
        }
        return (fitting ?? widest)?.url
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
    /// The copyright line, such as "(P) 2013 Daft Life Limited".
    var copyright: String? = nil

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
    /// PUBLIC, UNLISTED or PRIVATE.
    var accessType: String? = nil

    var isPublic: Bool { accessType == "PUBLIC" }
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
        /// Tracks that Autoplay added after the queue ran out.
        case radio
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

/// One person's part in a track, such as "Producer" or "Lyricist".
struct Credit: Identifiable, Hashable {
    let id: String
    let name: String
    let role: String
    /// The artist page, when Tidal links the person to one.
    let artist: ArtistRef?
}

/// What an artist page shows under the releases.
struct ArtistExtras: Codable {
    /// The biography as plain text, or nil when Tidal has none.
    var biography: String?
    var similarArtists: [Artist] = []
}

/// One item in a Browse section.
enum BrowseItem: Codable, Hashable, Identifiable {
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

    var track: Track? {
        if case let .track(track) = self { return track }
        return nil
    }
}

/// A section of Tidal's "For you" or "Staff picks" page, such as
/// "Playlists we love". `nextCursor` loads the rest on its own page.
struct BrowseModule: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    /// GRID for covers, LIST for track rows, COMPACT for small tiles.
    let layout: String
    var items: [BrowseItem]
    var nextCursor: String?

    var showsAsList: Bool { layout == "LIST" }
}

/// A Browse section's page, without its items, for navigation.
struct BrowseModuleRef: Hashable {
    let id: String
    let title: String
    let layout: String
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
    let lrc: String?
    let text: String?
    let provider: String?

    var isSynced: Bool { !lines.isEmpty }

    init(lrc: String?, text: String?, provider: String?) {
        self.lrc = lrc
        self.text = text
        self.provider = provider
        lines = Lyrics.parse(lrc ?? "")
    }

    /// Reads LRC lines such as "[01:02.35] text". A line with several times,
    /// such as "[00:10.00][00:50.00] text", is shown at each of them. Lines
    /// without a time are skipped. Ids are positions in the sorted result.
    static func parse(_ lrc: String) -> [Line] {
        var found: [(time: Double, text: String)] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let parts = rest[rest.index(after: rest.startIndex)..<close].split(separator: ":")
                // Also leaves out "nan" and "inf", which Double reads.
                guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]),
                      abs(minutes) < 100_000, abs(seconds) < 100_000 else { break }
                times.append(minutes * 60 + seconds)
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for time in times { found.append((time, text)) }
        }
        // Sorted by time, keeping file order for lines with the same time.
        let sorted = found.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
        return sorted.enumerated().map { Line(id: $0.offset, time: $0.element.element.time, text: $0.element.element.text) }
    }

    /// The index of the line that is current at the given time.
    func lineIndex(at time: Double) -> Int? {
        // The player's clock counts in 600ths of a second, so a seek to a
        // line can land just before it.
        let time = time + 0.002
        guard let first = lines.first, time >= first.time else { return nil }
        var low = 0, high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].time <= time { low = mid } else { high = mid - 1 }
        }
        return low
    }
}

/// The logged-in user's profile, from v2 users/me.
struct TidalAccount {
    var username: String?
    var firstName: String?
    var lastName: String?
    var email: String?
    var emailVerified: Bool?
    var country: String?
    var subscription: TidalSubscription?

    /// "First Last", the first name alone, or the username.
    var name: String? {
        let full = [firstName, lastName].compactMap { $0 }.joined(separator: " ")
        return full.isEmpty ? username : full
    }

    /// Up to two letters for the avatar.
    var initials: String {
        let parts = [firstName, lastName].compactMap { $0?.first }
        let letters = parts.isEmpty ? (username?.first).map { [$0] } ?? [] : parts
        return String(letters).uppercased()
    }
}

/// The plan from v1 users/{id}/subscription.
struct TidalSubscription {
    var type: String?
    var status: String?
    var startDate: Date?
    var validUntil: Date?
    var highestSoundQuality: String?
    var paymentType: String?

    /// Tidal's codes such as "HI_RES_LOSSLESS" as "Hi res lossless".
    static func readable(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        let words = code.replacingOccurrences(of: "_", with: " ").lowercased()
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// v1 dates look like "2026-12-10T08:00:00.000+0000".
    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        for formatter in v1DateFormatters {
            if let date = formatter.date(from: text) { return date }
        }
        return try? Date(text, strategy: .iso8601)
    }

    /// Made once: a formatter is slow to make, and lists parse many dates.
    nonisolated(unsafe) private static let v1DateFormatters = ["yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ssZ"].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }
}

/// What Tidal knows about a track beyond Musa's track lists, for musa-stats.
/// Encodes as a musa-stats track snapshot (see musa-stats/API.md).
struct TrackDetails: Codable, Hashable {
    enum Status: String, Codable {
        /// Tidal gave at least one genre, for the track or its album.
        case complete
        /// Tidal has the track but no genre for it or its album.
        case noGenres = "no_genres"
        /// Tidal didn't return the track.
        case notFound = "not_found"
    }

    struct AlbumPart: Codable, Hashable {
        let id: String
        var releaseDate: String?
    }

    let id: String
    var status: Status
    var genres: [String] = []
    var toneTags: [String] = []
    var bpm: Double?
    var key: String?
    var keyScale: String?
    var popularity: Double?
    var album: AlbumPart?

    enum CodingKeys: String, CodingKey {
        case id, genres, toneTags, bpm, key, keyScale, popularity, album
        case status = "detailsStatus"
    }

    /// "116 BPM", or nil when Tidal has no tempo.
    var tempoText: String? {
        guard let bpm, bpm > 0 else { return nil }
        return "\(Int(bpm.rounded())) BPM"
    }

    /// "F♯ minor" from Tidal's "FSharp" and "MINOR", or nil without a key.
    var keyName: String? {
        guard var name = key, !name.isEmpty, name != "UNKNOWN" else { return nil }
        name = name.replacingOccurrences(of: "Sharp", with: "♯").replacingOccurrences(of: "Flat", with: "♭")
        if name.count == 2, let last = name.last, last == "b" || last == "#" {
            name = String(name.prefix(1)) + (last == "b" ? "♭" : "♯")
        }
        guard let scale = keyScale, !scale.isEmpty, scale != "UNKNOWN" else { return name }
        return "\(name) \(scale.lowercased().replacingOccurrences(of: "_", with: " "))"
    }
}

/// A music video on Tidal.
struct MusicVideo: Hashable, Codable, Sendable {
    let id: String
    let title: String
    let duration: Double

    /// The title without "(feat. ...)" and punctuation, for matching a track.
    static func normalized(_ title: String) -> String {
        var text = title.lowercased()
        for opener in ["(feat", "[feat", "(with ", "(ft.", " feat.", " ft."] {
            if let range = text.range(of: opener) { text = String(text[..<range.lowerBound]) }
        }
        return text.filter { $0.isLetter || $0.isNumber }
    }
}
