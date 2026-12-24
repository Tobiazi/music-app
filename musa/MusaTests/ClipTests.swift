import AVFoundation
import UIKit
import XCTest
@testable import Musa

/// Edge cases of the clip writer, the MPEG-TS reader, the playlist parsers
/// and the lyric artwork.
final class ClipTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        ClipWriter.setH264Refused(false)
        try? FileManager.default.removeItem(at: folder)
    }

    private func filesLeft() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    // MARK: - Clip writer

    private let small = CGSize(width: 160, height: 120)

    func testNoFramesThrowsAndLeavesNoFile() async throws {
        for codec in [ClipWriter.Codec.h264, .jpeg] {
            do {
                _ = try await ClipWriter.write(to: folder.appendingPathComponent("none"), size: small, fps: 10, preferring: codec, fallback: false) { _, _ in false }
                XCTFail("\(codec.rawValue): a clip without frames was returned")
            } catch {}
        }
        XCTAssertEqual(try filesLeft(), [])
    }

    func testOneFrameLastsUntilTheNextWouldStart() async throws {
        for codec in [ClipWriter.Codec.h264, .jpeg] {
            let made = try await ClipWriter.write(to: folder.appendingPathComponent("one"), size: small, fps: 2, preferring: codec, fallback: false) { frame, context in
                guard frame < 1 else { return false }
                context.setFillColor(UIColor.red.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
                return true
            }
            let seconds = try await AVURLAsset(url: made.url).load(.duration).seconds
            XCTAssertEqual(seconds, 0.5, accuracy: 0.05, codec.rawValue)
        }
    }

    /// Stopping while a frame is drawn cancels the writer from one
    /// thread while another appends to it. If AVFoundation raises, the whole
    /// test run stops here.
    func testCancellingWhileFramesAreDrawn() async throws {
        for round in 0..<20 {
            let target = folder.appendingPathComponent("cancel\(round)")
            let size = small
            let task = Task {
                try await ClipWriter.write(to: target, size: size, fps: 30, fallback: false) { frame, _ in
                    Thread.sleep(forTimeInterval: 0.015)
                    return frame < 1000
                }.url
            }
            try await Task.sleep(for: .milliseconds(60 + round * 3))
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("a cancelled clip was returned")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(error)")
            }
        }
        // The writers are cancelled a moment later, off the caller's thread.
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(try filesLeft(), [])
    }

    /// Motion JPEG goes on to the end after a cancellation.
    func testCancelledMotionJPEGStops() async throws {
        let target = folder.appendingPathComponent("cancelled")
        let size = small
        let task = Task {
            try await ClipWriter.write(to: target, size: size, fps: 30, preferring: .jpeg) { frame, _ in
                Thread.sleep(forTimeInterval: 0.01)
                return frame < 150
            }.url
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled clip was made to its end")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testJoiningNothingThrows() async {
        do {
            _ = try await ClipWriter.join([], to: folder.appendingPathComponent("joined"))
            XCTFail("joined nothing")
        } catch {}
    }

    /// The parts are opened side by side, in any order, and joined in theirs.
    func testManyPartsKeepTheirOrder() async throws {
        let colours: [UIColor] = [.red, .green, .blue, .white, .black, .red]
        var parts: [(url: URL, from: Double, to: Double)] = []
        for (index, colour) in colours.enumerated() {
            let made = try await ClipWriter.write(to: folder.appendingPathComponent("part\(index)"), size: small, fps: 10, fallback: false, keyFrameInterval: 1) { frame, context in
                guard frame < 10 else { return false }
                context.setFillColor(colour.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
                return true
            }
            parts.append((made.url, 0, 100))
        }
        let joined = try await ClipWriter.join(parts, to: folder.appendingPathComponent("joined"))
        let asset = AVURLAsset(url: joined)
        let seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, 6, accuracy: 0.2)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for (index, colour) in colours.enumerated() {
            let frame = try await generator.image(at: CMTime(seconds: Double(index) + 0.5, preferredTimescale: 600)).image
            let bytes = try pixels(UIImage(cgImage: frame)).bytes
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            colour.getRed(&red, green: &green, blue: &blue, alpha: nil)
            for (value, wanted) in zip(bytes.prefix(3), [red, green, blue]) {
                XCTAssertEqual(Double(value) / 255, Double(wanted), accuracy: 0.25, "part \(index)")
            }
        }
    }

    // MARK: - MPEG-TS

    private func packet(_ pid: Int, start: Bool, _ body: [UInt8]) -> [UInt8] {
        precondition(body.count <= 184)
        let flags: UInt8 = start ? 0x40 : 0
        var result: [UInt8] = [0x47, flags | UInt8(pid >> 8), UInt8(pid & 0xFF)]
        let room = 184 - body.count
        guard room > 0 else { return result + [0x10] + body }
        result.append(0x30)
        result.append(UInt8(room - 1))
        if room > 1 { result += [0x00] + [UInt8](repeating: 0xFF, count: room - 2) }
        return result + body
    }

    private func stamp(_ value: Int64, _ prefix: UInt8) -> [UInt8] {
        let v = value & 0x1_FFFF_FFFF
        let first = UInt8((v >> 30) & 0x07), third = UInt8((v >> 15) & 0x7F), last = UInt8(v & 0x7F)
        let second = UInt8((v >> 22) & 0xFF), fourth = UInt8((v >> 7) & 0xFF)
        return [(prefix << 4) | (first << 1) | 1, second, (third << 1) | 1, fourth, (last << 1) | 1]
    }

    private let sps: [UInt8] = [0x67, 0x42, 0xC0, 0x0D, 0x11]
    private let pps: [UInt8] = [0x68, 0xCE, 0x3C, 0x81]

    /// A stream with one frame per time, the first a key frame.
    private func stream(times: [(pts: Int64, dts: Int64)], type: UInt8 = 0x1B) -> Data {
        let code: [UInt8] = [0, 0, 0, 1]
        let sps = self.sps, pps = self.pps
        let pat: [UInt8] = [0, 0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xF0, 0x00, 0, 0, 0, 0]
        let pmt: [UInt8] = [0, 0x02, 0xB0, 18, 0, 1, 0xC1, 0, 0, 0xE1, 0x00, 0xF0, 0, type, 0xE1, 0x00, 0xF0, 0, 0, 0, 0, 0]
        var bytes = packet(0, start: true, pat) + packet(0x1000, start: true, pmt)
        for (index, time) in times.enumerated() {
            var payload = code + [0x09, 0xF0]
            if index == 0 {
                payload += code
                payload += sps
                payload += code
                payload += pps
            }
            let kind: UInt8 = index == 0 ? 0x65 : 0x41
            payload += code
            payload += [kind, UInt8(index & 0x7F) | 0x80, 0x11]
            var pes: [UInt8] = [0, 0, 1, 0xE0, 0, 0, 0x80, 0xC0, 10]
            pes += stamp(time.pts, 3)
            pes += stamp(time.dts, 1)
            pes += payload
            bytes += packet(0x100, start: true, pes)
        }
        return Data(bytes)
    }

    func testTransportStreamFrames() throws {
        let data = stream(times: [(6000, 0), (12000, 3000), (9000, 6000)])
        let parsed = try TransportStream.accessUnits(in: data)
        XCTAssertEqual(parsed.units.map(\.pts), [6000, 12000, 9000])
        XCTAssertEqual(parsed.units.map(\.dts), [0, 3000, 6000])
        XCTAssertEqual(parsed.units.map(\.isKey), [true, false, false])
        XCTAssertEqual(parsed.sps, Data(sps))
        XCTAssertEqual(parsed.pps, Data(pps))
        XCTAssertEqual(parsed.units[0].data, Data([0, 0, 0, 3, 0x65, 0x80, 0x11]), "a length instead of the start code, without the delimiter")
        // Junk before the first packet, without a sync byte in it.
        XCTAssertEqual(try TransportStream.accessUnits(in: Data([1, 2, 3]) + data).units.count, 3)
        // The largest times that fit in 33 bits.
        let top: Int64 = (1 << 33) - 1
        XCTAssertEqual(try TransportStream.accessUnits(in: stream(times: [(top, top)])).units[0].pts, top)
    }

    func testBrokenTransportStreamsThrow() throws {
        XCTAssertThrowsError(try TransportStream.accessUnits(in: Data()))
        XCTAssertThrowsError(try TransportStream.accessUnits(in: Data(repeating: 0, count: 1000)))
        XCTAssertThrowsError(try TransportStream.accessUnits(in: Data(repeating: 0x47, count: 1000)))
        XCTAssertThrowsError(try TransportStream.accessUnits(in: Data("<html>403 Forbidden G</html>".utf8)))
        XCTAssertThrowsError(try TransportStream.accessUnits(in: stream(times: [(0, 0)], type: 0x24)), "HEVC")
        let whole = stream(times: [(6000, 0), (9000, 3000)])
        for length in 0..<whole.count { _ = try? TransportStream.accessUnits(in: Data(whole.prefix(length))) }
        // Every byte of the tables and headers as its extremes: no trap.
        for index in 0..<whole.count {
            for value: UInt8 in [0x00, 0x47, 0xFF] {
                var changed = whole
                changed[index] = value
                _ = try? TransportStream.accessUnits(in: changed)
            }
        }
    }

    /// The 33-bit clock starts again at 0 partway.
    func testTimesGoOnWhenTheClockWraps() throws {
        let wrap: Int64 = 1 << 33
        let units = try TransportStream.accessUnits(in: stream(times: [(wrap - 3000, wrap - 6000), (0, wrap - 3000), (3000, 0)])).units
        for (a, b) in zip(units, units.dropFirst()) {
            XCTAssertEqual(b.dts - a.dts, 3000)
            XCTAssertEqual(b.pts - a.pts, 3000)
        }
    }

    func testNALUnits() {
        func units(_ bytes: [UInt8]) -> [[UInt8]] { TransportStream.nalUnits(bytes[...]).map { Array($0) } }
        XCTAssertEqual(units([]), [])
        XCTAssertEqual(units([0, 0]), [])
        XCTAssertEqual(units([0, 0, 1]), [])
        XCTAssertEqual(units([0, 0, 0, 1, 0, 0, 1]), [])
        XCTAssertEqual(units([9, 9, 0, 0, 1, 7, 8, 0, 0, 0, 1, 5]), [[7, 8], [5]])
        XCTAssertEqual(units([0, 0, 1, 7, 0, 0, 3, 1, 0, 0]), [[7, 0, 0, 3, 1]], "an escaped zero run stays")
        let slice = ([1, 2, 3, 0, 0, 1, 6, 4] as [UInt8])[3...]
        XCTAssertEqual(TransportStream.nalUnits(slice).map { Array($0) }, [[6, 4]], "a slice that doesn't start at 0")
    }

    // MARK: - Playlists

    func testOddPlaylists() throws {
        let base = try XCTUnwrap(URL(string: "https://example.com/a/b.m3u8?token=1"))
        XCTAssertTrue(VideoClips.parseSegments("", base: base).isEmpty)
        XCTAssertTrue(VideoClips.parseVariants("<Error>AccessDenied</Error>", base: base).isEmpty)
        let segments = VideoClips.parseSegments("#EXTM3U\r\n#EXTINF:6.006,\r\n#EXT-X-PROGRAM-DATE-TIME:x\r\ns0.ts\r\n\r\n#EXTINF:4\r\n/root.ts?x=1\r\nstray.ts\r\n#EXT-X-ENDLIST", base: base)
        XCTAssertEqual(segments.map(\.url.absoluteString), ["https://example.com/a/s0.ts", "https://example.com/root.ts?x=1"])
        XCTAssertEqual(segments.map(\.duration), [6.006, 4])
        let variants = VideoClips.parseVariants("""
        #EXT-X-STREAM-INF:BANDWIDTH=1
        audio.m3u8
        #EXT-X-STREAM-INF:RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"

        # a comment
        full.m3u8
        """, base: base)
        XCTAssertEqual(variants.map(\.height), [0, 1080])
    }

    // MARK: - Artwork

    private func scene(_ style: LyricArtworkStyle, _ text: String, next: String? = nil, lineStart: Double = 0, scale: Double = 1) -> LyricArtwork.Scene {
        let color = UIColor(red: 0.1, green: 0.05, blue: 0.3, alpha: 1)
        return LyricArtwork.Scene(
            look: LyricArtwork.Look(color: color, palette: [color], cover: nil),
            content: LyricArtwork.Content(previous: nil, current: text, next: next, style: style, lineStart: lineStart, textScale: scale),
            title: "T", artist: "A"
        )
    }

    private func pixels(_ image: UIImage) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let cg = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        return (bytes, cg.width, cg.height)
    }

    func testOddTextAndSizesDraw() throws {
        let texts = [
            "", " ", "♪", "👩‍👩‍👧‍👦🇫🇮🔥", "שלום עולם, זה שיר ארוך מאוד", "مرحبا بالعالم",
            String(repeating: "Superkalifragilistisch", count: 30), String(repeating: "la ", count: 500), "a\u{0301}\u{0302}\u{200B}\u{202E}b",
        ]
        for style in LyricArtworkStyle.allCases {
            for text in texts {
                for scale in [0.6, 1.6] {
                    let image = LyricArtwork.render(scene(style, text, next: text, scale: scale), size: CGSize(width: 200, height: 200))
                    XCTAssertEqual(image.size, CGSize(width: 200, height: 200))
                }
            }
            for size in [CGSize.zero, CGSize(width: 1, height: 1), CGSize(width: 3, height: 400), CGSize(width: -5, height: 7.6)] {
                let image = LyricArtwork.render(scene(style, "Line", next: "Next"), size: size)
                XCTAssertEqual(image.size, CGSize(width: max(size.width.rounded(), 1), height: max(size.height.rounded(), 1)))
            }
        }
    }

    /// A neon still of a line that starts during a flicker is the
    /// dimmed sign, for as long as the line shows. Both times are at the
    /// same point of the hum, the first during a flicker.
    func testNeonStillIsNotTheDimmedSign() throws {
        let size = CGSize(width: 300, height: 300)
        let flicker = try pixels(LyricArtwork.render(scene(.neon, "Neon lights", lineStart: 1.55), size: size)).bytes
        let steady = try pixels(LyricArtwork.render(scene(.neon, "Neon lights", lineStart: 2.55), size: size)).bytes
        let most = zip(flicker, steady).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(most, 3)
    }

    /// Japanese has no spaces, so the whole line counts as one word
    /// and shrinks to the smallest size instead of wrapping.
    func testLinesWithoutSpacesWrapAtALargeSize() throws {
        let side = 600
        let image = LyricArtwork.render(scene(.record, "君の名前を呼ぶ声が聞こえる夜"), size: CGSize(width: side, height: side))
        let (bytes, width, height) = try pixels(image)
        // The line is under the record, white on a dark colour.
        let rows = (430..<height).filter { y in (0..<width).contains { bytes[(y * width + $0) * 4] > 200 } }
        let first = try XCTUnwrap(rows.first), last = try XCTUnwrap(rows.last)
        XCTAssertGreaterThan(last - first, 55, "two lines of large text, not one of small text")
    }

    func testOutgoingAndIntro() throws {
        var content = LyricArtwork.Content(previous: "Old", current: "New", next: "Later", style: .gradient, transition: .fade)
        let old = try XCTUnwrap(LyricArtwork.outgoing(content))
        XCTAssertEqual(old.current, "Old")
        XCTAssertEqual(old.next, "New")
        XCTAssertNil(old.previous)
        XCTAssertFalse(LyricArtwork.hasIntro(old))
        XCTAssertTrue(LyricArtwork.hasIntro(content))
        XCTAssertEqual(LyricArtwork.introFrames(content), 12)
        content.transitionSeconds = 0
        XCTAssertFalse(LyricArtwork.hasIntro(content))
        XCTAssertEqual(LyricArtwork.introFrames(content), 2)
        content.previous = nil
        XCTAssertNil(LyricArtwork.outgoing(content))
    }
}
