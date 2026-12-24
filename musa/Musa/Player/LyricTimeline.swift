import CoreMedia
import UIKit

/// A track's synced lyrics as one timeline, for lock screen clips that hold
/// several lines. Changes from one line to the next play inside the clip,
/// and the lock screen gets a new clip only every `chunkSeconds`.
struct LyricTimeline: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        /// Seconds into the track, with the lyrics offset applied.
        var start: Double
        var text: String
    }

    var trackID: String
    /// In order of time. Empty lines are already shown as "♪".
    var lines: [Line]
    var style: LyricArtworkStyle
    var textScale: Double = 1
    var transition: LyricTransition = .cut
    var transitionSeconds: Double = 0.4
    /// The track's length in seconds.
    var duration: Double

    static let chunkSeconds = 15.0
    /// Seconds each clip goes on past its chunk, so a late hand-over
    /// doesn't loop the clip back to its start.
    static let overlapSeconds = 2.0

    var chunkCount: Int { max(Int((max(duration, 1) / Self.chunkSeconds).rounded(.up)), 1) }

    /// The line sung at `time`, or nil before the first line.
    func index(at time: Double) -> Int? {
        guard let first = lines.first, time >= first.start else { return nil }
        var low = 0, high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].start <= time { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The lines around `index` as the artwork draws them. Before the first
    /// line, a note with the first line coming.
    func content(_ index: Int?) -> LyricArtwork.Content {
        guard let index, lines.indices.contains(index) else {
            return LyricArtwork.Content(
                previous: nil, current: "♪", next: lines.first?.text, style: style, lineStart: 0,
                textScale: textScale, transition: transition, transitionSeconds: transitionSeconds,
                lineEnd: lines.first?.start
            )
        }
        return LyricArtwork.Content(
            previous: index > 0 ? lines[index - 1].text : "♪",
            current: lines[index].text,
            next: lines.indices.contains(index + 1) ? lines[index + 1].text : nil,
            style: style, lineStart: lines[index].start, textScale: textScale,
            transition: transition, transitionSeconds: transitionSeconds,
            lineEnd: lines.indices.contains(index + 1) ? lines[index + 1].start : nil
        )
    }

    /// The lines after `index`, or nil after the last line.
    func upcoming(after index: Int?) -> LyricArtwork.Content? {
        let next = (index ?? -1) + 1
        return lines.indices.contains(next) ? content(next) : nil
    }

    /// Half the change happens before the line starts and half after, so
    /// the new line is halfway in as it's sung.
    var lead: Double { transition == .cut ? 0 : transitionSeconds / 2 }

    /// Whether `time` is during a change from one line to the next.
    func isChanging(at time: Double) -> Bool {
        guard transition != .cut, let index = index(at: time + lead) else { return false }
        return time < lines[index].start + lead
    }

    /// Where chunk `chunk` starts and ends, in seconds into the track.
    func span(of chunk: Int) -> ClosedRange<Double> {
        let start = Double(chunk) * Self.chunkSeconds
        let end = min(start + Self.chunkSeconds + Self.overlapSeconds, max(duration, start + 1))
        return start...max(end, start + 1)
    }

    /// When each frame of a chunk comes, in 600ths of a second from its
    /// start: the style's own rate, and 30 a second during changes.
    func frameTimes(of chunk: Int) -> [Int] {
        let span = span(of: chunk)
        let length = Int(((span.upperBound - span.lowerBound) * 600).rounded())
        let slow = max(600 / style.framesPerSecond, 1)
        let fast = 600 / LyricArtwork.transitionFPS
        var times: [Int] = []
        var t = 0
        while t < length {
            times.append(t)
            let now = span.lowerBound + Double(t) / 600
            // Speeds up just before a change, so it starts on time.
            let soon = isChanging(at: now) || isChanging(at: now + Double(slow) / 600)
            t += soon ? fast : slow
        }
        return times
    }

    /// The same for every launch, unlike `Hasher`, so made clips are found
    /// again after Musa restarts.
    var key: String {
        // Not the duration: the player's may differ a little from the
        // catalogue's, and clips made ahead from that should still be found.
        // v2: the accent colour as background. v3: smaller files.
        // v4: covers without colour give a grey background, and clips are
        // tagged as sRGB. Raise it when
        // the drawing or `LyricArtwork.accent` changes, or clips made
        // before look different from the stills.
        var text = "v4|\(trackID)|\(style.rawValue)|\(textScale)|\(transition.rawValue)|\(transitionSeconds)"
        for line in lines { text += "|\(Int(line.start * 100)):\(line.text)" }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return String(hash, radix: 36)
    }
}

/// Draws a timeline frame by frame, preparing each line once.
final class LyricTimelinePainter {
    let timeline: LyricTimeline
    let look: LyricArtwork.Look
    let title: String
    let artist: String
    let canvas: CGRect
    private var prepared: [Int: LyricArtwork.Prepared] = [:]
    /// Seconds spent so far, for the log: preparing lines, and then in
    /// `drawNext` on frames while a line stays and on frames of a change.
    private(set) var preparing = 0.0
    private(set) var plain = 0.0
    private(set) var changing = 0.0

    init(timeline: LyricTimeline, look: LyricArtwork.Look, title: String, artist: String, size: CGSize) {
        self.timeline = timeline
        self.look = look
        self.title = title
        self.artist = artist
        canvas = CGRect(origin: .zero, size: size)
    }

    private func prepared(_ index: Int?) -> LyricArtwork.Prepared {
        let key = index ?? -1
        if let found = prepared[key] { return found }
        let started = Date()
        let scene = LyricArtwork.Scene(look: look, content: timeline.content(index), title: title, artist: artist)
        // All lines hang on the same neon wall.
        let wall = timeline.style == .neon ? prepared.values.first?.back : nil
        let made = LyricArtwork.prepare(scene, canvas: canvas, tall: true, wall: wall)
        // Lines go by in order, so lines well behind aren't needed again.
        prepared = prepared.filter { $0.key >= key - 2 }
        prepared[key] = made
        preparing += Date().timeIntervalSince(started)
        return made
    }

    /// The frame at `time` seconds into the track.
    func draw(at time: Double, _ cg: CGContext) {
        let shown = timeline.index(at: time + timeline.lead)
        if timeline.isChanging(at: time), let index = shown {
            let start = timeline.lines[index].start - timeline.lead
            LyricArtwork.drawTransition(
                from: prepared(index == 0 ? nil : index - 1), to: prepared(index),
                progress: (time - start) / max(timeline.transitionSeconds, 0.01), time: time, cg
            )
        } else {
            LyricArtwork.drawFrame(prepared(shown), time: time, cg)
        }
    }

    /// The line whose plain frame the clip's canvas holds, or nil before the
    /// first frame and after a frame of a change.
    private var onCanvas: Int?

    /// The next frame of a clip, on a canvas that still holds the last one
    /// this drew. While a line stays, only the part that moves is drawn
    /// again.
    func drawNext(at time: Double, _ cg: CGContext) {
        let started = Date(), preparedBefore = preparing
        let changes = timeline.isChanging(at: time)
        defer {
            let took = Date().timeIntervalSince(started) - (preparing - preparedBefore)
            if changes { changing += took } else { plain += took }
        }
        guard timeline.style != .gradient, !changes else {
            onCanvas = nil
            draw(at: time, cg)
            return
        }
        let shown = timeline.index(at: time + timeline.lead)
        let line = prepared(shown), key = shown ?? -1
        cg.saveGState()
        if onCanvas == key { cg.clip(to: line.moving) }
        LyricArtwork.drawFrame(line, time: time, cg)
        cg.restoreGState()
        onCanvas = key
    }

    func image(at time: Double, size: CGSize? = nil) -> UIImage {
        let size = size ?? canvas.size
        return LyricArtwork.image(size: size) { context in
            context.cgContext.scaleBy(x: size.width / canvas.width, y: size.height / canvas.height)
            draw(at: time, context.cgContext)
        }
    }
}

extension LyricTimeline {
    /// The clip of chunk `chunk`: its 15 seconds and a little more, with
    /// every line and change in them. It plays once.
    static func makeClip(
        _ timeline: LyricTimeline, chunk: Int, look: LyricArtwork.Look, title: String, artist: String,
        size: CGSize, at target: URL
    ) async throws -> URL {
        let painter = LyricTimelinePainter(timeline: timeline, look: look, title: title, artist: artist, size: size)
        let span = timeline.span(of: chunk)
        let times = timeline.frameTimes(of: chunk)
        let end = Int(((span.upperBound - span.lowerBound) * 600).rounded())
        // What the encoder takes besides the drawing, for the log.
        var spent = ClipWriter.Spent()
        let started = Date()
        let url = try await ClipWriter.write(
            to: target, size: size, fps: LyricArtwork.transitionFPS, fallback: false,
            frameTime: { CMTime(value: CMTimeValue($0 < times.count ? times[$0] : end), timescale: 600) },
            // Soft colours and still text need few bits: about 20 MB for a
            // four minute song, a third of what 2 Mbit/s took. A key frame
            // every 12 frames, under a second apart, lets a copy start close
            // to anywhere.
            bitRate: size.width >= 1000 ? 1_200_000 : 600_000, keyFrameInterval: 12,
            spent: { spent = $0 }
        ) { frame, context in
            guard frame < times.count else { return false }
            painter.drawNext(at: span.lowerBound + Double(times[frame]) / 600, context)
            return true
        }.url
        let whole = Date().timeIntervalSince(started)
        let drawing = painter.preparing + painter.plain + painter.changing
        // A part may take under a second, so the shares have two decimals.
        let shares: [(String, Double)] = [
            ("prepared", painter.preparing), ("plain", painter.plain), ("changes", painter.changing),
            ("copied", spent.copying), ("appended", spent.appending), ("waited", spent.waiting), ("finished", spent.finishing),
        ]
        let list = shares.map { "\($0.0) \(String(format: "%.2f", $0.1))" }.joined(separator: ", ")
        LockArtLog.note("Part \(chunk): \(times.count) frames, drawn in \(String(format: "%.1f", drawing)) s of \(String(format: "%.1f", whole)) s (\(list))")
        return url
    }
}

// MARK: - Still pictures that change

extension LyricArtwork {
    /// A square still of the line before giving way to this one, `progress`
    /// from 0 to 1.
    static func renderTransition(_ scene: Scene, progress: Double, size: CGSize) -> UIImage {
        guard let old = outgoing(scene.content), scene.content.transition != .cut else {
            return render(scene, size: size)
        }
        let size = CGSize(width: max(size.width.rounded(), 1), height: max(size.height.rounded(), 1))
        let canvas = CGRect(origin: .zero, size: size)
        var oldScene = scene
        oldScene.content = old
        let from = prepare(oldScene, canvas: canvas, tall: false)
        let to = prepare(scene, canvas: canvas, tall: false)
        return image(size: size) { context in
            drawTransition(from: from, to: to, progress: progress, time: scene.content.lineStart, context.cgContext)
        }
    }
}

