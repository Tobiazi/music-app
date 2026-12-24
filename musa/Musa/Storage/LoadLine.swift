import Foundation

/// Loads things for views and for the rest of the app, each one once however
/// many ask for it.
///
/// What a view asks for waits in line, the newest first, since that is what
/// shows on the screen after a quick scroll. A load that nobody waits for
/// any more is dropped if it hasn't started. One that has started always
/// ends, so a download that is nearly done isn't thrown away.
@MainActor
final class LoadLine<Key: Hashable & Sendable, Value: Sendable> {
    private struct Waiter {
        let id: Int
        let continuation: CheckedContinuation<Value?, Never>
    }

    /// Everyone who waits for a key, whose load runs or stands in line.
    private var waiters: [Key: [Waiter]] = [:]
    /// The keys that wait for a free place, the next one last.
    private var line: [Key] = []
    private var running: Set<Key> = []
    /// Those that take longer than `patience`. They don't hold a place, so
    /// requests that hang don't keep the rest from loading.
    private var slow: Set<Key> = []
    private var lastID = 0

    /// How many loads may run before the next in line has to wait.
    private let limit: Int
    private let patience: Duration
    private let load: @Sendable (Key) async -> Value?
    /// Called with each value before those who wait for it get it.
    private let loaded: @MainActor (Key, Value) -> Void

    init(
        limit: Int,
        patience: Duration = .seconds(1),
        load: @escaping @Sendable (Key) async -> Value?,
        loaded: @escaping @MainActor (Key, Value) -> Void
    ) {
        self.limit = limit
        self.patience = patience
        self.load = load
        self.loaded = loaded
    }

    /// True when nothing runs and nobody waits.
    var isIdle: Bool { waiters.isEmpty && line.isEmpty && running.isEmpty }

    /// The value for a view. Nil at once when the view's task is cancelled.
    func valueInLine(for key: Key) async -> Value? {
        lastID += 1
        let id = lastID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                waiters[key, default: []].append(Waiter(id: id, continuation: continuation))
                guard !running.contains(key) else { return }
                // Asked for again, it moves to the front.
                line.removeAll { $0 == key }
                line.append(key)
                startNext()
            }
        } onCancel: {
            Task { @MainActor in self.leave(key, id) }
        }
    }

    /// The value for everything but views. Its load starts at once, however
    /// many run, and a cancelled task still gets the value.
    func valueNow(for key: Key) async -> Value? {
        lastID += 1
        let id = lastID
        return await withCheckedContinuation { continuation in
            waiters[key, default: []].append(Waiter(id: id, continuation: continuation))
            guard !running.contains(key) else { return }
            line.removeAll { $0 == key }
            start(key)
        }
    }

    private func leave(_ key: Key, _ id: Int) {
        // Not there: it got its value already.
        guard var left = waiters[key], let index = left.firstIndex(where: { $0.id == id }) else { return }
        let waiter = left.remove(at: index)
        waiters[key] = left.isEmpty ? nil : left
        if left.isEmpty, !running.contains(key) { line.removeAll { $0 == key } }
        waiter.continuation.resume(returning: nil)
    }

    private func startNext() {
        while running.count - slow.count < limit, let key = line.popLast() { start(key) }
    }

    private func start(_ key: Key) {
        running.insert(key)
        let load = load
        // Off the main thread: reading the disk and decoding.
        Task.detached(priority: .userInitiated) {
            let value = await load(key)
            await self.finish(key, value)
        }
        Task {
            try? await Task.sleep(for: patience)
            guard running.contains(key) else { return }
            slow.insert(key)
            startNext()
        }
    }

    private func finish(_ key: Key, _ value: Value?) {
        running.remove(key)
        slow.remove(key)
        if let value { loaded(key, value) }
        for waiter in waiters.removeValue(forKey: key) ?? [] { waiter.continuation.resume(returning: value) }
        startNext()
    }
}
