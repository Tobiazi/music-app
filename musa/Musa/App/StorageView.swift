import SwiftUI

/// What Musa keeps on the phone, with a button that clears the cache.
struct StorageView: View {
    @Environment(UpdatesStore.self) private var updates
    @Environment(PlayRecorder.self) private var recorder
    @Environment(DownloadStore.self) private var downloads
    @State private var confirmsRemoveDownloads = false
    @State private var covers: Int64 = 0
    @State private var trackLists: Int64 = 0
    @State private var waitingPlays: Int64 = 0
    @State private var clips: Int64 = 0
    @State private var confirmsClear = false

    var body: some View {
        MusaList {
            Section {
                StorageBar(parts: [
                    .init(name: "Downloads", bytes: downloads.totalBytes, color: .pink),
                    .init(name: "Covers", bytes: covers, color: .purple),
                    .init(name: "Track lists", bytes: trackLists, color: .blue),
                    .init(name: "Lock screen clips", bytes: clips, color: .orange),
                    .init(name: "Plays waiting", bytes: waitingPlays, color: .green),
                ])
                .listRowInsets(EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
            }

            Section {
                row("Covers", covers, color: .purple)
                row("Track lists", trackLists, color: .blue)
            } header: {
                Text("Cache")
            } footer: {
                Text("Covers are kept up to 500 MB. Track lists of albums, artists and playlists open pages at once and work without a connection. iOS may delete the cache by itself when the phone is low on space.")
            }

            Section {
                row("Lock screen clips", clips, color: .orange)
            } footer: {
                Text("Their limit is in Settings, Lock screen. Clearing the cache doesn't touch them.")
            }

            Section {
                row("Plays waiting to send", waitingPlays, color: .green, detail: "\(recorder.pendingCount)")
            } footer: {
                Text("Plays stay on the phone until musa-stats has them. Clearing the cache doesn't touch them.")
            }

            Section {
                NavigationLink {
                    DownloadsView()
                } label: {
                    row("Downloads", downloads.totalBytes, color: .pink, detail: trackCount(downloads.tracks.count))
                }
                if !downloads.tracks.isEmpty {
                    Button("Remove all downloads", role: .destructive) { confirmsRemoveDownloads = true }
                }
            } footer: {
                Text("Downloads stay until you remove them. iOS doesn't delete them to free space, and clearing the cache leaves them.")
            }

            Section {
                Button("Clear cache", role: .destructive) { confirmsClear = true }
            }
        }
        .navigationTitle("Storage")
        .task { await measure() }
        .refreshable { await measure() }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmsRemoveDownloads, titleVisibility: .visible) {
            Button("Remove \(format(downloads.totalBytes))", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("The tracks stay in Tidal and can be downloaded again.")
        }
        .confirmationDialog("Clear the cache?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear \(format(covers + trackLists))", role: .destructive) { clear() }
        } message: {
            Text("Covers and track lists load from Tidal again when you open them.")
        }
    }

    private func row(_ title: String, _ bytes: Int64, color: Color, detail: String? = nil) -> some View {
        HStack {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(title)
            Spacer()
            if let detail {
                Text(detail).foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
            }
            Text(format(bytes)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func measure() async {
        let playsPath = PlayRecorder.fileURL.path
        // Off the main thread: it asks for the size of each saved file.
        let found = await Task.detached(priority: .userInitiated) { () -> (covers: Int64, trackLists: Int64, plays: Int64) in
            let attributes = try? FileManager.default.attributesOfItem(atPath: playsPath)
            return (
                Int64(URLCache.shared.currentDiskUsage),
                DiskCache.size(of: DiskCache.pagesFolder),
                (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            )
        }.value
        let clipBytes = Int64(await LockArtStore.shared.usage().bytes)
        covers = found.covers
        trackLists = found.trackLists
        waitingPlays = found.plays
        clips = clipBytes
    }

    private func clear() {
        updates.forgetSaved()
        Task {
            await Task.detached(priority: .userInitiated) {
                URLCache.shared.removeAllCachedResponses()
                DiskCache.clearPages()
            }.value
            // Only now, or it would show the sizes from before.
            await measure()
        }
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// A horizontal bar split by how much each part uses.
private struct StorageBar: View {
    struct Part: Identifiable {
        let name: String
        let bytes: Int64
        let color: Color
        var id: String { name }
    }

    let parts: [Part]

    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.bytes }, 1)
        VStack(alignment: .leading, spacing: 8) {
            Text(ByteCountFormatter.string(fromByteCount: parts.reduce(0) { $0 + $1.bytes }, countStyle: .file))
                .font(.title2.bold())
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(parts.filter { $0.bytes > 0 }) { part in
                        part.color
                            .frame(width: max(3, proxy.size.width * CGFloat(part.bytes) / CGFloat(total)))
                    }
                    Spacer(minLength: 0)
                }
                .background(.quaternary)
                .clipShape(Capsule())
            }
            .frame(height: 10)
        }
    }
}
