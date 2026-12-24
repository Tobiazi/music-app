import CryptoKit
import SwiftUI
import UIKit

/// Loads cover art. It looks in memory, then in the covers saved with
/// downloads, then in the URL cache, and only then on the network, so
/// downloaded tracks keep their covers without a connection.
@MainActor
final class ImageStore {
    static let shared = ImageStore()

    private let memory: NSCache<NSURL, UIImage>
    /// The loads, so views showing the same cover share one and a quick
    /// scroll doesn't start hundreds.
    private let line: LoadLine<URL, UIImage>

    /// Covers saved for downloaded tracks, named by a hash of their URL.
    nonisolated static let coversFolder: URL = {
        let folder = DownloadStore.folder.appending(path: "covers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private init() {
        let memory = NSCache<NSURL, UIImage>()
        self.memory = memory
        line = LoadLine(
            // About a screen of covers.
            limit: 16,
            load: { await ImageStore.load($0) },
            loaded: { url, image in
                let pixels = image.size.width * image.size.height * image.scale * image.scale
                memory.setObject(image, forKey: url as NSURL, cost: Int(pixels) * 4)
            }
        )
        // By decoded size: a big cover takes megabytes.
        let openLimit = 150_000_000, backgroundLimit = 20_000_000
        memory.totalCostLimit = UIApplication.shared.applicationState == .background ? backgroundLimit : openLimit
        // When iOS needs memory it stops the biggest apps in the background
        // first, and the music with Musa. Covers load again quickly. The
        // limit is lower there, since each track that plays adds its cover.
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            memory.removeAllObjects()
            memory.totalCostLimit = backgroundLimit
        }
        // The second one also comes at a launch.
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in memory.totalCostLimit = openLimit }
        }
    }

    nonisolated static func localFile(for url: URL) -> URL {
        var name: [UInt8] = []
        name.reserveCapacity(40)
        for byte in Insecure.SHA1.hash(data: Data(url.absoluteString.utf8)) {
            name.append(hexDigits[Int(byte >> 4)])
            name.append(hexDigits[Int(byte & 15)])
        }
        return coversFolder.appending(path: String(decoding: name, as: UTF8.self) + ".jpg")
    }

    nonisolated private static let hexDigits = Array("0123456789abcdef".utf8)

    func cached(_ url: URL) -> UIImage? {
        memory.object(forKey: url as NSURL)
    }

    /// The cover, from memory or loaded. Views ask with `inLine`, so covers
    /// that scrolled away don't hold up the ones on the screen, and get nil
    /// when their task is cancelled. Everything else starts its load at once.
    func image(for url: URL, inLine: Bool = false) async -> UIImage? {
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        // A cover saved with a download is there at once, also when the network hangs.
        if inLine, !FileManager.default.fileExists(atPath: Self.localFile(for: url).path) {
            return await line.valueInLine(for: url)
        }
        return await line.valueNow(for: url)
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
        guard !FileManager.default.fileExists(atPath: file.path) else {
            // Dated now, so a sweep of unused covers that was asked for before
            // this download leaves it. See DownloadStore.sweepCovers.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return
        }
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              ((response as? HTTPURLResponse)?.statusCode ?? 200) < 300
        else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// The start of the names that `takeAwaySavedCovers` gives.
    nonisolated static let removedCoversPrefix = "covers-removed-"

    /// Moves the saved covers out of the way in one step, and gives the name of
    /// the folder they're in now, for deleting it in the background.
    nonisolated static func takeAwaySavedCovers() -> String? {
        let name = removedCoversPrefix + UUID().uuidString
        let moved = (try? FileManager.default.moveItem(at: coversFolder, to: DownloadStore.folder.appending(path: name))) != nil
        if !moved { try? FileManager.default.removeItem(at: coversFolder) }
        try? FileManager.default.createDirectory(at: coversFolder, withIntermediateDirectories: true)
        return moved ? name : nil
    }
}

/// An image from a URL through `ImageStore`. When it can't load, it tries
/// again as soon as the network comes back.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    /// A smaller copy of the same cover, shown until the cover is there.
    let standIn: URL?
    @ViewBuilder let placeholder: Placeholder

    /// Optional, so the view also works where the monitor isn't in the
    /// environment, such as a context menu preview.
    @Environment(NetworkMonitor.self) private var network: NetworkMonitor?
    @State private var image: UIImage?
    /// The URL whose cover `image` is. Not set for a stand-in.
    @State private var shownURL: URL?

    init(url: URL?, standIn: URL? = nil, @ViewBuilder placeholder: () -> Placeholder) {
        self.url = url
        self.standIn = standIn
        self.placeholder = placeholder()
        let hit = url.flatMap { ImageStore.shared.cached($0) }
        _image = State(initialValue: hit ?? standIn.flatMap { ImageStore.shared.cached($0) })
        _shownURL = State(initialValue: hit == nil ? nil : url)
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
                shownURL = nil
                return
            }
            if let hit = ImageStore.shared.cached(url) {
                image = hit
                shownURL = url
                return
            }
            // Loaded beside the cover, and only shown before it. Not over the
            // cover itself, which may still show after it left the memory.
            var early: Task<Void, Never>?
            if let standIn, shownURL != url {
                if let hit = ImageStore.shared.cached(standIn) {
                    image = hit
                    shownURL = nil
                } else {
                    early = Task {
                        let found = await ImageStore.shared.image(for: standIn, inLine: true)
                        guard let found, !Task.isCancelled else { return }
                        image = found
                        shownURL = nil
                    }
                }
            }
            let loaded = await ImageStore.shared.image(for: url, inLine: true)
            // The view may have moved on to another cover meanwhile.
            guard !Task.isCancelled else {
                early?.cancel()
                return
            }
            if let loaded {
                early?.cancel()
                image = loaded
                shownURL = url
                return
            }
            // Without the cover, its stand-in stays.
            await early?.value
            guard !Task.isCancelled else { return }
            if let standIn, ImageStore.shared.cached(standIn) != nil { return }
            if image != nil, ImageStore.shared.cached(url) == nil {
                image = nil
                shownURL = nil
            }
        }
    }

    private struct LoadKey: Hashable {
        let url: URL?
        let isOnline: Bool
    }
}
