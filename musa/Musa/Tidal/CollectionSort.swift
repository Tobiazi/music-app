import Foundation

/// A sort order of one of the user's collections. The raw value is Tidal's
/// `sort` parameter; a leading "-" sorts descending.
protocol CollectionSort: RawRepresentable, CaseIterable, Identifiable, Hashable where RawValue == String, AllCases: RandomAccessCollection {
    var title: String { get }
}

extension CollectionSort {
    var id: String { rawValue }
}

enum TrackSort: String, CollectionSort {
    case recent = "-addedAt"
    case title
    case artist = "artists.name"
    case album = "albums.title"
    case duration

    var title: String {
        switch self {
        case .recent: "Recently added"
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .duration: "Length"
        }
    }
}

enum AlbumSort: String, CollectionSort {
    case recent = "-addedAt"
    case title
    case artist = "artists.name"
    case releaseDate = "-releaseDate"

    var title: String {
        switch self {
        case .recent: "Recently added"
        case .title: "Title"
        case .artist: "Artist"
        case .releaseDate: "Release date"
        }
    }
}

enum ArtistSort: String, CollectionSort {
    case recent = "-addedAt"
    case name

    var title: String {
        switch self {
        case .recent: "Recently added"
        case .name: "Name"
        }
    }
}

enum PlaylistSort: String, CollectionSort {
    case recent = "-addedAt"
    case updated = "-lastModifiedAt"
    case name

    var title: String {
        switch self {
        case .recent: "Recently added"
        case .updated: "Recently updated"
        case .name: "Name"
        }
    }
}
