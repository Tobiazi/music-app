import Foundation

/// Lyrics of downloaded tracks, kept on the phone so they show offline and
/// their lock screen clips can be made ahead. Also remembers tracks
/// without lyrics, so they aren't looked up again.
enum LyricsDisk {
    private struct Saved: Codable {
        var lrc: String?
        var text: String?
        var provider: String?
    }

    static let folder: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "Musa/Lyrics", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private static func url(_ trackID: String) -> URL {
        folder.appending(path: trackID.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined() + ".json")
    }

    /// Nil when nothing is saved. Lyrics without lines or text mean the
    /// track has none.
    static func load(_ trackID: String) -> Lyrics? {
        guard let data = try? Data(contentsOf: url(trackID)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        return Lyrics(lrc: saved.lrc, text: saved.text, provider: saved.provider)
    }

    /// Saves the lyrics, or that the track has none when `lyrics` is nil.
    static func save(_ lyrics: Lyrics?, for trackID: String) {
        let saved = Saved(lrc: lyrics?.lrc, text: lyrics?.text, provider: lyrics?.provider)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: url(trackID), options: .atomic)
    }

    static func remove(_ trackID: String) {
        try? FileManager.default.removeItem(at: url(trackID))
    }
}
