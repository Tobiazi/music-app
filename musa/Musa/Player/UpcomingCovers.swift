import UIKit

/// Loads the next track's covers while the current one plays, so they are
/// there when it starts.
@MainActor
enum UpcomingCovers {
    private static var lastTrackID: String?

    /// The sizes for rows and the lock screen, once per track.
    static func load(for track: Track) {
        guard lastTrackID != track.id else { return }
        lastTrackID = track.id
        guard UIApplication.shared.applicationState == .active else {
            // Nothing shows the small one now, and a decoded picture takes
            // memory that iOS counts against a background app.
            if let url = track.coverURL(width: 640) {
                Task.detached(priority: .utility) { await warm(url) }
            }
            return
        }
        for width in [160, 640] {
            guard let url = track.coverURL(width: width) else { continue }
            Task { _ = await ImageStore.shared.image(for: url) }
        }
    }

    /// Fetches a cover into the URL cache, where ImageStore looks, without
    /// decoding it.
    nonisolated static func warm(_ url: URL) async {
        guard !FileManager.default.fileExists(atPath: ImageStore.localFile(for: url).path) else { return }
        // The same request as ImageStore's, so it finds the answer.
        _ = try? await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20))
    }
}
