import Observation
import SwiftUI
import UIKit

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
    /// A smaller copy of the cover, shown until the cover is there.
    var standIn: URL? = nil

    @Environment(\.coverCorners) private var corners

    var body: some View {
        let image = RemoteImage(url: url, standIn: standIn) {
            Rectangle()
                .fill(.quaternary)
                .overlay {
                    Image(systemName: circle ? "music.mic" : "music.note")
                        .foregroundStyle(.secondary)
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
        .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: corners.radius(size: size))))
    }
}

// MARK: - Rows

struct TrackRow: View {
    let track: Track
    let context: PlayContext
    /// Album pages leave the cover out, since every track shares it.
    var showsArtwork = true
    /// Set on the pages of the user's own playlists.
    var removeFromPlaylist: (() -> Void)?
    /// The row's place in its page's list, for picking several tracks.
    var selectionKey: Int?
    let action: () -> Void

    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @Environment(NetworkMonitor.self) private var network
    @Environment(DownloadStore.self) private var downloads
    @Environment(TrackSelection.self) private var selection: TrackSelection?
    @Environment(\.trackRowSize) private var rowSize
    @State private var swipeOffset: CGFloat = 0
    @State private var queuedCount = 0
    /// When the last swipe ended. A tap right after it is the end of the swipe, not a tap.
    @State private var swipeEndedAt: Date = .distantPast

    /// How far a row slides right before letting go adds it to the queue.
    private let queueThreshold: CGFloat = 72

    /// True while the page's tracks are being picked.
    private var isPicking: Bool { selectionKey != nil && (selection?.isActive ?? false) }

    /// Without a connection only downloaded tracks play.
    private var isOffline: Bool {
        guard network.kind == .offline else { return false }
        if case .downloaded = downloads.status(of: track.id) { return false }
        return true
    }

    var body: some View {
        let isCurrent = player.current?.track.id == track.id
        let isPicked = selectionKey.map { selection?.isSelected($0) ?? false } ?? false
        HStack(spacing: 8) {
            Button {
                if isPicking, let selectionKey {
                    selection?.toggle(selectionKey, track)
                    return
                }
                guard Date().timeIntervalSince(swipeEndedAt) > 0.4 else { return }
                if isOffline {
                    navigation.showToast("You're offline, and this track isn't downloaded.")
                    return
                }
                action()
            } label: {
                HStack(spacing: 12) {
                    if isPicking {
                        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                            .contentTransition(.symbolEffect(.replace))
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    if showsArtwork {
                        ArtworkView(url: track.coverURL(width: 160), size: rowSize.coverSize)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if isCurrent {
                                Image(systemName: "waveform")
                                    .font(.caption.bold())
                                    .foregroundStyle(.tint)
                                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                            }
                            Text(track.displayTitle)
                                .lineLimit(1)
                                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        }
                        HStack(spacing: 5) {
                            DownloadMark(trackID: track.id)
                            if track.explicit { ExplicitBadge() }
                            Text(track.artistNames)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!track.isStreamable && !isPicking)

            if !isPicking {
                Menu {
                    TrackMenuItems(track: track, context: context, removeFromPlaylist: removeFromPlaylist, selectionKey: selectionKey)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("More for \(track.title)")
            }
        }
        .padding(.vertical, rowSize.verticalPadding)
        .animation(.snappy, value: isPicking)
        .offset(x: swipeOffset)
        .background(alignment: .leading) {
            if swipeOffset > 0 {
                Image(systemName: "text.line.last.and.arrowtriangle.forward")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(swipeOffset >= queueThreshold ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .scaleEffect(swipeOffset >= queueThreshold ? 1.15 : 0.9)
                    .animation(.spring(response: 0.2), value: swipeOffset >= queueThreshold)
                    .padding(.leading, 4)
            }
        }
        .opacity(track.isStreamable && !isOffline ? 1 : 0.4)
        .contextMenu {
            if !isPicking {
                TrackMenuItems(track: track, context: context, removeFromPlaylist: removeFromPlaylist, selectionKey: selectionKey)
            }
        } preview: {
            TrackPreview(track: track)
        }
        // Swipe right to add to the queue, as in other music apps. A UIKit pan
        // that only starts on a mostly rightward drag, so vertical swipes go
        // straight to the scroll view, and starting it cancels the row's tap.
        .gesture(RightSwipeGesture { translation in
            guard track.isStreamable, !isPicking else { return }
            swipeOffset = min(max(translation, 0), 110)
        } onEnded: { _ in
            if swipeOffset >= queueThreshold, isOffline {
                navigation.showToast("You're offline, and this track isn't downloaded.")
            } else if swipeOffset >= queueThreshold {
                player.addToQueue([track], context: context)
                queuedCount += 1
                navigation.showToast("Added \(track.title) to the queue")
            }
            swipeEndedAt = Date()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { swipeOffset = 0 }
        })
        .sensoryFeedback(.success, trigger: queuedCount)
    }
}

/// The card a long press on a track lifts up. The row itself has no
/// background, so lifting it looked like loose text.
private struct TrackPreview: View {
    let track: Track

    @Environment(\.musaPalette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(url: track.coverURL(width: 320), size: 72)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.displayTitle)
                    .font(.headline)
                    .lineLimit(2)
                Text(track.artistNames)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let album = track.album {
                    Text(album.title)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(width: 320)
        .background(palette?.card(scheme) ?? Color(.secondarySystemBackground))
    }
}

/// A pan that begins only when the finger moves right more than up or down,
/// and not from the screen's left edge, which belongs to the back swipe.
struct RightSwipeGesture: UIGestureRecognizerRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed: onChanged(translation)
        case .ended, .cancelled, .failed: onEnded(translation)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            let start = pan.location(in: nil)
            return start.x > 28 && velocity.x > 0 && abs(velocity.x) > abs(velocity.y) * 1.5
        }
    }
}

/// A small arrow for a downloaded track, or a ring while it downloads.
struct DownloadMark: View {
    let trackID: String
    @Environment(DownloadStore.self) private var downloads

    var body: some View {
        switch downloads.status(of: trackID) {
        case .downloaded:
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(.tint)
                .accessibilityLabel("Downloaded")
        case let .downloading(fraction):
            ProgressRing(fraction: fraction)
                .frame(width: 12, height: 12)
                .accessibilityLabel("Downloading")
        case .queued:
            ProgressRing(fraction: 0)
                .frame(width: 12, height: 12)
                .accessibilityLabel("Waiting to download")
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityLabel("Download failed")
        case .none:
            EmptyView()
        }
    }
}

/// A thin circular progress line.
struct ProgressRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2)
            Circle()
                .trim(from: 0, to: max(fraction, 0.02))
                .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.2), value: fraction)
        }
    }
}

/// A small filled "E" next to explicit tracks.
struct ExplicitBadge: View {
    var body: some View {
        Text("E")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color(.systemBackground))
            .frame(width: 14, height: 14)
            .background(.secondary, in: RoundedRectangle(cornerRadius: 3))
            .accessibilityLabel("Explicit")
    }
}

extension View {
    /// A thin line under a row in a scrolling page.
    func rowDivider(leading: CGFloat = 0) -> some View {
        overlay(alignment: .bottom) {
            Rectangle()
                .fill(.separator)
                .frame(height: 0.5)
                .padding(.leading, leading)
        }
    }
}

/// Queue and navigation actions for a track.
struct TrackMenuItems: View {
    let track: Track
    let context: PlayContext
    /// Adds "Remove from this playlist" when set.
    var removeFromPlaylist: (() -> Void)?
    /// The row's place in its page's list. Adds "Select" on pages that can
    /// pick several tracks.
    var selectionKey: Int?

    @Environment(MusaPlayer.self) private var player
    @Environment(TrackSelection.self) private var selection: TrackSelection?
    @Environment(AppNavigation.self) private var navigation
    @Environment(LibraryState.self) private var library
    @Environment(TidalCatalog.self) private var catalog
    @Environment(DownloadStore.self) private var downloads

    var body: some View {
        Button {
            Task {
                if let message = await library.toggleLike(track) { navigation.showToast(message) }
            }
        } label: {
            if library.isLiked(track.id) {
                Label("Remove from Liked tracks", systemImage: "heart.slash")
            } else {
                Label("Like", systemImage: "heart")
            }
        }
        Button {
            navigation.addToPlaylist = AddToPlaylistRequest(tracks: [track], title: track.title)
        } label: {
            Label("Add to playlist", systemImage: "text.badge.plus")
        }
        if let removeFromPlaylist {
            Button(role: .destructive, action: removeFromPlaylist) {
                Label("Remove from this playlist", systemImage: "minus.circle")
            }
        }
        if let selection, let selectionKey {
            Button {
                withAnimation(.snappy) { selection.begin(with: selectionKey, track: track) }
            } label: {
                Label("Select", systemImage: "checkmark.circle")
            }
        }
        Divider()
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
        switch downloads.status(of: track.id) {
        case .downloaded:
            Button(role: .destructive) {
                downloads.remove(trackID: track.id)
                navigation.showToast("Removed the download")
            } label: {
                Label("Remove download", systemImage: "trash")
            }
        case .queued, .downloading:
            Button {
                downloads.remove(trackID: track.id)
            } label: {
                Label("Stop download", systemImage: "xmark.circle")
            }
        case .none, .failed:
            Button {
                downloads.download([track])
                navigation.showToast("Downloading \(track.title)")
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
        }
        Button {
            Task {
                do {
                    navigation.open(.playlist(try await catalog.radio(for: .track, id: track.id)))
                } catch {
                    navigation.showToast(error.localizedDescription)
                }
            }
        } label: {
            Label("Track radio", systemImage: "dot.radiowaves.left.and.right")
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
        Button {
            navigation.credits = track
        } label: {
            Label("Credits", systemImage: "person.2")
        }
        if let url = URL(string: "https://tidal.com/track/\(track.id)") {
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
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
        if let type = album.typeName, album.albumType != "ALBUM" { parts.append(type) }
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
                Text(trackCount(playlist.numberOfItems))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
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

// MARK: - Home and carousel pieces

/// A cover with a title and an optional second line, for horizontal rows.
struct CoverCard: View {
    let imageURL: URL?
    let title: String
    var subtitle: String?
    var circle = false
    var width: CGFloat = 150

    var body: some View {
        VStack(alignment: circle ? .center : .leading, spacing: 6) {
            ArtworkView(url: imageURL, size: width, circle: circle)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(circle ? .center : .leading)
            }
        }
        .frame(width: width, alignment: circle ? .center : .leading)
    }
}

/// A titled row of cards that scrolls sideways.
struct Carousel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.bold())
                .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    content
                }
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        }
    }
}

/// A compact cover-and-name tile for the Home grid, tinted with the cover's colour.
struct HomeTile: View {
    let imageURL: URL?
    let title: String
    var isPlaying = false

    @Environment(ArtworkColors.self) private var colors
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.coverCorners) private var corners

    var body: some View {
        HStack(spacing: 10) {
            ArtworkView(url: imageURL, size: 56)
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if isPlaying {
                Image(systemName: "waveform")
                    .font(.caption.bold())
                    .foregroundStyle(.tint)
                    .symbolEffect(.variableColor.iterative)
            }
        }
        .padding(.trailing, 8)
        .frame(height: 56)
        .background(background, in: RoundedRectangle(cornerRadius: corners.tileRadius))
        .clipShape(RoundedRectangle(cornerRadius: corners.tileRadius))
        .contentShape(RoundedRectangle(cornerRadius: corners.tileRadius))
        .task(id: "\(settings.tintsFromArtwork) \(imageURL?.absoluteString ?? "")") {
            if settings.tintsFromArtwork { await colors.load(imageURL) }
        }
    }

    private var background: Color {
        settings.tintsFromArtwork ? colors.tile(for: imageURL, scheme: scheme) : Color.primary.opacity(0.08)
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
    /// True while the items are a saved list from `show(cached:)`.
    private(set) var isFromCache = false

    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private let fetch: Fetch
    /// Set while the list is searched or sorted on the phone, which needs
    /// every page. A reload then loads them all again, not just the first.
    @ObservationIgnored var wantsAll = false
    /// How many reloads have started.
    @ObservationIgnored private var reloads = 0

    init(fetch: @escaping Fetch) {
        self.fetch = fetch
    }

    /// Shows a saved list while the real one loads. It counts as complete,
    /// so scrolling doesn't fetch pages after it; `reload` replaces it.
    func show(cached: [Item]) {
        guard items.isEmpty else { return }
        items = cached
        isComplete = true
        isFromCache = true
        cursor = nil
    }

    /// Loads the first page unless items are already there.
    func loadFirst(_ catalog: TidalCatalog) async {
        guard items.isEmpty, !isComplete else { return }
        await loadMore(catalog)
    }

    /// Loads the first page again. When that fails, the items shown before
    /// stay, with their cursor, so later pages don't append to the wrong list.
    func reload(_ catalog: TidalCatalog) async {
        let before = reloads
        while isLoading {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Another one that waited too has loaded it since.
        guard reloads == before else { return }
        reloads += 1
        let previous = (cursor: cursor, isComplete: isComplete)
        error = nil
        isLoading = true
        do {
            let page = try await fetchPage(catalog, from: nil)
            items = page.items
            cursor = page.nextCursor
            isComplete = page.nextCursor == nil
            isFromCache = false
        } catch {
            cursor = previous.cursor
            isComplete = previous.isComplete
            if !Self.isCancellation(error) { self.error = error.localizedDescription }
        }
        isLoading = false
        if wantsAll, error == nil { await loadAll(catalog) }
    }

    func loadMore(_ catalog: TidalCatalog) async {
        guard !isLoading, !isComplete else { return }
        isLoading = true
        do {
            let page = try await fetchPage(catalog, from: cursor)
            items += page.items
            isFromCache = false
            cursor = page.nextCursor
            isComplete = page.nextCursor == nil
            error = nil
        } catch {
            if !Self.isCancellation(error) { self.error = error.localizedDescription }
        }
        isLoading = false
    }

    /// One page, skipping pages without items, such as a playlist's page of
    /// only videos: no row would load the next one.
    private func fetchPage(_ catalog: TidalCatalog, from cursor: String?) async throws -> Page<Item> {
        var page = try await fetch(catalog, cursor)
        for _ in 0..<50 {
            guard page.items.isEmpty, let next = page.nextCursor else { break }
            page = try await fetch(catalog, next)
        }
        return page
    }

    /// Replaces a saved list, which may be only its first pages, with the
    /// real one. Waits when that is loading already.
    func reloadIfSaved(_ catalog: TidalCatalog) async {
        while isFromCache, isLoading, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        if isFromCache { await reload(catalog) }
    }

    /// Takes the item at `index` out of the list on screen, after Tidal removed it.
    func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
    }

    /// Loads every page, up to `maxPages`, for example before playing the whole list.
    func loadAll(_ catalog: TidalCatalog, maxPages: Int = 1000) async {
        // A page that failed earlier is tried again.
        if !isComplete { error = nil }
        var pages = 0
        // A saved list counts as complete, but not while the real one loads.
        while !isComplete || (isFromCache && isLoading), pages < maxPages, error == nil, !Task.isCancelled {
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
