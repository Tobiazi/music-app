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

    /// Reads can run side by side. A write waits for the reads and writes
    /// asked for before it, and what is asked for after it waits for the
    /// write. So a read sees the last save, and an old save can't land after
    /// a delete.
    private static let files = DispatchQueue(label: "Musa.DiskCache", qos: .utility, attributes: .concurrent)

    /// Which login the saved pages belong to. It goes up when another account
    /// logs in. Work that takes a while reads it at its start and passes it
    /// to its saves, so nothing it read for the account before is written for
    /// the next one.
    static var account: Int { accountLock.withLock { currentAccount } }

    private static let accountLock = NSLock()
    nonisolated(unsafe) private static var currentAccount = 0

    /// Waits for the file, so only for small ones.
    static func load<Value: Decodable>(_ type: Value.Type, key: String) -> Value? {
        files.sync { read(type, key: key)?.value }
    }

    /// Reads and decodes on another thread. A page opened a moment ago comes
    /// from memory, without waiting.
    static func loadLater<Value: Decodable & Sendable>(_ type: Value.Type, key: String) async -> Value? {
        if let hit = DecodedPages.shared.value(type, key: key) { return hit }
        return await withCheckedContinuation { continuation in
            files.async(qos: .userInitiated, flags: .enforceQoS) {
                let found = read(type, key: key)
                if let found { DecodedPages.shared.keep(found.value, bytes: found.bytes, key: key) }
                continuation.resume(returning: found?.value)
            }
        }
    }

    /// Saves before it returns.
    static func save<Value: Encodable>(_ value: Value, key: String) {
        DecodedPages.shared.willChange(key)
        files.sync(flags: .barrier) {
            _ = write(value, key: key)
            DecodedPages.shared.didChange(key, to: nil)
        }
    }

    /// Encodes and writes on another thread. Dropped when another account has
    /// logged in since `account` was read.
    static func saveLater<Value: Encodable & Sendable>(_ value: Value, key: String, account: Int = DiskCache.account) {
        DecodedPages.shared.willChange(key)
        files.async(flags: .barrier) {
            let bytes = account == self.account ? write(value, key: key) : nil
            DecodedPages.shared.didChange(key, to: bytes.map { (value, $0) })
        }
    }

    static func remove(key: String) {
        DecodedPages.shared.willChange(key)
        files.sync(flags: .barrier) {
            try? FileManager.default.removeItem(at: url(for: key))
            DecodedPages.shared.didChange(key, to: nil)
        }
    }

    private static func read<Value: Decodable>(_ type: Value.Type, key: String) -> (value: Value, bytes: Int)? {
        guard let data = try? Data(contentsOf: url(for: key)),
              let value = try? JSONDecoder().decode(type, from: data) else { return nil }
        return (value, data.count)
    }

    /// The size of the file, or nil when the value can't be encoded.
    private static func write<Value: Encodable>(_ value: Value, key: String) -> Int? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        try? FileManager.default.createDirectory(at: pagesFolder, withIntermediateDirectories: true)
        try? data.write(to: url(for: key), options: .atomic)
        return data.count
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
        files.sync(flags: .barrier) {
            try? FileManager.default.removeItem(at: pagesFolder)
            DecodedPages.shared.removeAll()
        }
    }

    /// Deletes the saved pages when another account logs in, and drops the
    /// saves that are still on their way for the one before.
    static func startNewAccount() {
        accountLock.withLock { currentAccount += 1 }
        clearPages()
    }

    private static func url(for key: String) -> URL {
        let safe = key.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        return pagesFolder.appending(path: String(safe) + ".json")
    }
}

/// The pages read or saved last, decoded, so going back to one shows its rows
/// at once. Emptied when Musa goes to the background: iOS stops the biggest
/// apps there first, and the music with Musa.
final class DecodedPages: @unchecked Sendable {
    static let shared = DecodedPages()

    private final class Box {
        let value: Any
        init(_ value: Any) { self.value = value }
    }

    private let memory = NSCache<NSString, Box>()
    /// Keys with a write on its way, and how many. What is in memory is out
    /// of date until the last of them is done.
    private var changing: [String: Int] = [:]
    private let lock = NSLock()

    private init() {
        // Counted by the size of the JSON.
        memory.totalCostLimit = 8_000_000
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.removeAll() }
    }

    func value<Value>(_ type: Value.Type, key: String) -> Value? {
        lock.withLock {
            guard changing[key] == nil else { return nil }
            return memory.object(forKey: key as NSString)?.value as? Value
        }
    }

    func keep(_ value: Any, bytes: Int, key: String) {
        lock.withLock { memory.setObject(Box(value), forKey: key as NSString, cost: bytes) }
    }

    /// Called before a write is queued.
    func willChange(_ key: String) {
        lock.withLock {
            changing[key, default: 0] += 1
            memory.removeObject(forKey: key as NSString)
        }
    }

    /// Called when a write is done, with what the file holds now if that is
    /// worth keeping. A read from before the write may have kept the old value.
    func didChange(_ key: String, to written: (value: Any, bytes: Int)?) {
        lock.withLock {
            let left = (changing[key] ?? 1) - 1
            changing[key] = left > 0 ? left : nil
            if let written {
                memory.setObject(Box(written.value), forKey: key as NSString, cost: written.bytes)
            } else {
                memory.removeObject(forKey: key as NSString)
            }
        }
    }

    func removeAll() {
        lock.withLock { memory.removeAllObjects() }
    }
}

/// The saved form of a detail page's track list.
struct CachedAlbum: Codable {
    let album: Album
    let tracks: [Track]
    /// The two rows under the tracks. Nil in files from 0.14.3 and earlier.
    var similar: [Album]?
    var moreByArtist: [Album]?
}

struct CachedArtist: Codable {
    let artist: Artist
    let topTracks: [Track]
    var extras: ArtistExtras?
    /// Every release, unsorted. Nil in files from 0.14.3 and earlier.
    var releases: [Album]?
}

struct CachedPlaylist: Codable {
    let playlist: Playlist
    let tracks: [Track]
    /// False when only the first pages were loaded.
    let isComplete: Bool
    /// Tidal's id for each track's place in the playlist, in the order of
    /// `tracks`. Nil in files from 0.14.3 and earlier.
    var itemIDs: [String?]?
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
