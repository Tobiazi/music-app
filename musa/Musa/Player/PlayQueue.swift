import Foundation

/// `one` means repeat once: the current track plays one more time, then
/// repeat switches back to off and the queue continues.
enum RepeatMode: String, CaseIterable, Codable {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

struct QueueEntry: Identifiable, Hashable, Codable {
    let id: UUID
    let track: Track
    let context: PlayContext
    /// Added with "Play next" or "Add to queue". These play before the rest of the context.
    var isUserQueued: Bool

    init(track: Track, context: PlayContext, isUserQueued: Bool = false) {
        id = UUID()
        self.track = track
        self.context = context
        self.isUserQueued = isUserQueued
    }
}

/// The play order, the current position, shuffle and repeat. Pure logic, no
/// playback. Codable, so the queue survives Musa being closed.
struct PlayQueue: Codable {
    /// The play order, shuffled or not. Entries before `currentIndex` are history.
    private(set) var entries: [QueueEntry] = []
    /// The order without shuffle, used to turn shuffle off again.
    private var unshuffled: [QueueEntry] = []
    private(set) var currentIndex: Int?
    private(set) var shuffle = false
    var repeatMode: RepeatMode = .off

    var current: QueueEntry? { currentIndex.map { entries[$0] } }
    var isEmpty: Bool { entries.isEmpty }

    /// Entries after the current one, in play order.
    var upNext: [QueueEntry] {
        guard let currentIndex else { return entries }
        return Array(entries[(currentIndex + 1)...])
    }

    /// The first entry of `upNext`, without a copy of the rest.
    var nextEntry: QueueEntry? {
        let next = (currentIndex ?? -1) + 1
        return entries.indices.contains(next) ? entries[next] : nil
    }

    // MARK: - Replacing

    /// Starts a new queue from a context. With `shuffle`, the start track plays
    /// first and the rest are shuffled. A nil `startAt` with shuffle starts at a random track.
    mutating func replace(with tracks: [Track], context: PlayContext, startAt: Int?, shuffle: Bool) {
        let newEntries = tracks.map { QueueEntry(track: $0, context: context) }
        unshuffled = newEntries
        self.shuffle = shuffle
        guard !newEntries.isEmpty else {
            entries = []
            currentIndex = nil
            return
        }
        if shuffle {
            // A start out of range starts from the nearest end, as without shuffle.
            let start = startAt.map { min(max($0, 0), newEntries.count - 1) } ?? Int.random(in: 0..<newEntries.count)
            var rest = newEntries
            let first = rest.remove(at: start)
            entries = [first] + rest.shuffled()
            currentIndex = 0
        } else {
            entries = newEntries
            currentIndex = min(max(startAt ?? 0, 0), newEntries.count - 1)
        }
    }

    // MARK: - Adding

    /// Inserts tracks right after the current one.
    mutating func playNext(_ tracks: [Track], context: PlayContext) {
        let new = tracks.map { QueueEntry(track: $0, context: context, isUserQueued: true) }
        insert(new, at: (currentIndex ?? -1) + 1)
    }

    /// Adds tracks after the other user-queued tracks, before the rest of the context.
    mutating func addToQueue(_ tracks: [Track], context: PlayContext) {
        let new = tracks.map { QueueEntry(track: $0, context: context, isUserQueued: true) }
        var position = (currentIndex ?? -1) + 1
        if let last = entries.lastIndex(where: \.isUserQueued), last >= position { position = last + 1 }
        insert(new, at: position)
    }

    /// Adds tracks at the very end, after everything else. Autoplay uses it.
    mutating func append(_ tracks: [Track], context: PlayContext) {
        let new = tracks.map { QueueEntry(track: $0, context: context) }
        guard !entries.isEmpty else {
            insert(new, at: 0)
            return
        }
        entries.append(contentsOf: new)
        unshuffled.append(contentsOf: new)
    }

    /// Adds the rest of a list whose first part is in the queue. With shuffle
    /// on, they mix with what is still to come from it. Tracks the user
    /// queued stay first.
    mutating func appendRest(_ tracks: [Track], context: PlayContext) {
        guard !entries.isEmpty else { return }
        let new = tracks.map { QueueEntry(track: $0, context: context) }
        unshuffled.append(contentsOf: new)
        guard shuffle else {
            entries.append(contentsOf: new)
            return
        }
        var start = (currentIndex ?? -1) + 1
        if let last = entries.lastIndex(where: \.isUserQueued), last >= start { start = last + 1 }
        let rest = (Array(entries[start...]) + new).shuffled()
        entries.replaceSubrange(start..., with: rest)
    }

    private mutating func insert(_ new: [QueueEntry], at position: Int) {
        if entries.isEmpty {
            entries = new
            unshuffled = new
            currentIndex = new.isEmpty ? nil : 0
            return
        }
        let before = position > 0 ? entries[position - 1].id : nil
        entries.insert(contentsOf: new, at: position)
        if shuffle {
            // Keep them after the same track when shuffle is turned off.
            let anchor = unshuffled.firstIndex { $0.id == before } ?? (unshuffled.count - 1)
            unshuffled.insert(contentsOf: new, at: min(anchor + 1, unshuffled.count))
        } else {
            unshuffled = entries
        }
    }

    // MARK: - Editing

    /// Moves entries within `upNext`, using offsets into `upNext`.
    mutating func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int) {
        let base = (currentIndex ?? -1) + 1
        let next = upNext
        // The list on screen can be a track behind when one has just ended.
        let source = source.filteredIndexSet { next.indices.contains($0) }
        let moving = source.sorted().map { next[$0] }
        var reordered = next.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertAt = destination - source.filter { $0 < destination }.count
        reordered.insert(contentsOf: moving, at: min(max(insertAt, 0), reordered.count))
        entries.replaceSubrange(base..., with: reordered)
        if !shuffle { unshuffled = entries }
    }

    /// Removes entries from `upNext`, using offsets into `upNext`.
    mutating func removeUpNext(atOffsets offsets: IndexSet) {
        let base = (currentIndex ?? -1) + 1
        let next = upNext
        let ids = Set(offsets.filter { next.indices.contains($0) }.map { next[$0].id })
        entries.replaceSubrange(base..., with: next.filter { !ids.contains($0.id) })
        unshuffled.removeAll { ids.contains($0.id) }
    }

    mutating func clearUpNext() {
        let ids = Set(upNext.map(\.id))
        if let currentIndex {
            entries.removeSubrange((currentIndex + 1)...)
        } else {
            entries.removeAll()
        }
        unshuffled.removeAll { ids.contains($0.id) }
    }

    mutating func clear() {
        entries = []
        unshuffled = []
        currentIndex = nil
    }

    // MARK: - Shuffle

    mutating func setShuffle(_ on: Bool) {
        guard on != shuffle else { return }
        shuffle = on
        guard let current else { return }
        let pending = upNext.filter(\.isUserQueued)
        let pendingIDs = Set(pending.map(\.id))
        if on {
            let rest = entries.filter { $0.id != current.id && !pendingIDs.contains($0.id) }.shuffled()
            entries = [current] + pending + rest
            currentIndex = 0
        } else {
            var ordered = unshuffled.filter { !pendingIDs.contains($0.id) }
            let index = ordered.firstIndex { $0.id == current.id } ?? 0
            ordered.insert(contentsOf: pending, at: min(index + 1, ordered.count))
            entries = ordered
            unshuffled = ordered
            currentIndex = index
        }
    }

    // MARK: - Moving through the queue

    /// The index that plays after the current one. `automatic` is true when the
    /// current track ended by itself, which is when repeat once replays it.
    func nextIndex(automatic: Bool) -> Int? {
        guard let currentIndex, !entries.isEmpty else { return nil }
        if automatic && repeatMode == .one { return currentIndex }
        if currentIndex + 1 < entries.count { return currentIndex + 1 }
        // Only repeat all wraps around. Repeat once ends with the queue.
        return repeatMode == .all ? 0 : nil
    }

    func previousIndex() -> Int? {
        guard let currentIndex, !entries.isEmpty else { return nil }
        if currentIndex > 0 { return currentIndex - 1 }
        return repeatMode == .all ? entries.count - 1 : nil
    }

    func index(of entryID: UUID) -> Int? {
        entries.firstIndex { $0.id == entryID }
    }

    mutating func setCurrent(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        currentIndex = index
        // A write here can copy every entry, and most need none.
        guard entries[index].isUserQueued else { return }
        // A played user-queued track becomes part of the history.
        entries[index].isUserQueued = false
        if let unshuffledIndex = unshuffled.firstIndex(where: { $0.id == entries[index].id }) {
            unshuffled[unshuffledIndex].isUserQueued = false
        }
    }
}
