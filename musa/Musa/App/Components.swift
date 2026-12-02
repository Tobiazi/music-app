import Observation
import SwiftUI

// MARK: - Formatting

/// "3:05" or "1:02:03".
func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let total = Int(seconds)
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let rest = total % 60
    if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, rest) }
    return String(format: "%d:%02d", minutes, rest)
}

/// "1 h 24 min" or "34 min".
func formatTotal(_ seconds: Double) -> String {
    let minutes = Int((seconds / 60).rounded())
    if minutes >= 60 { return "\(minutes / 60) h \(minutes % 60) min" }
    return "\(minutes) min"
}

// MARK: - Artwork

struct ArtworkView: View {
    let url: URL?
    /// A fixed side length. Nil fills the available width as a square.
    var size: CGFloat?
    var circle = false

    var body: some View {
        let image = AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: circle ? "music.mic" : "music.note")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        Group {
            if let size {
                image.frame(width: size, height: size)
            } else {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { image }
            }
        }
        .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: (size ?? 200) > 100 ? 12 : 6)))
    }
}

// MARK: - Rows

struct TrackRow: View {
    let track: Track
    let context: PlayContext
    /// Shows this number instead of the artwork, as in an album.
    var number: Int?
    let action: () -> Void

    @Environment(MusaPlayer.self) private var player

    var body: some View {
        let isCurrent = player.current?.track.id == track.id
        Button(action: action) {
            HStack(spacing: 12) {
                if let number {
                    Text("\(number)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 24)
                } else {
                    ArtworkView(url: track.coverURL(width: 160), size: 44)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(track.displayTitle)
                            .lineLimit(1)
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                        if track.explicit { ExplicitBadge() }
                    }
                    Text(track.artistNames)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(formatTime(track.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!track.isStreamable)
        .opacity(track.isStreamable ? 1 : 0.4)
        .contextMenu { TrackMenuItems(track: track, context: context) }
    }
}

struct ExplicitBadge: View {
    var body: some View {
        Text("E")
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 3)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(.secondary, lineWidth: 1))
            .accessibilityLabel("Explicit")
    }
}

/// Queue and navigation actions for a track.
struct TrackMenuItems: View {
    let track: Track
    let context: PlayContext

    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        Button {
            player.playNext([track], context: context)
        } label: {
            Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            player.addToQueue([track], context: context)
        } label: {
            Label("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        if let album = track.album {
            Button {
                navigation.open(.album(album))
            } label: {
                Label("Go to album", systemImage: "square.stack")
            }
        }
        ForEach(track.artists) { artist in
            Button {
                navigation.open(.artist(artist))
            } label: {
                Label("Go to \(artist.name)", systemImage: "music.mic")
            }
        }
    }
}

struct AlbumRow: View {
    let album: Album
    var showsArtist = true

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: album.cover?.url(width: 160), size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if showsArtist, !album.artistNames.isEmpty { parts.append(album.artistNames) }
        if let type = album.albumType, type != "ALBUM" { parts.append(type.capitalized) }
        if let year = album.year { parts.append(year) }
        return parts.joined(separator: " · ")
    }
}

struct ArtistRow: View {
    let artist: Artist

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: artist.picture?.url(width: 160), size: 48, circle: true)
            Text(artist.name).lineLimit(1)
        }
    }
}

struct PlaylistRow: View {
    let playlist: Playlist

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: playlist.cover?.url(width: 160), size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).lineLimit(2)
                Text("\(playlist.numberOfItems) tracks")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Play and Shuffle buttons side by side.
struct PlayButtons: View {
    var isDisabled = false
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            Button(action: shuffle) {
                Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(isDisabled)
    }
}

/// A loading spinner, an error with a retry button, or nothing.
struct LoadStateRow: View {
    let isLoading: Bool
    let error: String?
    let retry: () -> Void

    var body: some View {
        if let error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).foregroundStyle(.red).font(.footnote).textSelection(.enabled)
                Button("Try again", action: retry)
            }
        } else if isLoading {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        }
    }
}

// MARK: - Paged loading

/// Loads a paged list one page at a time.
@MainActor
@Observable
final class PagedLoader<Item> {
    typealias Fetch = (TidalCatalog, String?) async throws -> Page<Item>

    private(set) var items: [Item] = []
    private(set) var isLoading = false
    private(set) var isComplete = false
    private(set) var error: String?

    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private let fetch: Fetch

    init(fetch: @escaping Fetch) {
        self.fetch = fetch
    }

    /// Loads the first page unless items are already there.
    func loadFirst(_ catalog: TidalCatalog) async {
        guard items.isEmpty, !isComplete else { return }
        await loadMore(catalog)
    }

    func reload(_ catalog: TidalCatalog) async {
        guard !isLoading else { return }
        cursor = nil
        isComplete = false
        error = nil
        isLoading = true
        do {
            let page = try await fetch(catalog, nil)
            items = page.items
            cursor = page.nextCursor
            isComplete = page.nextCursor == nil
        } catch {
            if !Self.isCancellation(error) { self.error = error.localizedDescription }
        }
        isLoading = false
    }

    func loadMore(_ catalog: TidalCatalog) async {
        guard !isLoading, !isComplete else { return }
        isLoading = true
        do {
            let page = try await fetch(catalog, cursor)
            items += page.items
            cursor = page.nextCursor
            isComplete = page.nextCursor == nil
            error = nil
        } catch {
            if !Self.isCancellation(error) { self.error = error.localizedDescription }
        }
        isLoading = false
    }

    /// Loads every page, up to `maxPages`, for example before playing the whole list.
    func loadAll(_ catalog: TidalCatalog, maxPages: Int = 100) async {
        var pages = 0
        while !isComplete, pages < maxPages, error == nil, !Task.isCancelled {
            if isLoading {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            await loadMore(catalog)
            pages += 1
        }
    }

    /// Call from a row's onAppear: loads the next page when the last rows show.
    func loadMoreIfNeeded(at index: Int, _ catalog: TidalCatalog) {
        guard index >= items.count - 3, !isComplete, !isLoading, error == nil else { return }
        Task { await loadMore(catalog) }
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
