import UIKit
import XCTest
@testable import Musa

/// Times the work that Musa repeats most, for comparing two versions on the
/// same Mac. Prints lines that start with BENCH. The Musa benchmarks
/// workflow runs these in a Release build.
final class PerfTests: XCTestCase {
    /// The median of `rounds` runs, in milliseconds.
    @discardableResult
    private func bench(_ name: String, rounds: Int = 7, _ body: () -> Void) -> Double {
        var times: [Double] = []
        for _ in 0..<rounds {
            let started = DispatchTime.now().uptimeNanoseconds
            body()
            times.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
        }
        let median = times.sorted()[rounds / 2]
        print("BENCH \(name): \(String(format: "%.4f", median)) ms")
        return median
    }

    private let size = CGSize(width: 720, height: 960)

    private func look() -> LyricArtwork.Look {
        let cover = LyricArtwork.image(size: CGSize(width: 640, height: 640)) { context in
            for x in 0..<16 {
                for y in 0..<16 {
                    UIColor(hue: CGFloat(x * 16 + y) / 256, saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
                    context.fill(CGRect(x: x * 40, y: y * 40, width: 40, height: 40))
                }
            }
        }
        return LyricArtwork.look(from: cover)
    }

    /// A song with a line every four seconds, about as many as on the phone.
    private func timeline(_ style: LyricArtworkStyle) -> LyricTimeline {
        LyricTimeline(
            trackID: "bench",
            lines: (0..<50).map { .init(start: 2.13 + Double($0) * 4, text: "Line \($0) of a song that is long enough to wrap") },
            style: style, transition: .fade, transitionSeconds: 0.6, duration: 210
        )
    }

    private func onCanvas(_ body: (CGContext) -> Void) {
        let context = CGContext(
            data: nil, width: 720, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        context.translateBy(x: 0, y: 960)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        body(context)
        UIGraphicsPopContext()
    }

    func testClipDrawing() {
        let look = look()
        for style in LyricArtworkStyle.allCases {
            let song = timeline(style)
            let canvas = CGRect(origin: .zero, size: size)
            func scene(_ index: Int) -> LyricArtwork.Scene {
                LyricArtwork.Scene(look: look, content: song.content(index), title: "T", artist: "A")
            }
            bench("prepare a line, \(style.rawValue)") {
                _ = LyricArtwork.prepare(scene(3), canvas: canvas, tall: true)
            }
            let from = LyricArtwork.prepare(scene(3), canvas: canvas, tall: true)
            let to = LyricArtwork.prepare(scene(4), canvas: canvas, tall: true)
            onCanvas { cg in
                bench("plain frame, \(style.rawValue)", rounds: 31) { LyricArtwork.drawFrame(to, time: 20, cg) }
                bench("line change frame, \(style.rawValue)", rounds: 31) {
                    LyricArtwork.drawTransition(from: from, to: to, progress: 0.4, time: 18, cg)
                }
                bench("whole part, \(style.rawValue)", rounds: 3) {
                    let painter = LyricTimelinePainter(timeline: song, look: look, title: "T", artist: "A", size: size)
                    let start = song.span(of: 2).lowerBound
                    for time in song.frameTimes(of: 2) { painter.draw(at: start + Double(time) / 600, cg) }
                }
            }
        }
        let song = timeline(.record)
        bench("timeline key", rounds: 31) { _ = song.key }
    }

    /// A whole part as the app makes it, with the encoder and the file.
    func testMakingClips() async throws {
        let look = look()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for style in LyricArtworkStyle.allCases {
            var times: [Double] = []
            for round in 0..<5 {
                let started = DispatchTime.now().uptimeNanoseconds
                _ = try await LyricTimeline.makeClip(
                    timeline(style), chunk: 2, look: look, title: "T", artist: "A", size: size,
                    at: folder.appendingPathComponent("\(style.rawValue)-\(round)")
                )
                times.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            }
            print("BENCH make a clip, \(style.rawValue): \(String(format: "%.0f", times.sorted()[2])) ms")
            // Where the last one's time went, from the app's own log.
            if let line = AppLog.entries.map(\.line).last(where: { $0.contains("Part 2:") }) { print("BENCH log, \(style.rawValue): \(line)") }
        }
    }
}
