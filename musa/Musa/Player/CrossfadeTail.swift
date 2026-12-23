import AVFoundation

/// Plays the end of a track beside the queue player, for a crossfade. It
/// starts muted some seconds ahead and gets in step with the queue player,
/// so the sound can move over to it without a gap: a player that starts
/// only at the fade needs a moment before it's heard.
@MainActor
final class CrossfadeTail {
    let player: AVPlayer
    /// The queue player's item that this one follows.
    let item: AVPlayerItem
    /// True while both play the same moment of the track.
    private(set) var isInStep = false
    private var task: Task<Void, Never>?
    /// How far ahead a jump aims, for the time it takes. Learnt from the last.
    private var lead = 0.2

    /// How far apart the two may be, in seconds.
    static let tolerance = 0.012

    init(url: URL, following item: AVPlayerItem) {
        player = AVPlayer(url: url)
        player.volume = 0
        self.item = item
        task = Task { [weak self] in await self?.follow() }
    }

    /// Seconds that this player is ahead of the queue player.
    var offset: Double { player.currentTime().seconds - item.currentTime().seconds }

    var isPlaying: Bool { player.timeControlStatus == .playing }

    /// Stops changing the speed. The track goes on as it is.
    func letGo() {
        task?.cancel()
        task = nil
        if player.rate != 0, player.rate != 1 { player.rate = 1 }
    }

    func stop() {
        task?.cancel()
        task = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    /// The speed that makes up for `offset`, and for how long.
    static func nudge(for offset: Double) -> (rate: Float, seconds: Double) {
        // At most a quarter faster or slower.
        let seconds = max(abs(offset) / 0.25, 0.2)
        return (Float(1 - offset / seconds), seconds)
    }

    private func follow() async {
        while player.currentItem?.status != .readyToPlay {
            guard !Task.isCancelled, player.currentItem?.status != .failed else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        await jump()
        while !Task.isCancelled {
            // Long enough for the clock to settle after a start or a nudge.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let offset = self.offset
            guard isPlaying, offset.isFinite else {
                isInStep = false
                continue
            }
            if abs(offset) <= Self.tolerance {
                isInStep = true
                continue
            }
            isInStep = false
            if abs(offset) > 1 {
                lead = min(max(lead - offset, 0), 5)
                await jump()
                continue
            }
            let nudge = Self.nudge(for: offset)
            player.rate = nudge.rate
            try? await Task.sleep(for: .seconds(nudge.seconds))
            guard !Task.isCancelled else { return }
            player.rate = 1
        }
    }

    /// Goes to where the queue player is, a little ahead for the time it takes.
    private func jump() async {
        let position = item.currentTime().seconds
        guard position.isFinite, !Task.isCancelled else { return }
        let target = CMTime(seconds: position + lead, preferredTimescale: 600)
        _ = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        guard !Task.isCancelled else { return }
        player.play()
    }
}
