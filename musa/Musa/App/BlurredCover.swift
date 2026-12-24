import SwiftUI
import UIKit

/// A cover blurred once into a picture of about 98 by 98 pixels, for the
/// background of Now Playing. SwiftUI's blur works on the whole screen again
/// whenever something over it moves. After a blur this wide, a small picture
/// scaled up looks the same.
struct BlurredCover {
    let image: UIImage
    /// How big the picture is drawn, in points. It's bigger than the area it
    /// was made for.
    let size: CGSize

    /// The longer side of the cover in the small picture, in pixels.
    private static let pixels: CGFloat = 96

    /// The cover as it looks when it fills `area` and is blurred by `radius` points.
    static func make(from cover: UIImage, filling area: CGSize, radius: CGFloat = 70) -> BlurredCover? {
        guard area.width > 0, area.height > 0, cover.size.width > 0, cover.size.height > 0 else { return nil }
        let fill = max(area.width / cover.size.width, area.height / cover.size.height)
        let full = CGSize(width: cover.size.width * fill, height: cover.size.height * fill)
        let shrink = pixels / max(full.width, full.height)
        let width = max(Int((full.width * shrink).rounded()), 1), height = max(Int((full.height * shrink).rounded()), 1)
        // One transparent pixel around the cover. Without it the outermost
        // pixels repeat when the picture is scaled up, and the edges get
        // brighter than SwiftUI's.
        let columns = width + 2, rows = height + 2
        var bytes = [UInt8](repeating: 0, count: columns * rows * 4)
        let image = bytes.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            // UIKit counts from the top.
            context.translateBy(x: 0, y: CGFloat(rows))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            cover.draw(in: CGRect(x: 1, y: 1, width: width, height: height))
            UIGraphicsPopContext()
            // In small steps, since the compiler gives up on one long expression.
            var pixels = [SIMD4<Float>](repeating: .zero, count: columns * rows)
            for index in pixels.indices {
                for channel in 0..<4 { pixels[index][channel] = Float(buffer[index * 4 + channel]) }
            }
            let sigmaX = Float(radius * CGFloat(width) / full.width)
            let sigmaY = Float(radius * CGFloat(height) / full.height)
            let blurred: [SIMD4<Float>] = CoverBlur.blurred(pixels, width: columns, height: rows, sigmaX: sigmaX, sigmaY: sigmaY)
            for (index, pixel) in blurred.enumerated() {
                for channel in 0..<4 {
                    let value: Float = min(max(pixel[channel], 0), 255)
                    buffer[index * 4 + channel] = UInt8(value.rounded())
                }
            }
            return context.makeImage()
        }
        guard let image else { return nil }
        return BlurredCover(
            image: UIImage(cgImage: image),
            size: CGSize(
                width: full.width * CGFloat(columns) / CGFloat(width),
                height: full.height * CGFloat(rows) / CGFloat(height)
            )
        )
    }

    // MARK: - The last ones

    private struct Key: Equatable {
        let url: URL
        let area: CGSize
    }

    /// The last pictures, newest last. One takes 38 KB.
    @MainActor private static var latest: [(key: Key, picture: BlurredCover)] = []

    @MainActor
    static func kept(_ url: URL, filling area: CGSize) -> BlurredCover? {
        latest.last { $0.key == Key(url: url, area: area) }?.picture
    }

    @MainActor
    static func keep(_ picture: BlurredCover, of url: URL, filling area: CGSize) {
        latest.removeAll { $0.key == Key(url: url, area: area) }
        latest.append((Key(url: url, area: area), picture))
        if latest.count > 8 { latest.removeFirst() }
    }

    /// The picture without waiting: one of the last, or made now from a cover
    /// that's in memory.
    @MainActor
    static func now(_ url: URL, filling area: CGSize) -> BlurredCover? {
        if let hit = kept(url, filling: area) { return hit }
        guard let cover = ImageStore.shared.cached(url), let made = make(from: cover, filling: area) else { return nil }
        keep(made, of: url, filling: area)
        return made
    }
}

/// Fills `area` with the blurred cover. Nothing shows until it's there, and
/// the last cover stays until the next one is.
struct BlurredCoverView: View {
    let url: URL?
    let area: CGSize

    @Environment(NetworkMonitor.self) private var network: NetworkMonitor?
    @State private var picture: BlurredCover?

    init(url: URL?, area: CGSize) {
        self.url = url
        self.area = area
        // So the first frame has it. It takes a few milliseconds the first time.
        _picture = State(initialValue: url.flatMap { BlurredCover.now($0, filling: area) })
    }

    var body: some View {
        Group {
            if let picture {
                Image(uiImage: picture.image)
                    .resizable()
                    .frame(width: picture.size.width, height: picture.size.height)
            } else {
                Color.clear
            }
        }
        .frame(width: area.width, height: area.height)
        .task(id: LoadKey(url: url, width: area.width, height: area.height, isOnline: network?.kind != .offline)) {
            guard let url else {
                picture = nil
                return
            }
            if let hit = BlurredCover.now(url, filling: area) {
                picture = hit
                return
            }
            let cover = await ImageStore.shared.image(for: url, inLine: true)
            guard !Task.isCancelled else { return }
            guard let cover else {
                picture = nil
                return
            }
            let size = area
            let made = await Task.detached(priority: .userInitiated) { BlurredCover.make(from: cover, filling: size) }.value
            // The view may have moved on to another cover meanwhile.
            guard !Task.isCancelled else { return }
            if let made { BlurredCover.keep(made, of: url, filling: size) }
            picture = made
        }
    }

    private struct LoadKey: Hashable {
        let url: URL?
        let width, height: CGFloat
        let isOnline: Bool
    }
}
