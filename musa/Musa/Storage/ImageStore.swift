import CryptoKit
import SwiftUI
import UIKit

/// Loads cover art. It looks in memory, then in the covers saved with
/// downloads, then in the URL cache, and only then on the network, so
/// downloaded tracks keep their covers without a connection.
@MainActor
final class ImageStore {
    static let shared = ImageStore()

    private let memory = NSCache<NSURL, UIImage>()
    /// Loads under way, so views showing the same cover share one.
    private var loading: [URL: Task<UIImage?, Never>] = [:]

    /// Covers saved for downloaded tracks, named by a hash of their URL.
    nonisolated static let coversFolder: URL = {
        let folder = DownloadStore.folder.appending(path: "covers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private init() {
        // By decoded size: a big cover takes megabytes.
        memory.totalCostLimit = 150_000_000
        // When iOS needs memory it stops the biggest apps in the background
        // first, and the music with Musa. Covers load again quickly.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [memory] _ in memory.removeAllObjects() }
    }

    nonisolated static func localFile(for url: URL) -> URL {
        let hash = Insecure.SHA1.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return coversFolder.appending(path: hash + ".jpg")
    }

    func cached(_ url: URL) -> UIImage? {
        memory.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> UIImage? {
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        if let running = loading[url] { return await running.value }
        // Off the main thread: reading the disk and decoding.
        let task = Task.detached(priority: .userInitiated) { await Self.load(url) }
        loading[url] = task
        let image = await task.value
        loading[url] = nil
        if let image {
            let pixels = image.size.width * image.size.height * image.scale * image.scale
            memory.setObject(image, forKey: url as NSURL, cost: Int(pixels) * 4)
        }
        return image
    }

    nonisolated private static func load(_ url: URL) async -> UIImage? {
        var data = try? Data(contentsOf: localFile(for: url))
        if data == nil {
            // A cached copy counts, however old: covers don't change.
            let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20)
            if let (loaded, response) = try? await URLSession.shared.data(for: request),
               ((response as? HTTPURLResponse)?.statusCode ?? 200) < 300 {
                data = loaded
            }
        }
        return data.flatMap { UIImage(data: $0)?.preparingForDisplay() }
    }

    /// Saves a cover next to the downloads, for offline use.
    nonisolated static func save(_ url: URL) async {
        let file = localFile(for: url)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              ((response as? HTTPURLResponse)?.statusCode ?? 200) < 300
        else { return }
        try? data.write(to: file, options: .atomic)
    }

    nonisolated static func removeSavedCovers() {
        try? FileManager.default.removeItem(at: coversFolder)
        try? FileManager.default.createDirectory(at: coversFolder, withIntermediateDirectories: true)
    }
}

/// An image from a URL through `ImageStore`. When it can't load, it tries
/// again as soon as the network comes back.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    @ViewBuilder let placeholder: Placeholder

    /// Optional, so the view also works where the monitor isn't in the
    /// environment, such as a context menu preview.
    @Environment(NetworkMonitor.self) private var network: NetworkMonitor?
    @State private var image: UIImage?

    init(url: URL?, @ViewBuilder placeholder: () -> Placeholder) {
        self.url = url
        self.placeholder = placeholder()
        _image = State(initialValue: url.flatMap { ImageStore.shared.cached($0) })
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: LoadKey(url: url, isOnline: network?.kind != .offline)) {
            guard let url else {
                image = nil
                return
            }
            if let hit = ImageStore.shared.cached(url) {
                image = hit
                return
            }
            let loaded = await ImageStore.shared.image(for: url)
            // The view may have moved on to another cover meanwhile.
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
            } else if image != nil, ImageStore.shared.cached(url) == nil {
                image = nil
            }
        }
    }

    private struct LoadKey: Hashable {
        let url: URL?
        let isOnline: Bool
    }
}
