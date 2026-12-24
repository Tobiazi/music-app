import AVFoundation
import CoreMedia
import UIKit
import VideoToolbox

/// Turns Tidal's videos into clips the lock screen can show: 3:4, local,
/// and short.
enum VideoClips {
    enum Failure: Error {
        case noVideo
        case unreadable(String)
        case badStream(String)
    }

    // MARK: - Cropping to 3:4

    /// Crops the middle 3:4 part out of a video, up to `maxSeconds` long and
    /// `maxHeight` pixels tall, and writes it as a clip.
    static func cropToTall(
        _ source: URL, to destination: URL, from start: Double = 0, maxSeconds: Double = 30, maxHeight: Int = 1440
    ) async throws -> URL {
        // The frames are read again for the second try, so each try gets its own reader.
        if !ClipWriter.h264Refused {
            do {
                return try await cropToTall(source, to: destination, from: start, maxSeconds: maxSeconds, maxHeight: maxHeight, codec: .h264)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                LockArtLog.note("Cropping with H.264 failed (\(error)), trying Motion JPEG")
                ClipWriter.setH264Refused(true)
                do {
                    return try await cropToTall(source, to: destination, from: start, maxSeconds: maxSeconds, maxHeight: maxHeight, codec: .jpeg)
                } catch {
                    // The source was at fault, not the encoder.
                    ClipWriter.setH264Refused(false)
                    throw error
                }
            }
        }
        return try await cropToTall(source, to: destination, from: start, maxSeconds: maxSeconds, maxHeight: maxHeight, codec: .jpeg)
    }

    private static func cropToTall(
        _ source: URL, to destination: URL, from start: Double, maxSeconds: Double, maxHeight: Int, codec: ClipWriter.Codec
    ) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let (natural, transform, frameRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let shown = natural.applying(transform)
        let width = abs(shown.width), height = abs(shown.height)
        guard width > 0, height > 0 else { throw Failure.noVideo }

        // The largest 3:4 rectangle in the middle of the picture.
        var crop = CGRect(x: 0, y: 0, width: height * 0.75, height: height)
        if crop.width > width {
            crop = CGRect(x: 0, y: 0, width: width, height: width / 0.75)
        }
        crop.origin = CGPoint(x: (width - crop.width) / 2, y: (height - crop.height) / 2)
        let outputHeight = even(min(CGFloat(maxHeight), crop.height))
        let outputSize = CGSize(width: even(outputHeight * 0.75), height: outputHeight)
        let scale = outputSize.height / crop.height

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.unreadable("can't read the video track") }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(start, 0), preferredTimescale: 600),
            duration: CMTime(seconds: maxSeconds, preferredTimescale: 600)
        )
        guard reader.startReading() else { throw Failure.unreadable(reader.error?.localizedDescription ?? "startReading") }

        let fps = Int(min(max(frameRate.rounded(), 1), 60))
        let drawn = CGRect(x: -crop.minX * scale, y: -crop.minY * scale, width: width * scale, height: height * scale)
        let result = try await ClipWriter.write(to: destination, size: outputSize, fps: fps, preferring: codec, fallback: false) { _, context in
            guard let sample = output.copyNextSampleBuffer(),
                  let pixels = CMSampleBufferGetImageBuffer(sample)
            else { return false }
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
            guard let image else { return false }
            context.interpolationQuality = .high
            UIImage(cgImage: image).draw(in: drawn)
            return true
        }
        if reader.status == .failed {
            throw Failure.unreadable(reader.error?.localizedDescription ?? "reading failed")
        }
        return result.url
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        max(2, 2 * (value / 2).rounded(.down))
    }

    // MARK: - Music videos

    /// A part of a music video, cropped to 3:4. Downloads the segments that
    /// cover `start` to `start + seconds` from the variant closest to 720p.
    static func musicVideoClip(playlist: URL, start: Double, seconds: Double, to destination: URL) async throws -> URL {
        let variant = try await variantPlaylist(in: playlist)
        let segments = try await segments(in: variant)
        var picked: [URL] = []
        var firstTime: Double?
        var time = 0.0
        for segment in segments {
            if time + segment.duration > start, time < start + seconds {
                picked.append(segment.url)
                if firstTime == nil { firstTime = time }
            }
            time += segment.duration
        }
        if picked.isEmpty, let last = segments.last {
            picked = [last.url]
            // Tidal's length can be a little longer than the segments: the
            // last one shows from its beginning.
            firstTime = start
        }
        // Downloaded side by side, and then put in their order.
        var downloaded = [Data](repeating: Data(), count: picked.count)
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for (index, url) in picked.enumerated() {
                group.addTask {
                    let (bytes, response) = try await URLSession.uncached.data(from: url)
                    guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { throw Failure.badStream("segment download failed") }
                    return (index, bytes)
                }
            }
            for try await (index, bytes) in group { downloaded[index] = bytes }
        }
        var data = Data()
        for bytes in downloaded { data.append(bytes) }
        let remuxed = destination.deletingLastPathComponent()
            .appendingPathComponent(destination.deletingPathExtension().lastPathComponent + "-source.mp4")
        defer { try? FileManager.default.removeItem(at: remuxed) }
        try await TransportStream.remuxVideo(data, to: remuxed)
        // The remuxed file starts at the first picked segment.
        return try await cropToTall(remuxed, to: destination, from: start - (firstTime ?? 0), maxSeconds: seconds, maxHeight: 1080)
    }

    struct Segment {
        let url: URL
        let duration: Double
    }

    /// The variant of a master playlist closest to 720 pixels tall.
    static func variantPlaylist(in master: URL) async throws -> URL {
        let (data, _) = try await URLSession.uncached.data(from: master)
        let text = String(decoding: data, as: UTF8.self)
        let variants = parseVariants(text, base: master)
        guard !variants.isEmpty else { return master }
        let atLeast720 = variants.filter { $0.height >= 720 }.min { $0.height < $1.height }
        return (atLeast720 ?? variants.max { $0.height < $1.height })!.url
    }

    static func parseVariants(_ text: String, base: URL) -> [(url: URL, height: Int)] {
        var result: [(URL, Int)] = []
        var pendingHeight: Int?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                pendingHeight = 0
                if let range = line.range(of: "RESOLUTION=") {
                    let value = line[range.upperBound...].prefix { $0 != "," }
                    pendingHeight = Int(value.split(separator: "x").last ?? "") ?? 0
                }
            } else if let height = pendingHeight, !line.isEmpty, !line.hasPrefix("#") {
                if let url = URL(string: line, relativeTo: base)?.absoluteURL { result.append((url, height)) }
                pendingHeight = nil
            }
        }
        return result.map { (url: $0.0, height: $0.1) }
    }

    static func segments(in variant: URL) async throws -> [Segment] {
        let (data, _) = try await URLSession.uncached.data(from: variant)
        return parseSegments(String(decoding: data, as: UTF8.self), base: variant)
    }

    static func parseSegments(_ text: String, base: URL) -> [Segment] {
        var result: [Segment] = []
        var duration: Double?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF:") {
                duration = Double(line.dropFirst("#EXTINF:".count).prefix { $0 != "," }) ?? 0
            } else if let value = duration, !line.isEmpty, !line.hasPrefix("#") {
                if let url = URL(string: line, relativeTo: base)?.absoluteURL { result.append(Segment(url: url, duration: value)) }
                duration = nil
            }
        }
        return result
    }
}

/// Reads the H.264 video out of MPEG-TS segments, the format of Tidal's
/// music videos, and writes it to an mp4 file as it is. AVFoundation plays
/// MPEG-TS only as a stream, so the lock screen and AVAssetReader need it
/// moved into mp4 first. Audio is left out.
enum TransportStream {
    struct AccessUnit {
        var pts: Int64
        var dts: Int64
        var data: Data
        var isKey: Bool
    }

    static func remuxVideo(_ stream: Data, to url: URL) async throws {
        let parsed = try accessUnits(in: stream)
        try await write(parsed, to: url)
    }

    // MARK: Packets

    /// The video's PES packets, each holding one access unit, in decode order.
    static func accessUnits(in stream: Data) throws -> (units: [AccessUnit], sps: Data, pps: Data) {
        let bytes = [UInt8](stream)
        guard let start = bytes.firstIndex(of: 0x47) else { throw VideoClips.Failure.badStream("no sync byte") }
        var pmtPID: Int?
        var videoPID: Int?
        var pes: [UInt8] = []
        var packets: [[UInt8]] = []

        var offset = start
        while offset + 188 <= bytes.count {
            guard bytes[offset] == 0x47 else {
                // Lost sync: look for the next packet start.
                offset += 1
                continue
            }
            let packet = bytes[offset..<(offset + 188)]
            offset += 188
            let base = packet.startIndex
            let unitStart = packet[base + 1] & 0x40 != 0
            let pid = Int(packet[base + 1] & 0x1F) << 8 | Int(packet[base + 2])
            let adaptation = (packet[base + 3] >> 4) & 0x3
            var payload = base + 4
            if adaptation == 2 { continue }
            if adaptation == 3 { payload += 1 + Int(packet[base + 4]) }
            guard payload < packet.endIndex else { continue }
            let body = Array(packet[payload...])

            if pid == 0, unitStart {
                pmtPID = programMapPID(body) ?? pmtPID
            } else if let pmt = pmtPID, pid == pmt, unitStart, videoPID == nil {
                videoPID = videoStreamPID(body)
            } else if let video = videoPID, pid == video {
                if unitStart, !pes.isEmpty {
                    packets.append(pes)
                    pes = []
                }
                pes += body
            }
        }
        if !pes.isEmpty { packets.append(pes) }
        guard videoPID != nil else { throw VideoClips.Failure.badStream("no H.264 stream in the program") }

        var sps: Data?
        var pps: Data?
        var units: [AccessUnit] = []
        for packet in packets {
            guard let parsed = parsePES(packet) else { continue }
            // The clock has 33 bits: times are taken near the frame before.
            func near(_ value: Int64, _ other: Int64) -> Int64 {
                value + ((other - value + (1 << 32)) >> 33) * (1 << 33)
            }
            let payload = parsed.2
            let dts = units.last.map { near(parsed.1, $0.dts) } ?? parsed.1
            let pts = near(parsed.0, dts)
            var sample = Data()
            var isKey = false
            for nal in nalUnits(payload) {
                guard let header = nal.first else { continue }
                switch header & 0x1F {
                case 7: if sps == nil { sps = Data(nal) }
                case 8: if pps == nil { pps = Data(nal) }
                case 9: continue
                case 5:
                    isKey = true
                    sample.append(lengthPrefixed(nal))
                default:
                    sample.append(lengthPrefixed(nal))
                }
            }
            guard !sample.isEmpty else { continue }
            // Start at the first key frame, which the parameter sets come before.
            if units.isEmpty, !isKey || sps == nil || pps == nil { continue }
            units.append(AccessUnit(pts: pts, dts: dts, data: sample, isKey: isKey))
        }
        guard let sps, let pps, !units.isEmpty else { throw VideoClips.Failure.badStream("no key frame") }
        return (units, sps, pps)
    }

    private static func programMapPID(_ body: [UInt8]) -> Int? {
        guard let pointer = body.first else { return nil }
        let table = Array(body.dropFirst(1 + Int(pointer)))
        guard table.count >= 8, table[0] == 0 else { return nil }
        let length = Int(table[1] & 0x0F) << 8 | Int(table[2])
        var index = 8
        let end = min(3 + length - 4, table.count)
        while index + 4 <= end {
            let program = Int(table[index]) << 8 | Int(table[index + 1])
            let pid = Int(table[index + 2] & 0x1F) << 8 | Int(table[index + 3])
            if program != 0 { return pid }
            index += 4
        }
        return nil
    }

    private static func videoStreamPID(_ body: [UInt8]) -> Int? {
        guard let pointer = body.first else { return nil }
        let table = Array(body.dropFirst(1 + Int(pointer)))
        guard table.count >= 12, table[0] == 2 else { return nil }
        let length = Int(table[1] & 0x0F) << 8 | Int(table[2])
        let infoLength = Int(table[10] & 0x0F) << 8 | Int(table[11])
        var index = 12 + infoLength
        let end = min(3 + length - 4, table.count)
        while index + 5 <= end {
            let type = table[index]
            let pid = Int(table[index + 1] & 0x1F) << 8 | Int(table[index + 2])
            let esLength = Int(table[index + 3] & 0x0F) << 8 | Int(table[index + 4])
            if type == 0x1B { return pid }
            index += 5 + esLength
        }
        return nil
    }

    private static func parsePES(_ packet: [UInt8]) -> (Int64, Int64, ArraySlice<UInt8>)? {
        guard packet.count > 9, packet[0] == 0, packet[1] == 0, packet[2] == 1 else { return nil }
        let flags = packet[7] >> 6
        let headerLength = Int(packet[8])
        guard flags & 0x2 != 0, packet.count >= 14 else { return nil }
        let pts = timestamp(packet, at: 9)
        let dts = flags == 3 && packet.count >= 19 ? timestamp(packet, at: 14) : pts
        let payloadStart = 9 + headerLength
        guard payloadStart < packet.count else { return nil }
        return (pts, dts, packet[payloadStart...])
    }

    private static func timestamp(_ bytes: [UInt8], at index: Int) -> Int64 {
        let b = bytes[index..<(index + 5)].map(Int64.init)
        return ((b[0] >> 1) & 0x07) << 30 | b[1] << 22 | (b[2] >> 1) << 15 | b[3] << 7 | b[4] >> 1
    }

    /// The NAL units of an Annex B byte stream, without their start codes.
    static func nalUnits(_ payload: ArraySlice<UInt8>) -> [ArraySlice<UInt8>] {
        var starts: [(code: Int, data: Int)] = []
        var index = payload.startIndex
        while index + 3 <= payload.endIndex {
            if payload[index] == 0, payload[index + 1] == 0, payload[index + 2] == 1 {
                starts.append((index, index + 3))
                index += 3
            } else {
                index += 1
            }
        }
        var units: [ArraySlice<UInt8>] = []
        for (number, start) in starts.enumerated() {
            var end = number + 1 < starts.count ? starts[number + 1].code : payload.endIndex
            // A four byte start code leaves a zero at the end of the unit before it.
            while end > start.data, payload[end - 1] == 0 { end -= 1 }
            if end > start.data { units.append(payload[start.data..<end]) }
        }
        return units
    }

    private static func lengthPrefixed(_ nal: ArraySlice<UInt8>) -> Data {
        var length = UInt32(nal.count).bigEndian
        var data = Data(bytes: &length, count: 4)
        data.append(contentsOf: nal)
        return data
    }

    // MARK: Writing

    private static func write(_ parsed: (units: [AccessUnit], sps: Data, pps: Data), to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        var format: CMFormatDescription?
        let status = parsed.sps.withUnsafeBytes { sps in
            parsed.pps.withUnsafeBytes { pps in
                let pointers = [sps.bindMemory(to: UInt8.self).baseAddress!, pps.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [parsed.sps.count, parsed.pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format
                )
            }
        }
        guard status == noErr, let format else { throw VideoClips.Failure.badStream("bad parameter sets (\(status))") }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw VideoClips.Failure.badStream("can't add the video input") }
        writer.add(input)
        guard writer.startWriting() else { throw VideoClips.Failure.badStream(writer.error?.localizedDescription ?? "startWriting") }

        let units = parsed.units
        let base = units.map(\.dts).min() ?? 0
        let firstPTS = units.map(\.pts).min() ?? base
        writer.startSession(atSourceTime: CMTime(value: firstPTS - base, timescale: 90000))
        for (index, unit) in units.enumerated() {
            let next = index + 1 < units.count ? units[index + 1].dts : unit.dts + (index > 0 ? unit.dts - units[index - 1].dts : 3000)
            let sample = try ClipWriter.sampleBuffer(
                unit.data, format: format,
                presentation: CMTime(value: unit.pts - base, timescale: 90000),
                decode: CMTime(value: unit.dts - base, timescale: 90000),
                duration: CMTime(value: max(next - unit.dts, 1), timescale: 90000),
                isKeyFrame: unit.isKey
            )
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw VideoClips.Failure.badStream(writer.error?.localizedDescription ?? "writer failed") }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard input.append(sample) else {
                throw VideoClips.Failure.badStream(writer.error?.localizedDescription ?? "append failed")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw VideoClips.Failure.badStream(writer.error?.localizedDescription ?? "finish failed") }
    }
}
