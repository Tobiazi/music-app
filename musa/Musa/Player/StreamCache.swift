import Foundation

/// What a stream was fetched for. One fetched on another network is worth a
/// new request.
struct StreamKey: Hashable {
    let trackID: String
    let quality: StreamQuality
    let network: NetworkKind
}

/// Streams fetched lately, so a skip back or a jump to a track that was just
/// loaded ahead doesn't ask Tidal again.
@MainActor
final class StreamCache<Key: Hashable, Stream> {
    private var streams: [Key: Stream] = [:]
    /// The oldest first.
    private var order: [Key] = []
    private var running: [Key: (token: UUID, task: Task<Stream, Error>)] = [:]
    private let limit: Int
    private let isFresh: (Stream) -> Bool

    init(limit: Int, isFresh: @escaping (Stream) -> Bool) {
        self.limit = limit
        self.isFresh = isFresh
    }

    /// The kept stream while it's fresh, or a new one. Callers that ask for
    /// the same one at the same time share a fetch.
    func stream(for key: Key, fetch: @escaping @MainActor () async throws -> Stream) async throws -> Stream {
        if let kept = streams[key] {
            if isFresh(kept) { return kept }
            remove(key)
        }
        // Not cancelled with its caller: another one may wait for it too.
        if let running = running[key] { return try await running.task.value }
        let token = UUID()
        let task = Task { try await fetch() }
        running[key] = (token, task)
        let result = await task.result
        // Removed or started again meanwhile: this answer isn't kept.
        if running[key]?.token == token {
            running[key] = nil
            if case let .success(stream) = result { keep(stream, for: key) }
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
