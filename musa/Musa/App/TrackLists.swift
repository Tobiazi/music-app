import Foundation

// Finding, sorting and keeping the rows of a track list.

/// "1 track" or "12 tracks".
func trackCount(_ count: Int) -> String { "\(count) \(count == 1 ? "track" : "tracks")" }

/// Text to find in a list, prepared once for all its rows. Case, accents and
/// the kind of apostrophe don't matter.
struct ListQuery: Equatable {
    private let text: String

    init(_ typed: String) {
        text = Self.plain(typed.trimmingCharacters(in: .whitespaces))
    }

    var isEmpty: Bool { text.isEmpty }

    /// True when `value` contains the text.
    func isIn(_ value: String) -> Bool { Self.plain(value).localizedStandardContains(text) }

    /// True when the title, an artist or the album contains the text.
    func matches(_ track: Track) -> Bool {
        isEmpty || isIn(track.displayTitle) || isIn(track.artistNames) || (track.album.map { isIn($0.title) } ?? false)
    }

    func matches(_ album: Album) -> Bool {
        isEmpty || isIn(album.title) || isIn(album.artistNames)
    }

    /// True when the name of an artist or a playlist contains the text.
    func matches(name: String) -> Bool { isEmpty || isIn(name) }

    private static func plain(_ value: String) -> String {
        // The curly apostrophe is the bytes E2 80 99, so most texts have
        // nothing to replace.
        value.utf8.contains(0xE2) ? value.replacingOccurrences(of: "\u{2019}", with: "'") : value
    }
}

extension Track {
    /// True when the title, an artist or the album contains the text. For
    /// many tracks, make one ListQuery and use that.
    func matches(_ query: String) -> Bool { ListQuery(query).matches(self) }
}

extension Album {
    func matches(_ query: String) -> Bool { ListQuery(query).matches(self) }

    /// "Album", "Single" or "EP".
    var typeName: String? { albumType.map { $0 == "EP" ? $0 : $0.capitalized } }
}

/// The order of a playlist's tracks on its page. Sorting happens on the
/// phone, since Tidal sorts only the user's collections.
enum TrackOrder: String, CaseIterable, Identifiable {
    case original, title, artist, album, duration

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Playlist order"
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .duration: "Length"
        }
    }

    /// Sorts rows that keep their place in the original list.
    func sorted(_ rows: [(index: Int, track: Track)]) -> [(index: Int, track: Track)] {
        switch self {
        case .original: rows
        case .title: Self.sorted(rows) { $0.displayTitle }
        case .artist: Self.sorted(rows) { $0.artistNames }
        case .album: Self.sorted(rows) { $0.album?.title ?? "" }
        case .duration: rows.sorted { $0.track.duration < $1.track.duration }
        }
    }

    /// By a text, without its case and accents. Each text is prepared once,
    /// not again for each comparison.
    private static func sorted(
        _ rows: [(index: Int, track: Track)], by text: (Track) -> String
    ) -> [(index: Int, track: Track)] {
        let keys = rows.map { text($0.track).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        return rows.indices.sorted { keys[$0] < keys[$1] }.map { rows[$0] }
    }
}

/// Keeps a page's rows from one redraw to the next. They are searched and
/// sorted again only when the list or what is asked of it has changed.
@MainActor
final class RowCache {
    private var tracks: [Track] = []
    private var query = ListQuery("")
    private var order = TrackOrder.original
    private var liked: Set<String>?
    private var rows: [(index: Int, track: Track)] = []

    /// The rows to show of `tracks`, each with its place in it. `liked`
    /// leaves out every other track.
    func rows(
        of tracks: [Track], query typed: String, order: TrackOrder = .original, liked: Set<String>? = nil
    ) -> [(index: Int, track: Track)] {
        let query = ListQuery(typed)
        // Comparing a list with itself takes no time.
        if tracks == self.tracks, query == self.query, order == self.order, liked == self.liked { return rows }
        (self.tracks, self.query, self.order, self.liked) = (tracks, query, order, liked)
        rows = tracks.enumerated().compactMap { index, track in
            guard liked?.contains(track.id) ?? true, query.matches(track) else { return nil }
            return (index: index, track: track)
        }
        rows = order.sorted(rows)
        return rows
    }
}
