import Foundation

/// What a stream was fetched for. One fetched on another network is worth a
/// new request.
struct StreamKey: Hashable {
    /// The login it was fetched with. Tidal can end one by itself, and the
    /// next one may be of another account.
    let userID: Int?
    let trackID: String
    let quality: StreamQuality
    let network: NetworkKind
}

extension StreamInfo {
    /// Whether a later play may use it again. A preview is asked for again,
    /// since Tidal may send the whole track once another device stops or the
    /// subscription is back. A downloaded file can be removed at any time.
    var canPlayAgain: Bool { presentation == "FULL" && !isDownloaded }

    /// Whether a play of `seconds` that starts now ends before the addresses
    /// in the playlist stop working, an hour after the fetch.
    func lasts(_ seconds: Double) -> Bool { age + seconds < 55 * 60 }
}

/// Streams fetched lately, so a skip back or a jump to a track that was just
/// loaded ahead doesn't ask Tidal again.
@MainActor
final class StreamCache<Key: Hashable, Stream> {
    private var streams: [Key: Stream] = [:]
    /// The oldest first.
    private var order: [Key] = []
    private var running: [Key: (token: UUID, started: Date, task: Task<Stream, Error>)] = [:]
    private let limit: Int
    /// How long callers join a running fetch, in seconds.
    private let sharing: TimeInterval
    /// Also asked before a new stream is kept.
    private let isFresh: (Stream) -> Bool

    init(limit: Int, sharing: TimeInterval = 5, isFresh: @escaping (Stream) -> Bool) {
        self.limit = limit
        self.sharing = sharing
        self.isFresh = isFresh
    }

    /// The kept stream while it's fresh, or a new one. Callers that ask for
    /// the same one at the same time share a fetch. `fits` can turn down a
    /// kept stream that is too old for this play.
    func stream(
        for key: Key, fits: (Stream) -> Bool = { _ in true }, fetch: @escaping @MainActor () async throws -> Stream
    ) async throws -> Stream {
        if let kept = streams[key] {
            if isFresh(kept), fits(kept) { return kept }
            remove(key)
        }
        // Not cancelled with its caller: another one may wait for it too.
        // An older one may hang on a connection that is gone, as after iOS
        // suspended Musa, so a new tap makes its own request.
        if let running = running[key], (0..<sharing).contains(Date().timeIntervalSince(running.started)) {
            return try await running.task.value
        }
        let token = UUID()
        let task = Task { try await fetch() }
        running[key] = (token, Date(), task)
        let result = await task.result
        // Removed or started again meanwhile: this answer isn't kept.
        if running[key]?.token == token {
            running[key] = nil
            if case let .success(stream) = result, isFresh(stream) { keep(stream, for: key) }
        }
        return try result.get()
    }

    /// Forgets the streams of matching keys, such as those of a track whose
    /// address stopped working.
    func removeAll(where matches: (Key) -> Bool = { _ in true }) {
        for key in Set(streams.keys).union(running.keys) where matches(key) { remove(key) }
    }

    private func remove(_ key: Key) {
        streams[key] = nil
        order.removeAll { $0 == key }
        running[key] = nil
    }

    private func keep(_ stream: Stream, for key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
        streams[key] = stream
        if order.count > limit { remove(order[0]) }
    }
}
