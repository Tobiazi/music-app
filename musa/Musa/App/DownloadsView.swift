import SwiftUI

/// Everything saved on the phone: albums and playlists, then every
/// downloaded track. It works without a connection.
struct DownloadsView: View {
    @Environment(DownloadStore.self) private var downloads
    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.coverCorners) private var corners
    @State private var confirmsRemoveAll = false
    /// An album or playlist whose files are about to be deleted.
    @State private var removing: DownloadedCollection?

    private var context: PlayContext {
        PlayContext(kind: .queue, id: nil, name: "Downloads")
    }

    var body: some View {
        let downloaded = downloads.downloadedTracks
        List {
            if downloads.activeCount > 0 || !failedIDs.isEmpty {
                Section("Downloading") {
                    if downloads.activeCount > 0 {
                        HStack(spacing: 10) {
                            ProgressRing(fraction: overallProgress)
                                .frame(width: 18, height: 18)
                            Text("\(downloads.activeCount) tracks left")
                            Spacer()
                            Button("Stop all", role: .destructive) { downloads.cancelAll() }
                                .buttonStyle(.borderless)
                        }
                    }
                    if let reason = downloads.pausedReason {
                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                    }
                    if !failedIDs.isEmpty {
                        HStack {
                            Label("\(failedIDs.count) failed", systemImage: "exclamationmark.circle")
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Try again") { downloads.retryFailed() }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                .musaRows()
            }

            if downloaded.isEmpty, downloads.activeCount == 0 {
                ContentUnavailableView(
                    "No downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Download a track from its … menu, or an album or playlist from the … button on its page.")
                )
                .listRowBackground(Color.clear)
            }

            if !downloads.collections.isEmpty {
                Section("Albums and playlists") {
                    ForEach(downloads.collections) { collection in
                        NavigationLink(value: route(for: collection)) {
                            collectionRow(collection)
                        }
                        // No full swipe: removing deletes every file, so it asks first.
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Remove", role: .destructive) { removing = collection }
                        }
                    }
                }
                .musaRows()
            }

            if !downloaded.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Button {
                            player.play(downloaded.map(\.track), context: context, startAt: 0)
                        } label: {
                            Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        Button {
                            player.play(downloaded.map(\.track), context: context, startAt: nil, shuffle: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    ForEach(Array(downloaded.enumerated()), id: \.element.id) { index, item in
                        TrackRow(track: item.track, context: context) {
                            player.play(downloaded.map(\.track), context: context, startAt: index)
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) { downloads.remove(trackID: item.id) }
                        }
                    }
                } header: {
                    Text("\(downloaded.count) tracks · \(ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file))")
                }
                .musaRows()
            }
        }
        .musaPage()
        .navigationTitle("Downloads")
        .toolbar {
            if !downloaded.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Remove all downloads", role: .destructive) { confirmsRemoveAll = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
            }
        }
        .confirmationDialog(
            "Remove the download of \(removing?.name ?? "this")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { collection in
            Button("Remove download", role: .destructive) { downloads.remove(collectionID: collection.id) }
        } message: { _ in
            Text("Tracks also downloaded on their own or with another album or playlist stay.")
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmsRemoveAll, titleVisibility: .visible) {
            Button("Remove \(ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file))", role: .destructive) {
                downloads.removeAll()
            }
        } message: {
            Text("The tracks stay in Tidal and can be downloaded again.")
        }
    }

    private var failedIDs: [String] {
        downloads.active.compactMap { entry -> String? in
            if case .failed = entry.value { return entry.key }
            return nil
        }
    }

    private var overallProgress: Double {
        let running = downloads.active.values.compactMap { status -> Double? in
            switch status {
            case let .downloading(fraction): fraction
            case .queued: 0
            default: nil
            }
        }
        guard !running.isEmpty else { return 0 }
        return running.reduce(0, +) / Double(running.count)
    }

    private func route(for collection: DownloadedCollection) -> Route {
        switch collection.kind {
        case .album:
            .album(AlbumRef(id: collection.itemID, title: collection.name, cover: collection.cover))
        case .playlist:
            .playlist(Playlist(
                id: collection.itemID, name: collection.name, description: nil, cover: collection.cover,
                numberOfItems: collection.trackIDs.count, duration: 0, playlistType: nil
            ))
        case .liked:
            .favoriteTracks
        }
    }

    private func collectionRow(_ collection: DownloadedCollection) -> some View {
        let progress = downloads.progress(of: collection)
        let bytes = collection.trackIDs.reduce(Int64(0)) { $0 + (downloads.tracks[$1]?.bytes ?? 0) }
        return HStack(spacing: 12) {
            if collection.kind == .liked {
                Image(systemName: "heart.fill")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(.tint, in: RoundedRectangle(cornerRadius: corners.radius(size: 52)))
            } else {
                ArtworkView(url: collection.cover?.url(width: 160), size: 52)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(collection.name).lineLimit(1)
                Text(subtitle(collection, progress: progress, bytes: bytes))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func subtitle(_ collection: DownloadedCollection, progress: (done: Int, total: Int), bytes: Int64) -> String {
        let kind = switch collection.kind {
        case .album: "Album"
        case .playlist: "Playlist"
        case .liked: "Liked tracks"
        }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        if progress.done < progress.total {
            return "\(kind) · \(progress.done) of \(progress.total) tracks · \(size)"
        }
        return "\(kind) · \(progress.total) tracks · \(size)"
    }
}
