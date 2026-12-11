import Foundation

/// Why a play ended. The raw values match the `end_reason` column in musa-stats.
enum PlaybackEndReason: String, Codable {
    case finished
    case skippedNext = "skipped_next"
    case skippedPrevious = "skipped_prev"
    case stopped
    case error
}

/// A new play attempt. Every `started` event is followed by exactly one `ended`
/// event with the same `playID`.
struct PlaybackStart {
    let playID: UUID
    let track: Track
    let context: PlayContext
    let shuffle: Bool
    let repeatMode: RepeatMode
    /// Nil when the stream couldn't be fetched. The `ended` event then has reason `error`.
    let stream: StreamInfo?
    let outputRoute: OutputRoute
    let network: NetworkKind
    /// Seconds into the track where playback starts.
    let startPosition: Double
    let startedAt: Date
}

struct PlaybackEnd {
    let playID: UUID
    let track: Track
    let reason: PlaybackEndReason
    /// Seconds into the track where playback ended.
    let endPosition: Double
    /// Wall-clock seconds the track was actually playing. Pauses, buffering and seeks don't count.
    let listenedSeconds: Double
    let pausedSeconds: Double
    /// When audio first played. Nil when the track never started.
    let firstAudioAt: Date?
    let endedAt: Date
    let errorMessage: String?
}

/// Events from the player, in order, for the phase 4 play recorder and for reporting to Tidal.
enum PlaybackEvent {
    case started(PlaybackStart)
    case paused(playID: UUID, position: Double, at: Date)
    case resumed(playID: UUID, position: Double, at: Date)
    /// `wasPlaying` tells whether playback continues after the seek.
    case seeked(playID: UUID, from: Double, to: Double, wasPlaying: Bool, at: Date)
    case bufferingStarted(playID: UUID, position: Double, at: Date)
    case bufferingEnded(playID: UUID, position: Double, at: Date)
    case ended(PlaybackEnd)
    /// Where an open play stands now, as if it ended here, so it can be
    /// kept in case Musa is closed before the play ends.
    case checkpoint(PlaybackEnd)

    var playID: UUID {
        switch self {
        case let .started(start): start.playID
        case let .paused(id, _, _), let .resumed(id, _, _): id
        case let .seeked(id, _, _, _, _): id
        case let .bufferingStarted(id, _, _), let .bufferingEnded(id, _, _): id
        case let .ended(end), let .checkpoint(end): end.playID
        }
    }
}

/// Hands each playback event to every subscriber.
@MainActor
final class PlaybackEventHub {
    private var continuations: [UUID: AsyncStream<PlaybackEvent>.Continuation] = [:]

    /// A stream of all events from now on. It ends when the subscriber stops iterating.
    func stream() -> AsyncStream<PlaybackEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: PlaybackEvent.self, bufferingPolicy: .bufferingNewest(1000))
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        continuations[id] = continuation
        return stream
    }

    func send(_ event: PlaybackEvent) {
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }
}
