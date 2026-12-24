import Foundation

/// Where the current track was when Musa last looked, for the next launch.
/// It's written every 5 seconds, and iOS writes a whole defaults file for
/// each change, so it has a small file of its own.
struct SavedPosition {
    private static let positionKey = "player.position"
    private static let entryKey = "player.positionEntry"

    private let defaults: UserDefaults
    /// The entry in the file. Nil when not known yet.
    private var writtenEntry: String?

    init(defaults: UserDefaults = UserDefaults(suiteName: "musa.position") ?? .standard) {
        self.defaults = defaults
    }

    /// Brings over what 0.14.3 and earlier kept beside the settings. Before
    /// the phone's first unlock the old values can't be read, and stay.
    func moveOld(from old: UserDefaults = .standard) {
        guard old !== defaults, let entry = old.string(forKey: Self.entryKey) else { return }
        if defaults.string(forKey: Self.entryKey) == nil {
            defaults.set(old.double(forKey: Self.positionKey), forKey: Self.positionKey)
            defaults.set(entry, forKey: Self.entryKey)
        }
        old.removeObject(forKey: Self.entryKey)
        old.removeObject(forKey: Self.positionKey)
    }

    mutating func save(_ seconds: Double, entry: UUID) {
        defaults.set(seconds, forKey: Self.positionKey)
        let id = entry.uuidString
        guard writtenEntry != id else { return }
        defaults.set(id, forKey: Self.entryKey)
        writtenEntry = id
    }

    /// Forgets the position, when nothing is in the queue.
    mutating func clear() {
        defaults.removeObject(forKey: Self.entryKey)
        writtenEntry = nil
    }

    /// The position in this entry, or 0 when another one was saved.
    func seconds(in entry: UUID) -> Double {
        defaults.string(forKey: Self.entryKey) == entry.uuidString ? defaults.double(forKey: Self.positionKey) : 0
    }
}
