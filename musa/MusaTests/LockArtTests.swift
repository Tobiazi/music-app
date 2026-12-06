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
