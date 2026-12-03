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

    /// Covers saved for downloaded tracks, named by a hash of their URL.
    nonisolated static let coversFolder: URL = {
        let folder = DownloadStore.folder.appending(path: "covers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private init() {
        memory.countLimit = 300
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
        let file = Self.localFile(for: url)
        let data: Data?
        if let saved = try? Data(contentsOf: file) {
            data = saved
        } else {
            // A cached copy counts, however old: covers don't change.
            let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20)
            if let (loaded, response) = try? await URLSession.shared.data(for: request),
               ((response as? HTTPURLResponse)?.statusCode ?? 200) < 300 {
                data = loaded
            } else {
                data = nil
            }
        }
        guard let data else { return nil }
        let image = await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
        if let image { memory.setObject(image, forKey: url as NSURL) }
        return image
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
            if let loaded = await ImageStore.shared.image(for: url) {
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
