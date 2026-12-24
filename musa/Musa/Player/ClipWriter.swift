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
        case h264, jpeg
    }

    enum Failure: Error {
        case cannotStart(String)
        case failed(String)
    }

    /// Seconds an H.264 clip took besides drawing its frames, for the log.
    struct Spent {
        /// Copying frames into the encoder's buffers.
        var copying = 0.0
        /// Handing the buffers to the encoder.
        var appending = 0.0
        /// Waiting until the encoder takes the next frame.
        var waiting = 0.0
        /// From the last frame until the file is written.
        var finishing = 0.0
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
    /// The context that `draw` gets still holds the frame before, in both
    /// formats, so a frame may draw only what changed.
    /// `spent` is told what an H.264 clip took besides drawing, once it's
    /// written.
    static func write(
        to url: URL, size: CGSize, fps: Int, preferring codec: Codec = .h264, fallback: Bool = true,
        frameTime: ((Int) -> CMTime)? = nil, bitRate: Int = 5_000_000, keyFrameInterval: Int? = nil,
        spent: ((Spent) -> Void)? = nil,
        draw: @escaping (Int, CGContext) -> Bool
    ) async throws -> (url: URL, codec: Codec) {
        let time: (Int) -> CMTime = { frame in
            frameTime?(frame) ?? CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
        }
        if codec != .jpeg, !(h264Refused && fallback) {
            do {
                let file = url.deletingPathExtension().appendingPathExtension("mp4")
                try await writeH264(
                    to: file, size: size, fps: fps, bitRate: bitRate,
                    keyFrameInterval: keyFrameInterval ?? fps * 2, time: time, spent: spent, draw: draw
                )
                return (file, codec)
            } catch {
                try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("mp4"))
                // Cancelled is no failure: the clip isn't wanted any more.
                if error is CancellationError { throw error }
                LockArtLog.note("H.264 failed (\(error))")
                if !fallback { throw error }
                // Only a caller that falls back to Motion JPEG marks H.264 as
                // refused. A lyric part that failed in the background made
                // album covers Motion JPEG, which stands still.
                setH264Refused(true)
            }
        }
        let file = url.deletingPathExtension().appendingPathExtension("mov")
        do {
            try await writeJPEG(to: file, size: size, time: time, draw: draw)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return (file, .jpeg)
    }

    // MARK: - H.264

    /// H.264, which needs the hardware encoder.
    private static func writeH264(
        to url: URL, size: CGSize, fps: Int, bitRate: Int, keyFrameInterval: Int,
        time: @escaping (Int) -> CMTime, spent: ((Spent) -> Void)?, draw: @escaping (Int, CGContext) -> Bool
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = Int(size.width), height = Int(size.height)
        // Frames are drawn here and copied into the encoder's buffers.
        // Blending reads the picture back, which may be slow in those.
        guard let canvas = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw Failure.cannotStart("no bitmap context") }
        // UIKit's top-left origin.
        canvas.translateBy(x: 0, y: size.height)
        canvas.scaleBy(x: 1, y: -1)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoMaxKeyFrameIntervalKey: max(keyFrameInterval, 1),
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        ]
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ]
        // Says that the frames are sRGB, as the still pictures are. Without
        // it a clip is shown lighter than its still. iOS tags its own
        // screen recordings the same way.
        var tagged = settings
        tagged[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: kCVImageBufferTransferFunction_sRGB as String,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        // Settings that can't be used raise an exception below.
        if writer.canApply(outputSettings: tagged, forMediaType: .video) { settings = tagged }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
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

        // Frames are drawn as urgently as the task asked for them.
        let qos: DispatchQoS = switch Task.currentPriority {
        case .high, .userInitiated: .userInitiated
        case .medium: .default
        default: .utility
        }
        let queue = DispatchQueue(label: "Musa clip frames", qos: qos)
        let frames: Int
        var took = Spent()
        // When the last frame was handed over.
        var handed = Date()
        do {
            frames = try await feed(input, of: writer, on: queue) { frame in
                took.waiting += Date().timeIntervalSince(handed)
                // A failed writer has dropped its pool: report why it failed.
                guard writer.status == .writing else { throw Failure.failed(writer.error?.localizedDescription ?? "the writer stopped") }
                UIGraphicsPushContext(canvas)
                canvas.saveGState()
                let more = draw(frame, canvas)
                canvas.restoreGState()
                UIGraphicsPopContext()
                guard more else { return false }
                guard let pool = adaptor.pixelBufferPool else { throw Failure.failed("no pixel buffer pool") }
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                guard let buffer else { throw Failure.failed("no pixel buffer") }
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
                let copyStarted = Date()
                guard copyFrame(canvas, into: buffer) else { throw Failure.failed("no pixel buffer memory") }
                let appendStarted = Date()
                guard adaptor.append(buffer, withPresentationTime: time(frame)) else {
                    throw Failure.failed(writer.error?.localizedDescription ?? "append failed")
                }
                handed = Date()
                took.copying += appendStarted.timeIntervalSince(copyStarted)
                took.appending += handed.timeIntervalSince(appendStarted)
                return true
            }
        } catch {
            // Off this thread: with the encoder held it waits until the phone wakes.
            // On the frames' queue: a writer mustn't be cancelled during an append.
            queue.async { if writer.status == .writing { writer.cancelWriting() } }
            throw error
        }
        // Calls on a writer that failed meanwhile, such as when the phone
        // locked, raise an exception that can't be caught.
        guard writer.status == .writing else {
            throw Failure.failed(writer.error?.localizedDescription ?? "the writer stopped")
        }
        guard frames > 0 else {
            writer.cancelWriting()
            throw Failure.failed("no frames")
        }
        // The last frame lasts until the next one would have started.
        writer.endSession(atSourceTime: time(frames))
        // Finishing waits for the encoder too, which iOS can hold for an
        // hour with the screen off. The file is left then, and made anew.
        writer.finishWriting {}
        let finishing = Date()
        while writer.status == .writing {
            if Date().timeIntervalSince(finishing) > 10 { throw Failure.failed("the encoder didn't finish the file") }
            // Short, as many parts are written one after another.
            try await Task.sleep(for: .milliseconds(4))
        }
        guard writer.status == .completed else { throw Failure.failed(writer.error?.localizedDescription ?? "finish failed") }
        took.finishing = Date().timeIntervalSince(finishing)
        spent?(took)
    }

    /// Hands `input` frames made by `next` as soon as it takes them, until
    /// `next` returns false, and returns how many there were. The encoder
    /// says when it's ready, rather than being asked every few
    /// milliseconds, which iOS stretches in the background. The frames are
    /// made on a queue of their own, off Swift's shared threads.
    ///
    /// Gives up when the encoder takes no frame for 10 s: with the screen
    /// off iOS holds it, until the phone wakes or for minutes.
    private static func feed(
        _ input: AVAssetWriterInput, of writer: AVAssetWriter, on queue: DispatchQueue, _ next: @escaping (Int) throws -> Bool
    ) async throws -> Int {
        let feeding = Feeding()
        let frames: Int = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                feeding.start(continuation)
                input.requestMediaDataWhenReady(on: queue) {
                    while input.isReadyForMoreMediaData {
                        guard let frame = feeding.frame else { return }
                        do {
                            // The pictures drawn for a frame go at once. This
                            // loop runs on while the encoder keeps up.
                            if try autoreleasepool(invoking: { try next(frame) }) {
                                feeding.advance()
                            } else {
                                guard writer.status == .writing else {
                                    throw Failure.failed(writer.error?.localizedDescription ?? "the writer stopped")
                                }
                                input.markAsFinished()
                                feeding.end(.success(frame))
                                return
                            }
                        } catch {
                            feeding.end(.failure(error))
                            return
                        }
                    }
                }
                Task {
                    while let idle = feeding.idleSeconds {
                        // A failed writer stops asking for frames: say why at once.
                        if writer.status == .failed {
                            feeding.end(.failure(Failure.failed(writer.error?.localizedDescription ?? "the writer failed")))
                        } else if idle > 10 {
                            feeding.end(.failure(Failure.failed("the encoder stopped taking frames")))
                        }
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
            }
        } onCancel: {
            // A part no longer wanted stops, and the caller cancels the writer.
            feeding.end(.failure(CancellationError()))
        }
        return frames
    }

    /// The state of `feed`, shared by the frame queue and its watch.
    private final class Feeding: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Int, Error>?
        private var count = 0
        private var progress = Date()

        /// An end that came before the start, such as a cancellation.
        private var early: Result<Int, Error>?
        private var started = false

        func start(_ continuation: CheckedContinuation<Int, Error>) {
            let ended: Result<Int, Error>? = lock.withLock {
                started = true
                if let early { return early }
                self.continuation = continuation
                return nil
            }
            if let ended { continuation.resume(with: ended) }
        }

        /// The next frame's number, or nil once it ended.
        var frame: Int? { lock.withLock { continuation == nil ? nil : count } }

        /// Seconds since the last frame was taken, or nil once it ended.
        var idleSeconds: Double? { lock.withLock { continuation == nil ? nil : Date().timeIntervalSince(progress) } }

        func advance() {
            lock.withLock {
                count += 1
                progress = Date()
            }
        }

        /// Ends it once; later calls do nothing.
        func end(_ result: Result<Int, Error>) {
            let waiting = lock.withLock {
                if !started, early == nil { early = result }
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result)
        }
    }

    /// Copies the drawn frame into a BGRA pixel buffer. False if either has
    /// no memory to copy.
    private static func copyFrame(_ canvas: CGContext, into buffer: CVPixelBuffer) -> Bool {
        guard let from = canvas.data, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let to = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let bytes = min(canvas.width, CVPixelBufferGetWidth(buffer)) * 4
        let rows = min(canvas.height, CVPixelBufferGetHeight(buffer))
        let fromRow = canvas.bytesPerRow, toRow = CVPixelBufferGetBytesPerRow(buffer)
        if fromRow == toRow {
            memcpy(to, from, fromRow * (rows - 1) + bytes)
        } else {
            for row in 0..<rows { memcpy(to + row * toRow, from + row * fromRow, bytes) }
        }
        return true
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
            if Task.isCancelled {
                writer.cancelWriting()
                throw CancellationError()
            }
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
    /// A file opened for joining. The track doesn't hold on to its asset,
    /// so both are kept.
    private struct Source: @unchecked Sendable {
        var asset: AVURLAsset
        var track: AVAssetTrack
        var length: CMTime
    }

    /// One clip from parts of others, one after another, without encoding
    /// again. All parts must be in the same format. `ranges` are seconds
    /// into each source; an end past the source's end stops at its end.
    static func join(_ parts: [(url: URL, from: Double, to: Double)], to target: URL) async throws -> URL {
        guard let first = parts.first else { throw Failure.failed("nothing to join") }
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.cannotStart("no composition track")
        }
        // Opened side by side, and then put in their order.
        let begun = Date()
        var sources = [Source?](repeating: nil, count: parts.count)
        try await withThrowingTaskGroup(of: (Int, Source).self) { group in
            for (index, part) in parts.enumerated() {
                let url = part.url
                group.addTask {
                    let asset = AVURLAsset(url: url)
                    guard let found = try await asset.loadTracks(withMediaType: .video).first else {
                        throw Failure.failed("no video in \(url.lastPathComponent)")
                    }
                    let length = try await asset.load(.duration)
                    return (index, Source(asset: asset, track: found, length: length))
                }
            }
            for try await (index, source) in group { sources[index] = source }
        }
        let loaded = Date()
        var cursor = CMTime.zero
        for (part, source) in zip(parts, sources) {
            guard let source else { continue }
            let start = CMTime(seconds: max(part.from, 0), preferredTimescale: 600)
            let end = CMTimeMinimum(CMTime(seconds: part.to, preferredTimescale: 600), source.length)
            guard start < end else { continue }
            let range = CMTimeRange(start: start, end: end)
            try track.insertTimeRange(range, of: source.track, at: cursor)
            cursor = cursor + range.duration
        }
        withExtendedLifetime(sources) {}
        guard cursor > .zero else { throw Failure.failed("joined clip is empty") }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.cannotStart("no passthrough export")
        }
        let isMovie = first.url.pathExtension == "mov"
        let file = target.deletingPathExtension().appendingPathExtension(isMovie ? "mov" : "mp4")
        try? FileManager.default.removeItem(at: file)
        let exporting = Date()
        try await session.export(to: file, as: isMovie ? .mov : .mp4)
        let seconds = (loaded: loaded.timeIntervalSince(begun), exported: Date().timeIntervalSince(exporting))
        LockArtLog.note("Joined \(parts.count) parts: loaded in \(String(format: "%.1f", seconds.loaded)) s, exported in \(String(format: "%.1f", seconds.exported)) s")
        return file
    }
}
