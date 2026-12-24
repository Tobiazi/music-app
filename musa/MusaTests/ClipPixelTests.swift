import Accelerate
import UIKit
import XCTest
@testable import Musa

/// The faster drawing of clips against the drawing of version 0.14.3, pixel
/// by pixel. Clips already made on the phone stay in use, so neither the
/// pixels nor `LyricTimeline.key` may change.
final class ClipPixelTests: XCTestCase {
    private let size = CGSize(width: 720, height: 960)

    /// The format that `ClipWriter` draws in.
    private final class Canvas {
        let context: CGContext

        init(_ size: CGSize) {
            context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }

        func draw(_ body: (CGContext) -> Void) {
            UIGraphicsPushContext(context)
            context.saveGState()
            body(context)
            context.restoreGState()
            UIGraphicsPopContext()
        }

        /// The largest difference of any channel of any pixel.
        func difference(_ other: Canvas) -> Int {
            let count = context.bytesPerRow * context.height
            guard memcmp(context.data!, other.context.data!, count) != 0 else { return 0 }
            func floats(_ canvas: Canvas) -> [Float] {
                var result = [Float](repeating: 0, count: count)
                vDSP_vfltu8(canvas.context.data!.assumingMemoryBound(to: UInt8.self), 1, &result, 1, vDSP_Length(count))
                return result
            }
            return Int(vDSP.maximumMagnitude(vDSP.subtract(floats(self), floats(other))))
        }
    }

    private func look(withCover: Bool = true, light: Bool = false) -> LyricArtwork.Look {
        let cover = LyricArtwork.image(size: CGSize(width: 640, height: 640)) { context in
            for x in 0..<16 {
                for y in 0..<16 {
                    UIColor(hue: CGFloat(x * 16 + y) / (light ? 1400 : 256), saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
                    context.fill(CGRect(x: x * 40, y: y * 40, width: 40, height: 40))
                }
            }
        }
        var look = LyricArtwork.look(from: cover)
        if light { look.color = UIColor(red: 0.98, green: 0.85, blue: 0.3, alpha: 1) }
        if !withCover { look.cover = nil }
        return look
    }

    private let texts = [
        "♪", "Short", "The line that is sung just now, and it is long enough to wrap",
        (0..<30).map { "word\($0)" }.joined(separator: " "), "Superkalifragilistischexpialigetisch",
        "ที่นี่มีผู้ใหญ่กี่คน", "君の名前を呼ぶ声が聞こえる夜", "👩‍👩‍👧‍👦🇫🇮🔥 party", "שלום עולם", "",
    ]

    private func scene(_ style: LyricArtworkStyle, _ text: String, after previous: String?, look: LyricArtwork.Look,
                       _ transition: LyricTransition = .fade, scale: Double = 1) -> LyricArtwork.Scene {
        LyricArtwork.Scene(
            look: look,
            content: LyricArtwork.Content(
                previous: previous, current: text, next: "The next line", style: style, lineStart: 47.3,
                textScale: scale, transition: transition, transitionSeconds: 0.6
            ),
            title: "T", artist: "A"
        )
    }

    /// Plain frames of every style, text and size.
    func testPlainFramesAreAsBefore() {
        let canvas = CGRect(origin: .zero, size: size)
        let new = Canvas(size), old = Canvas(size)
        for style in LyricArtworkStyle.allCases {
            for look in [look(), look(withCover: false), look(light: true)] {
                for text in texts {
                    for scale in [0.6, 1, 1.6] {
                        // Without a pool the pictures would pile up until the test ends.
                        autoreleasepool {
                            let scene = scene(style, text, after: nil, look: look, scale: scale)
                            let a = LyricArtwork.prepare(scene, canvas: canvas, tall: true)
                            let b = OldLyricArtwork.prepare(scene, canvas: canvas, tall: true)
                            // The second time is during a flicker of the neon sign.
                            for time in [47.3, 46.55] {
                                new.draw { LyricArtwork.drawFrame(a, time: time, $0) }
                                old.draw { OldLyricArtwork.drawFrame(b, time: time, $0) }
                                XCTAssertLessThanOrEqual(new.difference(old), 1, "\(style.rawValue) \(scale) \(text)")
                            }
                        }
                    }
                }
            }
        }
    }

    /// Each kind of change at several points, at the clip's size and on the
    /// square still of phones without moving artwork.
    func testLineChangesAreAsBefore() {
        let look = look()
        for (size, tall) in [(size, true), (CGSize(width: 400, height: 400), false)] {
            let canvas = CGRect(origin: .zero, size: size)
            let new = Canvas(size), old = Canvas(size)
            for style in LyricArtworkStyle.allCases {
                for transition in LyricTransition.allCases where transition != .cut {
                    for (index, text) in texts.enumerated() {
                        autoreleasepool {
                            let scale = [0.6, 1, 1.6][index % 3]
                            let after = scene(style, text, after: texts[(index + 3) % texts.count], look: look, transition, scale: scale)
                            var before = after
                            before.content = LyricArtwork.outgoing(after.content)!
                            let a = (LyricArtwork.prepare(before, canvas: canvas, tall: tall), LyricArtwork.prepare(after, canvas: canvas, tall: tall))
                            let b = (OldLyricArtwork.prepare(before, canvas: canvas, tall: tall), OldLyricArtwork.prepare(after, canvas: canvas, tall: tall))
                            for progress in [0, 0.1, 0.35, 0.5, 0.9, 1] {
                                let time = 47 + progress * 0.6
                                new.draw { LyricArtwork.drawTransition(from: a.0, to: a.1, progress: progress, time: time, $0) }
                                old.draw { OldLyricArtwork.drawTransition(from: b.0, to: b.1, progress: progress, time: time, $0) }
                                XCTAssertLessThanOrEqual(new.difference(old), 2, "\(style.rawValue) \(transition.rawValue) \(progress) \(text)")
                            }
                        }
                    }
                }
            }
        }
    }

    /// The painter's frames in a row, each on the canvas that holds the one
    /// before, against the same frame on an empty canvas.
    func testFramesInARowAreWholeFrames() {
        let look = look()
        for style in LyricArtworkStyle.allCases {
            let song = LyricTimeline(
                trackID: "1", lines: [.init(start: 3, text: "One line"), .init(start: 3.4, text: "Another soon after"), .init(start: 9, text: "♪")],
                style: style, transition: .push, transitionSeconds: 0.6, duration: 14
            )
            let row = LyricTimelinePainter(timeline: song, look: look, title: "T", artist: "A", size: size)
            let alone = LyricTimelinePainter(timeline: song, look: look, title: "T", artist: "A", size: size)
            let kept = Canvas(size)
            for time in song.frameTimes(of: 0) {
                autoreleasepool {
                    let time = Double(time) / 600
                    kept.draw { row.drawNext(at: time, $0) }
                    let fresh = Canvas(size)
                    fresh.draw { alone.draw(at: time, $0) }
                    XCTAssertEqual(kept.difference(fresh), 0, "\(style.rawValue) at \(time) s")
                }
            }
        }
    }

    /// Clips are found again by this key. A change here makes every kept
    /// clip anew, so raise the version in `key` only when the pixels change.
    func testKeysStayTheSame() {
        func song(_ style: LyricArtworkStyle) -> LyricTimeline {
            LyricTimeline(
                trackID: "t1",
                lines: [.init(start: 4.0, text: "First line here"), .init(start: 9.5, text: "Second line comes"),
                        .init(start: 14.2, text: "♪"), .init(start: 21.0, text: "Last line")],
                style: style, textScale: 1, transition: .rise, transitionSeconds: 0.4, duration: 40
            )
        }
        XCTAssertEqual(song(.gradient).key, "12ae8mkn54t9o")
        XCTAssertEqual(song(.record).key, "1owhphshkfibf")
        XCTAssertEqual(song(.neon).key, "32rj4j93eingk")
        XCTAssertEqual(LockScreenArt.chunkID(song(.record), 1, hasLook: true, options: LockScreenArt.standardOptions), "tl-1owhphshkfibf-1-c-720-h264")
    }
}
