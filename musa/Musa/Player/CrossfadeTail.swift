import AVFoundation

/// Plays the end of a track beside the queue player, for a crossfade. It
/// starts muted some seconds ahead, in step with the queue player, so the
/// sound can move over to it without a gap: a player that starts only at
/// the fade needs a moment before it's heard.
@MainActor
final class CrossfadeTail {
    let player: AVPlayer
    /// The queue player's item that this one follows.
    let item: AVPlayerItem
    /// True while both play the same moment of the track.
    private(set) var isInStep = false
    private var task: Task<Void, Never>?

    /// How far apart the two may be, in seconds.
    static let tolerance = 0.02

    init(url: URL, following item: AVPlayerItem) {
        player = AVPlayer(url: url)
        player.volume = 0
        // A start at a set time raises an exception without this.
        player.automaticallyWaitsToMinimizeStalling = false
        self.item = item
        task = Task { [weak self] in await self?.follow() }
    }

    /// Seconds that this player is ahead of the queue player.
    var offset: Double { player.currentTime().seconds - item.currentTime().seconds }

    var isPlaying: Bool { player.timeControlStatus == .playing }

    /// Stops following the queue player. The track goes on as it is.
    func letGo() {
        task?.cancel()
        task = nil
    }

    func stop() {
        letGo()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func follow() async {
        while player.status != .readyToPlay || player.currentItem?.status != .readyToPlay {
            guard !Task.isCancelled, player.currentItem?.status != .failed else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        while !Task.isCancelled {
            isInStep = isPlaying && abs(offset) <= Self.tolerance
            if !isInStep { await start() }
            // Long enough for the clock to settle after a start.
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    /// Loads the sound a second ahead of the queue player, then starts at
    /// the moment the queue player gets there.
    private func start() async {
        let position = item.currentTime().seconds
        guard position.isFinite else { return }
        player.pause()
        let target = CMTime(seconds: position + 1, preferredTimescale: 48_000)
        _ = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        guard !Task.isCancelled, player.status == .readyToPlay else { return }
        _ = await player.preroll(atRate: 1)
        guard !Task.isCancelled else { return }
        // When the queue player is at `target`, or a moment from now if
        // loading took longer than that.
        let clock = CMClockGetHostTimeClock()
        let now = CMClockGetTime(clock)
        let current = item.currentTime()
        guard current.seconds.isFinite else { return }
        let wait = CMTimeMaximum(target - current, CMTime(value: 100, timescale: 1000))
        player.setRate(1, time: current + wait, atHostTime: now + wait)
        // It stands still until then, which isn't out of step.
        try? await Task.sleep(for: .seconds(wait.seconds))
    }
}
