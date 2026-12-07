import AVFoundation
import UIKit
import XCTest
@testable import Musa

/// The lock screen can't be checked from a test, so these check what Musa
/// hands to it: clips that open, have the right shape and length, and
/// frames that decode.
final class LockArtTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func scene(_ style: LyricArtworkStyle) -> LyricArtwork.Scene {
        let cover = LyricArtwork.image(size: CGSize(width: 320, height: 320)) { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 320))
        }
        return LyricArtwork.Scene(
            look: LyricArtwork.look(from: cover),
            content: LyricArtwork.Content(
                previous: "The line before this one", current: "You can say it's just the way you are",
                next: "Make a new excuse, another stupid reason", style: style, lineStart: 47.3
            ),
            title: "Good Luck, Babe!", artist: "Chappell Roan"
        )
    }

    private func check(_ url: URL, width: CGFloat, height: CGFloat, seconds: Double, file: StaticString = #filePath, line: UInt = #line) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, seconds, accuracy: 0.25, "duration of \(url.lastPathComponent)", file: file, line: line)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first, file: file, line: line)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size.width, width, accuracy: 2, file: file, line: line)
        XCTAssertEqual(size.height, height, accuracy: 2, file: file, line: line)
        let generator = AVAssetImageGenerator(asset: asset)
        let (image, _) = try await generator.image(at: CMTime(seconds: min(0.5, seconds / 2), preferredTimescale: 600))
        XCTAssertEqual(CGFloat(image.width), width, accuracy: 2, file: file, line: line)
    }

    func testEveryStyleDrawsStillsAndPreviews() {
        for style in LyricArtworkStyle.allCases {
            let still = LyricArtwork.render(scene(style), size: CGSize(width: 600, height: 600))
            XCTAssertEqual(still.size, CGSize(width: 600, height: 600), style.rawValue)
            let preview = LyricArtwork.preview(scene(style))
            XCTAssertEqual(preview.size.width / preview.size.height, 0.75, accuracy: 0.001, style.rawValue)
        }
    }

    /// Saves three frames of each style, cut to what a phone shows, for a
    /// person to look at. The workflow passes the folder in MUSA_FRAMES_DIR.
    func testSaveFramesToLookAt() throws {
        guard let path = ProcessInfo.processInfo.environment["MUSA_FRAMES_DIR"] else {
            throw XCTSkip("MUSA_FRAMES_DIR isn't set")
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for style in LyricArtworkStyle.allCases {
            let prepared = LyricArtwork.prepare(scene(style), canvas: CGRect(origin: .zero, size: LyricArtwork.clipSize), tall: true)
            let visible = prepared.stage.visible
            let sheet = LyricArtwork.image(size: CGSize(width: visible.width * 3 + 40, height: visible.height)) { context in
                for (index, offset) in [0.0, style.loopSeconds / 3, style.loopSeconds * 2 / 3].enumerated() {
                    let frame = LyricArtwork.image(size: LyricArtwork.clipSize) { inner in
                        LyricArtwork.drawFrame(prepared, time: 47.3 + offset, inner.cgContext)
                    }
                    let x = CGFloat(index) * (visible.width + 20) - visible.minX
                    context.cgContext.saveGState()
                    context.cgContext.clip(to: CGRect(x: CGFloat(index) * (visible.width + 20), y: 0, width: visible.width, height: visible.height))
                    frame.draw(at: CGPoint(x: x, y: 0))
                    context.cgContext.restoreGState()
                }
            }
            try XCTUnwrap(sheet.pngData()).write(to: output.appendingPathComponent("\(style.rawValue).png"))
        }
    }

    func testEveryStyleLoopsInWholeFrames() {
        for style in LyricArtworkStyle.allCases {
            let frames = style.loopSeconds * Double(style.framesPerSecond)
            XCTAssertEqual(frames, frames.rounded(), accuracy: 0.0001, style.rawValue)
            XCTAssertLessThanOrEqual(style.framesPerSecond, 60)
            XCTAssertLessThan(style.loopSeconds, 30)
        }
    }

    func testLyricClipAsH264() async throws {
        let style = LyricArtworkStyle.record
        let prepared = LyricArtwork.prepare(scene(style), canvas: CGRect(origin: .zero, size: LyricArtwork.clipSize), tall: true)
        let frames = Int(style.loopSeconds) * style.framesPerSecond
        let result = try await ClipWriter.write(to: folder.appendingPathComponent("record"), size: LyricArtwork.clipSize, fps: style.framesPerSecond) { frame, context in
            guard frame < frames else { return false }
            LyricArtwork.drawFrame(prepared, time: 47.3 + Double(frame) / Double(style.framesPerSecond), context)
            return true
        }
        XCTAssertEqual(result.codec, .h264)
        try await check(result.url, width: 1080, height: 1440, seconds: style.loopSeconds)
    }

    func testLyricClipAsMotionJPEG() async throws {
        let style = LyricArtworkStyle.messages
        let prepared = LyricArtwork.prepare(scene(style), canvas: CGRect(origin: .zero, size: LyricArtwork.clipSize), tall: true)
        let frames = Int((style.loopSeconds * Double(style.framesPerSecond)).rounded())
        let result = try await ClipWriter.write(
            to: folder.appendingPathComponent("messages"), size: LyricArtwork.clipSize, fps: style.framesPerSecond, preferring: .jpeg
        ) { frame, context in
            guard frame < frames else { return false }
            LyricArtwork.drawFrame(prepared, time: Double(frame) / Double(style.framesPerSecond), context)
            return true
        }
        XCTAssertEqual(result.codec, .jpeg)
        XCTAssertEqual(result.url.pathExtension, "mov")
        try await check(result.url, width: 1080, height: 1440, seconds: style.loopSeconds)
    }

    // MARK: - Line changes

    private func moving(_ style: LyricArtworkStyle, _ transition: LyricTransition, lineEnd: Double? = 50.1) -> LyricArtwork.Scene {
        var result = self.scene(style)
        result.content.transition = transition
        result.content.transitionSeconds = 0.4
        result.content.lineEnd = lineEnd
        return result
    }

    private func pair(_ scene: LyricArtwork.Scene) -> (from: LyricArtwork.Prepared, to: LyricArtwork.Prepared) {
        let canvas = CGRect(origin: .zero, size: LyricArtwork.clipSize)
        var old = scene
        old.content = LyricArtwork.outgoing(scene.content)!
        return (LyricArtwork.prepare(old, canvas: canvas, tall: true), LyricArtwork.prepare(scene, canvas: canvas, tall: true))
    }

    private func pixels(_ image: UIImage) -> [UInt8] {
        let cg = image.cgImage!
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let context = CGContext(data: &bytes, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return bytes
    }

    /// The largest difference of any channel of any pixel.
    private func difference(_ a: UIImage, _ b: UIImage) -> Int {
        zip(pixels(a), pixels(b)).map { abs(Int($0) - Int($1)) }.max() ?? 255
    }

    /// An intro starts on the old line, as the lock screen showed it, and
    /// ends on the new one, so swapping clips doesn't show.
    func testTransitionsStartOnTheOldLineAndEndOnTheNew() {
        let size = CGSize(width: 270, height: 360)
        for style in LyricArtworkStyle.allCases {
            for transition in LyricTransition.allCases where transition != .cut {
                let scene = moving(style, transition)
                let small = scene.content.lineStart
                let (from, to) = pair(scene)
                // Small copies keep the test quick. The neon sign flickers,
                // so frames are taken at a time it doesn't.
                let time = style == .neon ? small - small.truncatingRemainder(dividingBy: 5) + 0.1 : small
                func draw(_ body: @escaping (CGContext) -> Void) -> UIImage {
                    LyricArtwork.image(size: size) { context in
                        context.cgContext.scaleBy(x: size.width / LyricArtwork.clipSize.width, y: size.height / LyricArtwork.clipSize.height)
                        body(context.cgContext)
                    }
                }
                let label = "\(style.rawValue) \(transition.rawValue)"
                let start = draw { LyricArtwork.drawTransition(from: from, to: to, progress: 0, time: time, $0) }
                let old = draw { LyricArtwork.drawFrame(from, time: time, $0) }
                XCTAssertLessThanOrEqual(difference(start, old), 3, label)
                let end = draw { LyricArtwork.drawTransition(from: from, to: to, progress: 1, time: time, $0) }
                let new = draw { LyricArtwork.drawFrame(to, time: time, $0) }
                XCTAssertLessThanOrEqual(difference(end, new), 3, label)
                let middle = draw { LyricArtwork.drawTransition(from: from, to: to, progress: 0.5, time: time, $0) }
                XCTAssertGreaterThan(difference(middle, new), 10, "\(label) moves")
            }
        }
    }

    func testIntroLengthCoversTheLineInWholeLoops() {
        for style in LyricArtworkStyle.allCases {
            let content = moving(style, .rise).content
            let seconds = LyricArtwork.introSeconds(content)
            XCTAssertGreaterThanOrEqual(seconds, 50.1 - 47.3, style.rawValue)
            XCTAssertLessThanOrEqual(seconds, 24 + style.loopSeconds, style.rawValue)
            let loops = seconds / style.loopSeconds
            XCTAssertEqual(loops, loops.rounded(), accuracy: 0.0001, style.rawValue)
            let plan = LyricIntroPlan(content)
            XCTAssertEqual(plan.transitionFrames, 12)
            var last = -1.0
            for frame in 0...plan.frames {
                let time = plan.seconds(at: frame)
                XCTAssertGreaterThan(time, last, "\(style.rawValue) frame \(frame)")
                XCTAssertEqual(time * 600, (time * 600).rounded(), accuracy: 0.001, "\(style.rawValue) frame \(frame) on the 600 grid")
                last = time
            }
            XCTAssertEqual(last, seconds, accuracy: 0.0001)
        }
        var long = moving(.plain, .fade, lineEnd: 47.3 + 90).content
        XCTAssertLessThanOrEqual(LyricArtwork.introSeconds(long), 24)
        long.lineEnd = nil
        XCTAssertGreaterThan(LyricArtwork.introSeconds(long), 1)
        XCTAssertFalse(LyricArtwork.hasIntro(scene(.plain).content), "cut")
    }

    func testIntroClipAsH264() async throws {
        let scene = moving(.plain, .rise)
        let url = try await LockScreenArt.makeIntroClip(scene, at: folder.appendingPathComponent("intro"))
        XCTAssertEqual(url.pathExtension, "mp4")
        try await check(url, width: 1080, height: 1440, seconds: LyricArtwork.introSeconds(scene.content))
    }

    func testIntroClipAsMotionJPEG() async throws {
        ClipWriter.setH264Refused(true)
        defer { ClipWriter.setH264Refused(false) }
        let scene = moving(.messages, .fade)
        let url = try await LockScreenArt.makeIntroClip(scene, at: folder.appendingPathComponent("intro"))
        XCTAssertEqual(url.pathExtension, "mov")
        try await check(url, width: 1080, height: 1440, seconds: LyricArtwork.introSeconds(scene.content))
    }

    /// Saves each transition of each style at four points, for a person to
    /// look at, next to the style sheets.
    func testSaveTransitionsToLookAt() throws {
        guard let path = ProcessInfo.processInfo.environment["MUSA_FRAMES_DIR"] else {
            throw XCTSkip("MUSA_FRAMES_DIR isn't set")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("transitions")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let steps = [0.0, 0.33, 0.66, 1.0]
        for style in LyricArtworkStyle.allCases {
            for transition in LyricTransition.allCases where transition != .cut {
                let (from, to) = pair(moving(style, transition))
                let visible = to.stage.visible
                let scale = 0.5
                let width = visible.width * scale, height = visible.height * scale
                let sheet = LyricArtwork.image(size: CGSize(width: (width + 10) * CGFloat(steps.count) - 10, height: height)) { context in
                    let cg = context.cgContext
                    for (index, progress) in steps.enumerated() {
                        cg.saveGState()
                        let x = CGFloat(index) * (width + 10)
                        cg.clip(to: CGRect(x: x, y: 0, width: width, height: height))
                        cg.translateBy(x: x, y: 0)
                        cg.scaleBy(x: scale, y: scale)
                        cg.translateBy(x: -visible.minX, y: 0)
                        LyricArtwork.drawTransition(from: from, to: to, progress: progress, time: 47.3 + progress * 0.4, cg)
                        cg.restoreGState()
                    }
                }
                try XCTUnwrap(sheet.pngData()).write(to: output.appendingPathComponent("\(style.rawValue)-\(transition.rawValue).png"))
            }
        }
    }

    func testSquareVideoCoverIsCroppedToTall() async throws {
        let square = try await ClipWriter.write(to: folder.appendingPathComponent("square"), size: CGSize(width: 640, height: 640), fps: 25) { frame, context in
            guard frame < 50 else { return false }
            UIColor(hue: CGFloat(frame) / 50, saturation: 0.8, brightness: 0.8, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 640))
            return true
        }
        let tall = try await VideoClips.cropToTall(square.url, to: folder.appendingPathComponent("tall"))
        try await check(tall, width: 480, height: 640, seconds: 2)
    }

    /// Needs an MPEG-TS file like Tidal's music video segments. The workflow
    /// makes one with ffmpeg and passes its path in MUSA_TS_FIXTURE.
    func testTransportStreamBecomesTallClip() async throws {
        guard let path = ProcessInfo.processInfo.environment["MUSA_TS_FIXTURE"] else {
            throw XCTSkip("MUSA_TS_FIXTURE isn't set")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let remuxed = folder.appendingPathComponent("remuxed.mp4")
        try await TransportStream.remuxVideo(data, to: remuxed)
        try await check(remuxed, width: 1280, height: 720, seconds: 6)
        let tall = try await VideoClips.cropToTall(remuxed, to: folder.appendingPathComponent("video"), maxHeight: 1080)
        try await check(tall, width: 540, height: 720, seconds: 6)
    }

    func testPlaylistParsing() {
        let base = URL(string: "https://example.com/a/master.m3u8")!
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=437999,CODECS="mp4a.40.2,avc1.42C00D",RESOLUTION=320x180
        https://example.com/low.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
        mid.m3u8
        """
        let variants = VideoClips.parseVariants(master, base: base)
        XCTAssertEqual(variants.map(\.height), [180, 720])
        XCTAssertEqual(variants[1].url.absoluteString, "https://example.com/a/mid.m3u8")
        let variant = """
        #EXTM3U
        #EXT-X-TARGETDURATION:7
        #EXTINF:6.006,
        https://example.com/s0.ts?Policy=x
        #EXTINF:6.006,
        s1.ts
        """
        let segments = VideoClips.parseSegments(variant, base: base)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].duration, 6.006, accuracy: 0.0001)
        XCTAssertEqual(segments[1].url.absoluteString, "https://example.com/a/s1.ts")
    }

    func testMusicVideoTitlesMatchTracks() {
        XCTAssertEqual(MusicVideo.normalized("Die With A Smile"), MusicVideo.normalized("Die with a Smile (feat. Bruno Mars)"))
        XCTAssertNotEqual(MusicVideo.normalized("Smile"), MusicVideo.normalized("Die With A Smile"))
    }
}
