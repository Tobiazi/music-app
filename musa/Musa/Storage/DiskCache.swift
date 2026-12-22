import Foundation
import UIKit

/// iOS can start Musa before the phone is first unlocked after a restart, as
/// for a play command. Saved files are there then, but can't be opened. They
/// must not count as missing, or the next save would overwrite them.
enum LockedFile {
    static func isLocked(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) && (try? FileHandle(forReadingFrom: url)) == nil
    }

    /// Runs `action` once, after the next unlock.
    @MainActor
    static func whenUnlocked(_ action: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            let unlocks = NotificationCenter.default
                .notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification).map { _ in true }
            for await _ in unlocks {
                action()
                return
            }
        }
    }
}

/// Track lists and other Tidal answers kept as JSON files in the Caches
/// folder, so pages open at once and work without a connection. iOS may
/// delete the folder when the phone runs out of space; Musa then loads from
/// Tidal again.
enum DiskCache {
    static let folder = URL.cachesDirectory.appending(path: "Musa", directoryHint: .isDirectory)

    /// Cover art, kept by URLCache.shared. See `configureImageCache()`.
    static let imagesFolder = folder.appending(path: "images", directoryHint: .isDirectory)

    /// The track lists of albums, artists and playlists.
    static let pagesFolder = folder.appending(path: "pages", directoryHint: .isDirectory)

    static func load<Value: Decodable>(_ type: Value.Type, key: String) -> Value? {
        guard let data = try? Data(contentsOf: url(for: key)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<Value: Encodable>(_ value: Value, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: pagesFolder, withIntermediateDirectories: true)
        try? data.write(to: url(for: key), options: .atomic)
    }

    static func remove(key: String) {
        try? FileManager.default.removeItem(at: url(for: key))
    }

    /// ImageStore loads covers through URLSession.shared, so a bigger shared
    /// URLCache keeps covers on the phone. The default holds only 10 MB.
    static func configureImageCache() {
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 500 * 1024 * 1024, directory: imagesFolder)
    }

    /// Bytes used by the files in a folder and its subfolders.
    static func size(of folder: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Deletes the saved track lists.
    static func clearPages() {
        try? FileManager.default.removeItem(at: pagesFolder)
    }

    private static func url(for key: String) -> URL {
        let safe = key.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        return pagesFolder.appending(path: String(safe) + ".json")
    }
}

/// The saved form of a detail page's track list.
struct CachedAlbum: Codable {
    let album: Album
    let tracks: [Track]
}

struct CachedArtist: Codable {
    let artist: Artist
    let topTracks: [Track]
    var extras: ArtistExtras?
}

struct CachedPlaylist: Codable {
    let playlist: Playlist
    let tracks: [Track]
    /// False when only the first pages were loaded.
    let isComplete: Bool
}

extension URLSession {
    /// For API answers, stream segments, video and stats. Nothing it loads
    /// goes into URLCache.shared, which is kept for covers: a request's
    /// cache policy only stops reading the cache, and answers were still
    /// stored there. NetworkTap still sees its requests.
    static let uncached: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.protocolClasses = [NetworkTap.self] + (config.protocolClasses ?? [])
        return URLSession(configuration: config)
    }()

    /// `data(for:)` that notes failed requests and error answers in the app
    /// log, under Network. Only the host and the start of the path are
    /// written: the rest can hold search text, and the query tokens.
    func loggedData(for request: URLRequest) async throws -> (Data, URLResponse) {
        let started = Date()
        func what() -> String {
            let url = request.url
            let path = url?.pathComponents.filter { $0 != "/" }.prefix(2).joined(separator: "/") ?? ""
            let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
            return "\(request.httpMethod ?? "GET") \(url?.host() ?? "")/\(path) after \(seconds) s"
        }
        do {
            let (data, response) = try await data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status >= 400 { AppLog.error(.network, "\(what()) answered \(status)") }
            return (data, response)
        } catch {
            if (error as? URLError)?.code != .cancelled, !(error is CancellationError) {
                AppLog.error(.network, "\(what()) failed: \(error.localizedDescription)")
            }
            throw error
        }
    }
}
