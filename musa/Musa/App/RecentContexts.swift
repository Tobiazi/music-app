import Foundation
import Observation

/// An album or playlist that playback started from, for the Home grid.
struct RecentItem: Codable, Hashable, Identifiable {
    enum Kind: String, Codable {
        case album, playlist
    }

    let kind: Kind
    let itemID: String
    let name: String
    let cover: Artwork?
    let playedAt: Date

    var id: String { "\(kind.rawValue)/\(itemID)" }

    var route: Route {
        switch kind {
        case .album:
            .album(AlbumRef(id: itemID, title: name, cover: cover))
        case .playlist:
            .playlist(Playlist(
                id: itemID, name: name, description: nil, cover: cover,
                numberOfItems: 0, duration: 0, playlistType: nil
            ))
        }
    }
}

/// The albums and playlists played most recently, newest first. Stored in
/// UserDefaults and fed by the player's events.
@MainActor
@Observable
final class RecentContexts {
    private(set) var items: [RecentItem] = []

    @ObservationIgnored private var listenTask: Task<Void, Never>?
    private static let key = "home.recentContexts"
    private static let limit = 24

    init(events: PlaybackEventHub) {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode([RecentItem].self, from: data) {
            items = stored
        }
        let stream = events.stream()
        listenTask = Task { [weak self] in
            for await event in stream {
                guard case let .started(start) = event else { continue }
                self?.record(start)
            }
        }
    }

    private func record(_ start: PlaybackStart) {
        let context = start.context
        guard let id = context.id else { return }
        let item: RecentItem
        switch context.kind {
        case .album:
            let cover = context.cover ?? (start.track.album?.id == id ? start.track.album?.cover : nil)
            item = RecentItem(kind: .album, itemID: id, name: context.name ?? start.track.album?.title ?? "Album", cover: cover, playedAt: start.startedAt)
        case .playlist:
            item = RecentItem(kind: .playlist, itemID: id, name: context.name ?? "Playlist", cover: context.cover, playedAt: start.startedAt)
        default:
            return
        }
        // Keep a known cover when this play didn't carry one.
        let previous = items.first { $0.id == item.id }
        let merged = item.cover == nil && previous?.cover != nil
            ? RecentItem(kind: item.kind, itemID: item.itemID, name: item.name, cover: previous?.cover, playedAt: item.playedAt)
            : item
        items.removeAll { $0.id == merged.id }
        items.insert(merged, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
