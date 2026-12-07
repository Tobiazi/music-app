import AVFoundation
import SwiftUI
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

    /// Each style on the accent colours of a few covers, light and dark,
    /// to check the text stays readable.
    func testSaveAccentColoursToLookAt() throws {
        guard let path = ProcessInfo.processInfo.environment["MUSA_FRAMES_DIR"] else {
            throw XCTSkip("MUSA_FRAMES_DIR isn't set")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("accent")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let covers: [(UIColor, UIColor)] = [
            (.systemYellow, .systemOrange), (UIColor(red: 0.05, green: 0.1, blue: 0.3, alpha: 1), .systemBlue),
            (.black, .white), (.systemGreen, UIColor(red: 0.1, green: 0.3, blue: 0.1, alpha: 1)), (.systemRed, .systemPurple),
        ]
        for style in LyricArtworkStyle.allCases {
            let visible = LyricArtwork.stage(for: CGRect(origin: .zero, size: LyricArtwork.clipSize), tall: true).visible
            let width = visible.width / 2, height = visible.height / 2
            let sheet = LyricArtwork.image(size: CGSize(width: (width + 8) * CGFloat(covers.count), height: height)) { context in
                for (index, colours) in covers.enumerated() {
                    let cover = LyricArtwork.image(size: CGSize(width: 320, height: 320)) { inner in
                        colours.0.setFill()
                        inner.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
                        colours.1.setFill()
                        inner.fill(CGRect(x: 0, y: 0, width: 110, height: 320))
                    }
                    var scene = self.scene(style)
                    scene.look = LyricArtwork.look(from: cover)
                    let prepared = LyricArtwork.prepare(scene, canvas: CGRect(origin: .zero, size: LyricArtwork.clipSize), tall: true)
                    let frame = LyricArtwork.image(size: CGSize(width: LyricArtwork.clipSize.width / 2, height: LyricArtwork.clipSize.height / 2)) { inner in
                        inner.cgContext.scaleBy(x: 0.5, y: 0.5)
                        LyricArtwork.drawFrame(prepared, time: 47.3, inner.cgContext)
                    }
                    let x = CGFloat(index) * (width + 8)
                    context.cgContext.saveGState()
                    context.cgContext.clip(to: CGRect(x: x, y: 0, width: width, height: height))
                    frame.draw(at: CGPoint(x: x - visible.minX / 2, y: 0))
                    context.cgContext.restoreGState()
                }
            }
            try XCTUnwrap(sheet.pngData()).write(to: output.appendingPathComponent("\(style.rawValue).png"))
        }
    }

    func testTextIsDarkOnLightAccents() {
        func look(_ colour: UIColor) -> LyricArtwork.Look {
            LyricArtwork.look(from: LyricArtwork.image(size: CGSize(width: 64, height: 64)) { context in
                colour.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            })
        }
        XCTAssertEqual(look(.systemYellow).ink, UIColor(white: 0.08, alpha: 1))
        XCTAssertEqual(look(UIColor(red: 0.05, green: 0.1, blue: 0.4, alpha: 1)).ink, .white)
    }

    func testLyricsAreSavedForDownloads() {
        let id = "test-\(UUID().uuidString)"
        defer { LyricsDisk.remove(id) }
        XCTAssertNil(LyricsDisk.load(id))
        LyricsDisk.save(Lyrics(lrc: "[00:01.50] One\n[00:04.00] Two", text: nil, provider: "P"), for: id)
        XCTAssertEqual(LyricsDisk.load(id)?.lines.map(\.text), ["One", "Two"])
        LyricsDisk.save(nil, for: id)
        XCTAssertEqual(LyricsDisk.load(id)?.isSynced, false, "remembered as without lyrics")
    }

    /// The Live Activity's line with the sung part filled, as a picture,
    /// to check that the fill lines up with a line that wraps.
    @MainActor
    func testSaveLiveActivityLineToLookAt() throws {
        guard let path = ProcessInfo.processInfo.environment["MUSA_FRAMES_DIR"] else {
            throw XCTSkip("MUSA_FRAMES_DIR isn't set")
        }
        var state = LyricsActivityAttributes.ContentState(title: "3 cowboyta", artist: "Skandaali", line: nil, next: nil, isPlaying: true)
        state.karaoke = .fill
        state.lineStart = Date().addingTimeInterval(-2)
        state.lineEnd = Date().addingTimeInterval(2)
        let lines = ["otsaas ilol, tuhlaa kasinolla hillos,/ ja sylkee päälles,", "Short line"]
        let view = VStack(alignment: .leading, spacing: 16) {
            ForEach(lines, id: \.self) { line in
                SungLine(state: { var copy = state; copy.line = line; return copy }(), font: .headline)
            }
        }
        .padding(16)
        .frame(width: 360, alignment: .leading)
        .background(.black)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try XCTUnwrap(image.pngData()).write(to: output.appendingPathComponent("live-activity-line.png"))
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
        let style = LyricArtworkStyle.neon
        let prepared = LyricArtwork.prepare(scene(style), canvas: CGRect(origin: .zero, size: LyricArtwork.clipSize), tall: true)
        let frames = Int((style.loopSeconds * Double(style.framesPerSecond)).rounded())
        let result = try await ClipWriter.write(
            to: folder.appendingPathComponent("neon"), size: LyricArtwork.clipSize, fps: style.framesPerSecond, preferring: .jpeg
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
        var long = moving(.gradient, .fade, lineEnd: 47.3 + 90).content
        XCTAssertLessThanOrEqual(LyricArtwork.introSeconds(long), 30)
        long.lineEnd = nil
        XCTAssertGreaterThan(LyricArtwork.introSeconds(long), 1)
        XCTAssertFalse(LyricArtwork.hasIntro(scene(.gradient).content), "cut")
    }

    func testIntroClipAsH264() async throws {
        let scene = moving(.gradient, .rise)
        let url = try await LockScreenArt.makeIntroClip(scene, at: folder.appendingPathComponent("intro"))
        XCTAssertEqual(url.pathExtension, "mp4")
        try await check(url, width: 1080, height: 1440, seconds: LyricArtwork.introSeconds(scene.content))
    }

    func testIntroClipAsMotionJPEG() async throws {
        ClipWriter.setH264Refused(true)
        defer { ClipWriter.setH264Refused(false) }
        let scene = moving(.record, .fade)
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

    // MARK: - Song timeline

    private func timeline(_ style: LyricArtworkStyle = .gradient, transition: LyricTransition = .rise) -> LyricTimeline {
        LyricTimeline(
            trackID: "t1",
            lines: [
                .init(start: 4.0, text: "First line here"),
                .init(start: 9.5, text: "Second line comes"),
                .init(start: 14.2, text: "♪"),
                .init(start: 21.0, text: "Last line"),
            ],
            style: style, textScale: 1, transition: transition, transitionSeconds: 0.4, duration: 40
        )
    }

    func testTimelineFindsLinesAndChanges() {
        let line = timeline()
        XCTAssertNil(line.index(at: 3.9))
        XCTAssertEqual(line.index(at: 4.0), 0)
        XCTAssertEqual(line.index(at: 14.1), 1)
        XCTAssertEqual(line.index(at: 99), 3)
        XCTAssertEqual(line.content(nil).current, "♪")
        XCTAssertEqual(line.content(nil).next, "First line here")
        XCTAssertEqual(line.content(1).previous, "First line here")
        XCTAssertEqual(line.content(1).next, "♪")
        XCTAssertEqual(line.content(1).lineEnd, 14.2)
        XCTAssertNil(line.upcoming(after: 3))
        XCTAssertEqual(line.upcoming(after: nil)?.current, "First line here")
        // Half the change before the line starts, half after.
        XCTAssertFalse(line.isChanging(at: 9.25))
        XCTAssertTrue(line.isChanging(at: 9.35))
        XCTAssertTrue(line.isChanging(at: 9.65))
        XCTAssertFalse(line.isChanging(at: 9.75))
        XCTAssertFalse(timeline(transition: .cut).isChanging(at: 9.5))
        XCTAssertEqual(line.chunkCount, 3)
        XCTAssertEqual(line.span(of: 0), 0...18)
        XCTAssertEqual(line.span(of: 2), 30...40)
        XCTAssertEqual(line.key, timeline().key, "the same every time")
        XCTAssertNotEqual(line.key, timeline(.neon).key)
    }

    func testTimelineFramesSpeedUpForChanges() {
        for style in LyricArtworkStyle.allCases {
            let line = timeline(style)
            let times = line.frameTimes(of: 0)
            XCTAssertEqual(times.first, 0)
            XCTAssertLessThan(times.last ?? 0, 18 * 600)
            XCTAssertEqual(zip(times, times.dropFirst()).filter { $0 >= $1 }.count, 0, "\(style.rawValue) rises")
            // Every frame in a change is a 30th of a second from the next.
            let change = times.filter { line.isChanging(at: Double($0) / 600) }
            XCTAssertGreaterThanOrEqual(change.count, 2 * 11, "\(style.rawValue): two changes in the first chunk")
            for (a, b) in zip(change, change.dropFirst()) where b - a < 100 {
                XCTAssertEqual(b - a, 20, style.rawValue)
            }
        }
    }

    func testTimelineDrawsTheRightLine() {
        let line = timeline()
        let look = scene(.gradient).look
        let size = CGSize(width: 270, height: 360)
        let painter = LyricTimelinePainter(timeline: line, look: look, title: "T", artist: "A", size: LyricArtwork.clipSize)
        let canvas = CGRect(origin: .zero, size: LyricArtwork.clipSize)
        func alone(_ index: Int?, at time: Double) -> UIImage {
            let prepared = LyricArtwork.prepare(LyricArtwork.Scene(look: look, content: line.content(index), title: "T", artist: "A"),
                                                canvas: canvas, tall: true)
            return LyricArtwork.image(size: size) { context in
                context.cgContext.scaleBy(x: size.width / canvas.width, y: size.height / canvas.height)
                LyricArtwork.drawFrame(prepared, time: time, context.cgContext)
            }
        }
        XCTAssertLessThanOrEqual(difference(painter.image(at: 2, size: size), alone(nil, at: 2)), 3)
        XCTAssertLessThanOrEqual(difference(painter.image(at: 7, size: size), alone(0, at: 7)), 3)
        XCTAssertLessThanOrEqual(difference(painter.image(at: 12, size: size), alone(1, at: 12)), 3)
        XCTAssertGreaterThan(difference(painter.image(at: 9.5, size: size), alone(1, at: 9.5)), 10, "mid-change")
    }

    func testTimelineClipAsH264() async throws {
        let size = CGSize(width: 720, height: 960)
        let url = try await LyricTimeline.makeClip(
            timeline(), chunk: 0, look: scene(.gradient).look, title: "T", artist: "A", size: size, codec: .h264,
            at: folder.appendingPathComponent("chunk")
        )
        XCTAssertEqual(url.pathExtension, "mp4")
        try await check(url, width: 720, height: 960, seconds: 18)
        // The last chunk ends with the track.
        let last = try await LyricTimeline.makeClip(
            timeline(.record), chunk: 2, look: scene(.record).look, title: "T", artist: "A", size: size, codec: .automatic,
            at: folder.appendingPathComponent("last")
        )
        try await check(last, width: 720, height: 960, seconds: 10)
    }

    /// After a seek, a made clip is cut to start partway, without encoding.
    func testTimelineClipIsCutToStartLater() async throws {
        let size = CGSize(width: 720, height: 960)
        let whole = try await LyricTimeline.makeClip(
            timeline(), chunk: 0, look: scene(.gradient).look, title: "T", artist: "A", size: size, codec: .h264,
            at: folder.appendingPathComponent("whole")
        )
        let cut = try await ClipWriter.trim(whole, from: 5.3, to: folder.appendingPathComponent("cut"))
        XCTAssertEqual(cut.pathExtension, "mp4")
        try await check(cut, width: 720, height: 960, seconds: 18 - 5.3)
        // The cut's first frame is the whole clip's frame at 5.3 s.
        func frame(_ url: URL, at seconds: Double) async throws -> UIImage {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            return UIImage(cgImage: try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image)
        }
        let a = try await frame(whole, at: 5.3 + 1)
        let b = try await frame(cut, at: 1)
        XCTAssertLessThanOrEqual(difference(a, b), 24, "same picture, give or take compression")

        ClipWriter.setH264Refused(true)
        defer { ClipWriter.setH264Refused(false) }
        let jpeg = try await LyricTimeline.makeClip(
            timeline(.record), chunk: 1, look: scene(.record).look, title: "T", artist: "A", size: size, codec: .automatic,
            at: folder.appendingPathComponent("jpeg")
        )
        XCTAssertEqual(jpeg.pathExtension, "mov")
        let jpegCut = try await ClipWriter.trim(jpeg, from: 10, to: folder.appendingPathComponent("jpegcut"))
        XCTAssertEqual(jpegCut.pathExtension, "mov")
        try await check(jpegCut, width: 720, height: 960, seconds: 8)
    }

    /// Parts are joined into one clip for the rest of the song, cut to
    /// start partway into the first, without encoding again.
    func testTimelinePartsAreJoined() async throws {
        let size = CGSize(width: 720, height: 960)
        var parts: [URL] = []
        for chunk in 0..<2 {
            parts.append(try await LyricTimeline.makeClip(
                timeline(), chunk: chunk, look: scene(.gradient).look, title: "T", artist: "A", size: size, codec: .h264,
                at: folder.appendingPathComponent("part\(chunk)")
            ))
        }
        let joined = try await ClipWriter.join([(parts[0], 5, 15), (parts[1], 0, 100_000)], to: folder.appendingPathComponent("joined"))
        XCTAssertEqual(joined.pathExtension, "mp4")
        try await check(joined, width: 720, height: 960, seconds: 10 + 18)
        func frame(_ url: URL, at seconds: Double) async throws -> UIImage {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            return UIImage(cgImage: try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image)
        }
        let early = try await frame(joined, at: 1)
        let earlySource = try await frame(parts[0], at: 6)
        XCTAssertLessThanOrEqual(difference(early, earlySource), 24, "the first part, cut")
        let late = try await frame(joined, at: 12)
        let lateSource = try await frame(parts[1], at: 2)
        XCTAssertLessThanOrEqual(difference(late, lateSource), 24, "the second part follows")
    }

    func testMadeClipsAreKeptUpToTheLimit() {
        let now = Date()
        func file(_ name: String, _ age: Double, _ megabytes: Int) -> LockArtStore.StoredFile {
            .init(name: name, date: now.addingTimeInterval(-age), size: megabytes * 1_000_000)
        }
        let files = [
            file("tl-play-0-c-x.mp4", 50, 400),
            file("tl-old-0-c-x.mp4", 30, 40),
            file("tl-old-1-c-x.mp4", 31, 40),
            file("tl-older-0-c-x.mp4", 40, 40),
            file("tl-play-0-c-x-to-3-from-50.mp4", 1, 60),
            file("tl-play-0-c-x-to-3-from-20.mp4", 2, 60),
            file("tl-play-0-c-x-to-3-from-10.mp4", 3, 60),
        ]
        let removed = LockArtStore.toRemove(files, limit: 100_000_000, pinned: ["tl-play"])
        XCTAssertEqual(Set(removed), ["tl-older-0-c-x.mp4", "tl-play-0-c-x-to-3-from-10.mp4"])
        let whileShown = LockArtStore.toRemove(files, limit: 100_000_000, pinned: ["tl-play"], shown: ["tl-play-0-c-x-to-3-from-10"])
        XCTAssertEqual(Set(whileShown), ["tl-older-0-c-x.mp4"], "the clip on show stays")
    }

    func testLoadTimesGiveATypicalDelay() {
        let times = LockScreenArt.LoadTimes()
        XCTAssertEqual(times.typical, 1.8, accuracy: 0.001)
        for seconds in [0.9, 1.1, 1.0, 40, -1] { times.add(seconds) }
        XCTAssertEqual(times.typical, 1.0 + 0.3, accuracy: 0.001)
    }

    func testClipsAsHEVC() async throws {
        let url = try await LockScreenArt.makeIntroClip(
            moving(.gradient, .zoom), options: .init(size: CGSize(width: 720, height: 960), codec: .hevc),
            at: folder.appendingPathComponent("hevc")
        )
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let formats = try await track.load(.formatDescriptions)
        XCTAssertEqual(formats.first.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_HEVC)
        try await check(url, width: 720, height: 960, seconds: LyricArtwork.introSeconds(moving(.gradient, .zoom).content))
    }

    func testTestClipAndStillClip() async throws {
        let url = try await LockScreenTestClip.make(at: folder.appendingPathComponent("test"))
        try await check(url, width: 720, height: 960, seconds: 4)
        XCTAssertEqual(LockScreenTestClip.preview().size, CGSize(width: 720, height: 960))
        let still = try await LockScreenArt.makeStillClip(
            LyricArtwork.preview(scene(.gradient)), options: .init(size: LyricArtwork.clipSize, codec: .automatic),
            at: folder.appendingPathComponent("still")
        )
        try await check(still, width: 720, height: 960, seconds: 1)
    }

    // MARK: - Still pictures

    func testStillTransitionsAndAnimatedImage() {
        let size = CGSize(width: 300, height: 300)
        let scene = moving(.gradient, .rise)
        let start = LyricArtwork.renderTransition(scene, progress: 0, size: size)
        let end = LyricArtwork.renderTransition(scene, progress: 1, size: size)
        var old = scene
        old.content = LyricArtwork.outgoing(scene.content)!
        XCTAssertLessThanOrEqual(difference(start, LyricArtwork.render(old, size: size)), 3)
        XCTAssertLessThanOrEqual(difference(end, LyricArtwork.render(scene, size: size)), 3)
        let animated = LyricArtwork.animatedTransition(scene, size: size)
        let frames = try! XCTUnwrap(animated.images)
        XCTAssertGreaterThan(frames.count, 8)
        XCTAssertGreaterThan(animated.duration, 2)
        XCTAssertNil(LyricArtwork.animatedTransition(self.scene(.gradient), size: size).images, "a cut has nothing to animate")
    }

    // MARK: - Diagnostics and the Live Activity

    func testDiagnosticsNameWhatBlocksMovingArtwork() {
        var diagnostics = LockScreenDiagnostics(
            lowPowerMode: false, reduceMotion: false, videoAutoplay: true, supportsTallArtwork: true, animatedKeys: [], h264Refused: false
        )
        XCTAssertTrue(diagnostics.blockers.isEmpty)
        diagnostics.lowPowerMode = true
        diagnostics.videoAutoplay = false
        XCTAssertEqual(diagnostics.blockers.count, 2)
        XCTAssertTrue(diagnostics.blockers[0].contains("Low Power Mode"))
        XCTAssertTrue(diagnostics.summary.contains("low power on"))
    }

    func testLiveActivityTimesStaySteady() throws {
        let now = Date()
        XCTAssertEqual(LyricsLiveActivity.steady(now, now.addingTimeInterval(0.2)), now.addingTimeInterval(0.2))
        XCTAssertEqual(LyricsLiveActivity.steady(now, now.addingTimeInterval(0.5)), now)
        XCTAssertEqual(LyricsLiveActivity.steady(now, nil), now)
        var state = LyricsActivityAttributes.ContentState(title: "T", artist: "A", line: "L", next: nil, isPlaying: true, cover: nil)
        state.karaoke = .fill
        state.lineStart = now
        state.lineEnd = now.addingTimeInterval(3)
        let data = try JSONEncoder().encode(state)
        XCTAssertLessThan(data.count, 4096)
        XCTAssertEqual(try JSONDecoder().decode(LyricsActivityAttributes.ContentState.self, from: data), state)
    }

    /// Saves the first timeline chunk around a change, and the test clip,
    /// for a person to look at.
    func testSaveTimelineToLookAt() throws {
        guard let path = ProcessInfo.processInfo.environment["MUSA_FRAMES_DIR"] else {
            throw XCTSkip("MUSA_FRAMES_DIR isn't set")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("timeline")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for style in LyricArtworkStyle.allCases {
            let painter = LyricTimelinePainter(timeline: timeline(style), look: scene(style).look, title: "T", artist: "A", size: LyricArtwork.clipSize)
            let times = [3.7, 3.85, 4.0, 4.15, 9.3, 9.45, 9.6, 9.75]
            let visible = LyricArtwork.stage(for: CGRect(origin: .zero, size: LyricArtwork.clipSize), tall: true).visible
            let width = visible.width / 3, height = visible.height / 3
            let sheet = LyricArtwork.image(size: CGSize(width: (width + 8) * CGFloat(times.count), height: height)) { context in
                for (index, time) in times.enumerated() {
                    let frame = painter.image(at: time, size: CGSize(width: LyricArtwork.clipSize.width / 3, height: LyricArtwork.clipSize.height / 3))
                    let x = CGFloat(index) * (width + 8)
                    context.cgContext.saveGState()
                    context.cgContext.clip(to: CGRect(x: x, y: 0, width: width, height: height))
                    frame.draw(at: CGPoint(x: x - visible.minX / 3, y: 0))
                    context.cgContext.restoreGState()
                }
            }
            try XCTUnwrap(sheet.pngData()).write(to: output.appendingPathComponent("\(style.rawValue).png"))
        }
        let test = LyricArtwork.image(size: CGSize(width: 720, height: 960)) { context in
            LockScreenTestClip.draw(frame: 40, of: 120, fps: 30, size: CGSize(width: 720, height: 960), context.cgContext)
        }
        try XCTUnwrap(test.pngData()).write(to: output.appendingPathComponent("test-clip.png"))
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
