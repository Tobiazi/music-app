import AVFoundation
import CoreMedia
import ImageIO
import UIKit
import UniformTypeIdentifiers
import VideoToolbox

/// Writes frames drawn with UIKit into a short video file for the lock
/// screen's moving artwork.
///
/// H.264 needs the hardware encoder, which iOS may refuse while the app is
/// in the background, as it is with the phone locked. Then the frames are
/// written as Motion JPEG instead: each frame is compressed on the CPU and
/// AVAssetWriter only puts the frames in a QuickTime file.
enum ClipWriter {
    enum Codec: String, Sendable {
        case h264, hevc, jpeg
    }

    enum Failure: Error {
        case cannotStart(String)
        case failed(String)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var refused = false

    /// True after H.264 failed, until the app is in front again. Clips are
    /// then written as Motion JPEG straight away.
    static var h264Refused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return refused
    }

    static func setH264Refused(_ value: Bool) {
        lock.lock()
        refused = value
        lock.unlock()
    }

    /// Draws frame after frame until `draw` returns false, and writes them
    /// at `fps` into a new file at `url`. The file ends in .mp4 for H.264
    /// and .mov for Motion JPEG, so `url` gets the extension set here.
    /// Returns the file's URL and the codec that worked.
    /// With `fallback` false, a failed H.264 try throws instead of
    /// drawing the frames again as Motion JPEG.
    /// `frameTime` gives each frame its own time in the clip, for clips
    /// whose frame rate changes partway. It must keep rising. Without it,
    /// frames are 1/`fps` apart.
    static func write(
        to url: URL, size: CGSize, fps: Int, preferring codec: Codec = .h264, fallback: Bool = true,
        frameTime: ((Int) -> CMTime)? = nil, bitRate: Int = 5_000_000, keyFrameInterval: Int? = nil,
        draw: (Int, CGContext) -> Bool
    ) async throws -> (url: URL, codec: Codec) {
        let time: (Int) -> CMTime = { frame in
            frameTime?(frame) ?? CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
        }
        if codec != .jpeg, !(h264Refused && fallback) {
            do {
                let file = url.deletingPathExtension().appendingPathExtension("mp4")
                try await writeH264(
                    to: file, size: size, fps: fps, hevc: codec == .hevc, bitRate: bitRate,
                    keyFrameInterval: keyFrameInterval ?? fps * 2, time: time, draw: draw
                )
                return (file, codec)
            } catch {
                try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("mp4"))
                setH264Refused(true)
                LockArtLog.note("\(codec == .hevc ? "HEVC" : "H.264") failed (\(error))")
                if !fallback { throw error }
            }
        }
        let file = url.deletingPathExtension().appendingPathExtension("mov")
        try await writeJPEG(to: file, size: size, time: time, draw: draw)
        return (file, .jpeg)
    }

    // MARK: - H.264

    /// H.264, or HEVC with `hevc`. Both need the hardware encoder.
    private static func writeH264(
        to url: URL, size: CGSize, fps: Int, hevc: Bool = false, bitRate: Int, keyFrameInterval: Int,
        time: (Int) -> CMTime, draw: (Int, CGContext) -> Bool
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = Int(size.width), height = Int(size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoMaxKeyFrameIntervalKey: max(keyFrameInterval, 1),
        ]
        if !hevc { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw Failure.cannotStart("can't add the video input") }
        writer.add(input)
        guard writer.startWriting() else { throw Failure.cannotStart(writer.error?.localizedDescription ?? "startWriting") }
        writer.startSession(atSourceTime: .zero)

        var frame = 0
        while true {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw Failure.failed(writer.error?.localizedDescription ?? "writer failed") }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.failed("no pixel buffer pool") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw Failure.failed("no pixel buffer") }
            let more = drawInto(buffer, size: size) { draw(frame, $0) }
            guard more else { break }
            guard adaptor.append(buffer, withPresentationTime: time(frame)) else {
                throw Failure.failed(writer.error?.localizedDescription ?? "append failed")
            }
            frame += 1
        }
        guard frame > 0 else {
            writer.cancelWriting()
            throw Failure.failed("no frames")
        }
        input.markAsFinished()
        // The last frame lasts until the next one would have started.
        writer.endSession(atSourceTime: time(frame))
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.failed(writer.error?.localizedDescription ?? "finish failed") }
    }

    /// Draws into a BGRA pixel buffer with UIKit's top-left origin.
    private static func drawInto(_ buffer: CVPixelBuffer, size: CGSize, _ body: (CGContext) -> Bool) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return false }
        return drawFlipped(context, height: size.height, body)
    }

    private static func drawFlipped(_ context: CGContext, height: CGFloat, _ body: (CGContext) -> Bool) -> Bool {
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        return body(context)
    }

    // MARK: - Motion JPEG

    private static func writeJPEG(to url: URL, size: CGSize, time: (Int) -> CMTime, draw: (Int, CGContext) -> Bool) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = Int(size.width), height = Int(size.height)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_JPEG,
            width: Int32(width), height: Int32(height), extensions: nil, formatDescriptionOut: &format
        )
        guard let format else { throw Failure.cannotStart("no JPEG format description") }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw Failure.cannotStart("can't add the JPEG input") }
        writer.add(input)
        guard writer.startWriting() else { throw Failure.cannotStart(writer.error?.localizedDescription ?? "startWriting") }
        writer.startSession(atSourceTime: .zero)

        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw Failure.cannotStart("no bitmap context") }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        var frame = 0
        while true {
            UIGraphicsPushContext(context)
            let more = draw(frame, context)
            UIGraphicsPopContext()
            guard more else { break }
            guard let image = context.makeImage(), let jpeg = jpegData(image) else { throw Failure.failed("JPEG encoding failed") }
            let start = time(frame)
            let sample = try sampleBuffer(jpeg, format: format, presentation: start, decode: .invalid,
                                          duration: CMTimeSubtract(time(frame + 1), start), isKeyFrame: true)
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw Failure.failed(writer.error?.localizedDescription ?? "writer failed") }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard input.append(sample) else { throw Failure.failed(writer.error?.localizedDescription ?? "append failed") }
            frame += 1
        }
        guard frame > 0 else {
            writer.cancelWriting()
            throw Failure.failed("no frames")
        }
        input.markAsFinished()
        // The last frame lasts until the next one would have started.
        writer.endSession(atSourceTime: time(frame))
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.failed(writer.error?.localizedDescription ?? "finish failed") }
    }

    private static func jpegData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// A sample buffer that holds already compressed bytes, such as a JPEG
    /// image or an H.264 access unit.
    static func sampleBuffer(
        _ bytes: Data, format: CMFormatDescription, frame: Int, fps: Int
    ) throws -> CMSampleBuffer {
        let pts = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
        return try sampleBuffer(bytes, format: format, presentation: pts, decode: .invalid,
                                duration: CMTime(value: 1, timescale: CMTimeScale(fps)), isKeyFrame: true)
    }

    static func sampleBuffer(
        _ bytes: Data, format: CMFormatDescription, presentation: CMTime, decode: CMTime,
        duration: CMTime, isKeyFrame: Bool
    ) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard status == noErr, let block else { throw Failure.failed("block buffer \(status)") }
        status = bytes.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        }
        guard status == noErr else { throw Failure.failed("copy into block buffer \(status)") }

        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: presentation, decodeTimeStamp: decode)
        var size = bytes.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        )
        guard status == noErr, let sample else { throw Failure.failed("sample buffer \(status)") }
        if !isKeyFrame,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_NotSync as String] = true
        }
        return sample
    }
}

extension ClipWriter {
    /// A copy of `source` from `start` seconds to its end, without encoding
    /// again, so it's quick and works with the phone locked. The copy keeps
    /// the source's format and starts on the frame shown at `start`.
    static func trim(_ source: URL, from start: Double, to target: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let length = try await asset.load(.duration)
        let from = CMTime(seconds: max(start, 0), preferredTimescale: 600)
        guard from < length else { throw Failure.failed("trim starts after the end") }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.cannotStart("no passthrough export")
        }
        session.timeRange = CMTimeRange(start: from, end: length)
        let isMovie = source.pathExtension == "mov"
        let file = target.deletingPathExtension().appendingPathExtension(isMovie ? "mov" : "mp4")
        try? FileManager.default.removeItem(at: file)
        try await session.export(to: file, as: isMovie ? .mov : .mp4)
        return file
    }
}

extension ClipWriter {
    /// One clip from parts of others, one after another, without encoding
    /// again. All parts must be in the same format. `ranges` are seconds
    /// into each source; an end past the source's end stops at its end.
    static func join(_ parts: [(url: URL, from: Double, to: Double)], to target: URL) async throws -> URL {
        guard let first = parts.first else { throw Failure.failed("nothing to join") }
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.cannotStart("no composition track")
        }
        var cursor = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part.url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else {
                throw Failure.failed("no video in \(part.url.lastPathComponent)")
            }
            let length = try await asset.load(.duration)
            let start = CMTime(seconds: max(part.from, 0), preferredTimescale: 600)
            let end = CMTimeMinimum(CMTime(seconds: part.to, preferredTimescale: 600), length)
            guard start < end else { continue }
            let range = CMTimeRange(start: start, end: end)
            try track.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
        }
        guard cursor > .zero else { throw Failure.failed("joined clip is empty") }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.cannotStart("no passthrough export")
        }
        let isMovie = first.url.pathExtension == "mov"
        let file = target.deletingPathExtension().appendingPathExtension(isMovie ? "mov" : "mp4")
        try? FileManager.default.removeItem(at: file)
        try await session.export(to: file, as: isMovie ? .mov : .mp4)
        return file
    }
}
