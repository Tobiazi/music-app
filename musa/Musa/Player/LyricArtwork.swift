import CoreImage
import UIKit

/// How the lyric artwork on the lock screen looks.
enum LyricArtworkStyle: String, CaseIterable, Identifiable, Sendable {
    /// The line in big bold text on one colour, with a slow glow behind it.
    case plain
    /// The blurred cover across the whole lock screen, slowly breathing.
    case blur
    /// Floating patches of the cover's colours behind the line.
    case gradient
    /// The line in huge condensed capitals, with the artist running past.
    case poster
    /// The cover as the label of a turning record, the line under it.
    case record
    /// The line written on the label of a cassette with turning reels.
    case cassette
    /// The lines as chat bubbles from the artist, the next one typing.
    case messages
    /// The cover as a swaying instant photo with the line written under it.
    case polaroid
    /// The line as a glowing neon sign that flickers now and then.
    case neon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plain: "Plain"
        case .blur: "Blur"
        case .gradient: "Gradient"
        case .poster: "Poster"
        case .record: "Record"
        case .cassette: "Cassette"
        case .messages: "Messages"
        case .polaroid: "Polaroid"
        case .neon: "Neon"
        }
    }

    /// The clip's length in seconds. Every movement of the style repeats a
    /// whole number of times in it, so the clip loops without a jump.
    var loopSeconds: Double {
        switch self {
        case .plain, .blur: 8
        case .gradient: 10
        case .poster: 6
        case .record: 3
        case .cassette: 1
        case .messages: 2.4
        case .polaroid: 4
        case .neon: 5
        }
    }

    /// Frames a second. Slow movements need fewer.
    var framesPerSecond: Int {
        switch self {
        case .plain, .blur, .gradient, .neon: 12
        case .poster, .messages, .polaroid: 20
        case .record, .cassette: 24
        }
    }
}

/// Draws the lock screen artwork that shows lyrics, as a still or as the
/// frames of a looping clip.
///
/// The clip is 3:4, the shape the lock screen fills edge to edge. The lock
/// screen cuts off its sides, so the text stays in the middle part that
/// shows on a phone. The still is square and shows whole.
///
/// Movements follow the track's clock, not the clip's, so a record that
/// turns keeps turning smoothly when the next line's clip takes over.
///
/// Nothing here touches the main actor: the system asks for images on a
/// background thread, and clips are drawn on one.
enum LyricArtwork {
    /// The colours and cover of one track. Made once per track.
    struct Look: @unchecked Sendable {
        var color: UIColor
        /// The cover's main colours, strongest first. At least one.
        var palette: [UIColor]
        var cover: UIImage?
        /// The cover at 48 pixels with a Gaussian blur, which drawn large
        /// keeps only soft patches of colour.
        var blurred: UIImage?

        static let fallback = Look(
            color: UIColor(red: 0.16, green: 0.14, blue: 0.24, alpha: 1),
            palette: [UIColor(red: 0.35, green: 0.25, blue: 0.6, alpha: 1), UIColor(red: 0.6, green: 0.2, blue: 0.45, alpha: 1)],
            cover: nil, blurred: nil
        )
    }

    /// The lines to draw. A new value draws a new image.
    struct Content: Equatable, Sendable {
        var previous: String?
        var current: String
        var next: String?
        var style: LyricArtworkStyle
        /// Seconds into the track where the line starts. Movements start
        /// from where they are at that moment.
        var lineStart: Double = 0
        /// How big the lyric text is, 1 being the style's own size.
        var textScale: Double = 1
        /// How the previous line gives way to this one, and in how many seconds.
        var transition: LyricTransition = .cut
        var transitionSeconds: Double = 0.4
        /// Seconds into the track where the next line starts, if one does.
        var lineEnd: Double?
    }

    /// Everything one image or clip needs.
    struct Scene: @unchecked Sendable {
        var look: Look
        var content: Content
        var title: String
        var artist: String
    }

    /// The 3:4 size of a clip, in pixels.
    static let clipSize = CGSize(width: 1080, height: 1440)

    // MARK: - Colour

    /// The cover's strongest colours, deep enough for white text. A cover
    /// without much colour gives its average grey.
    static func look(from cover: UIImage) -> Look {
        let palette = colors(of: cover)
        let color = palette.first ?? Look.fallback.color
        var blurred: UIImage?
        if let image = cover.cgImage {
            let small = Self.image(size: CGSize(width: 48, height: 48)) { _ in
                UIImage(cgImage: image).draw(in: CGRect(x: 0, y: 0, width: 48, height: 48))
            }
            blurred = small
            if let input = small.cgImage.map(CIImage.init(cgImage:)),
               let output = CIFilter(name: "CIGaussianBlur", parameters: [
                   kCIInputImageKey: input.clampedToExtent(), kCIInputRadiusKey: 6,
               ])?.outputImage,
               let soft = CIContext(options: [.useSoftwareRenderer: false]).createCGImage(output, from: input.extent) {
                blurred = UIImage(cgImage: soft)
            }
        }
        return Look(color: color, palette: palette.isEmpty ? Look.fallback.palette : palette, cover: cover, blurred: blurred)
    }

    private static func colors(of cover: UIImage) -> [UIColor] {
        guard let image = cover.cgImage else { return [] }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }

        // Twelve hue buckets, weighted by how colourful each pixel is.
        var buckets = [(weight: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)](repeating: (0, 0, 0, 0), count: 12)
        var average = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0))
        let count = CGFloat(side * side)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = CGFloat(pixels[index]) / 255, g = CGFloat(pixels[index + 1]) / 255, b = CGFloat(pixels[index + 2]) / 255
            average.r += r / count
            average.g += g / count
            average.b += b / count
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
            UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            guard saturation > 0.25, brightness > 0.2, hue.isFinite else { continue }
            let bucket = min(max(Int(hue * 12), 0), 11)
            let weight = saturation * brightness
            buckets[bucket].weight += weight
            buckets[bucket].r += r * weight
            buckets[bucket].g += g * weight
            buckets[bucket].b += b * weight
        }

        let strong = buckets.filter { $0.weight > count * 0.04 }.sorted { $0.weight > $1.weight }.prefix(3)
        var found = strong.map { UIColor(red: $0.r / $0.weight, green: $0.g / $0.weight, blue: $0.b / $0.weight, alpha: 1) }
        if found.isEmpty {
            found = [UIColor(red: average.r, green: average.g, blue: average.b, alpha: 1)]
        }
        return found.map { deepened($0) }
    }

    private static func deepened(_ color: UIColor) -> UIColor {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        return UIColor(
            hue: hue,
            saturation: saturation < 0.12 ? saturation : min(saturation * 1.1, 0.78),
            brightness: min(max(brightness * 0.6, 0.2), 0.4),
            alpha: 1
        )
    }

    private static func adjusted(_ color: UIColor, brightness factor: CGFloat, saturation boost: CGFloat = 1) -> UIColor {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        return UIColor(hue: hue, saturation: min(saturation * boost, 1), brightness: min(max(brightness * factor, 0), 1), alpha: 1)
    }

    // MARK: - Stills and frames

    /// A square still, for the lock screen of a phone without moving artwork.
    static func render(_ scene: Scene, size: CGSize) -> UIImage {
        let size = CGSize(width: max(size.width.rounded(), 1), height: max(size.height.rounded(), 1))
        let prepared = prepare(scene, canvas: CGRect(origin: .zero, size: size), tall: false)
        return image(size: size) { context in
            drawFrame(prepared, time: scene.content.lineStart, context.cgContext)
        }
    }

    /// The first frame of the clip, which the lock screen shows while the
    /// clip loads.
    static func preview(_ scene: Scene) -> UIImage {
        let prepared = prepare(scene, canvas: CGRect(origin: .zero, size: clipSize), tall: true)
        return image(size: clipSize) { context in
            drawFrame(prepared, time: scene.content.lineStart, context.cgContext)
        }
    }

    /// The parts of a frame that stay the same for a whole line, drawn once.
    struct Prepared: @unchecked Sendable {
        var scene: Scene
        var canvas: CGRect
        var stage: Stage
        /// Under the moving parts.
        var back: UIImage?
        /// Over the moving parts.
        var front: UIImage?
        /// A second front for styles that switch between two, such as a neon sign that dims.
        var frontAlternate: UIImage?
        /// A part that moves as a whole, such as a polaroid.
        var piece: UIImage?
        var pieceRect: CGRect = .zero
        /// Where the moving part goes, such as the label of a record.
        var spot: CGRect = .zero
    }

    /// The part of the canvas where text and objects go.
    struct Stage {
        /// The part of the canvas that shows.
        var visible: CGRect
        /// Inside `visible`, between the clock and the player controls.
        var safe: CGRect
        /// The width that sizes are measured against.
        var unit: CGFloat
    }

    static func stage(for canvas: CGRect, tall: Bool) -> Stage {
        if tall {
            // A 3:4 clip fills the lock screen's height, and a phone screen
            // is about 0.46 times as wide as it is tall.
            let width = min(canvas.width, canvas.height * 0.462)
            let visible = CGRect(x: canvas.midX - width / 2, y: canvas.minY, width: width, height: canvas.height)
            let safe = CGRect(
                x: visible.minX + width * 0.07, y: canvas.minY + canvas.height * 0.2,
                width: width * 0.86, height: canvas.height * 0.44
            )
            return Stage(visible: visible, safe: safe, unit: width)
        }
        let side = min(canvas.width, canvas.height)
        let square = CGRect(x: canvas.midX - side / 2, y: canvas.midY - side / 2, width: side, height: side)
        return Stage(visible: square, safe: square.insetBy(dx: side * 0.08, dy: side * 0.08), unit: side)
    }

    static func prepare(_ scene: Scene, canvas: CGRect, tall: Bool) -> Prepared {
        let stage = Self.stage(for: canvas, tall: tall)
        var prepared = Prepared(scene: scene, canvas: canvas, stage: stage)
        let size = canvas.size
        let u = stage.unit
        let safe = stage.safe
        let look = scene.look
        let content = scene.content
        let textScale = content.textScale
        let handwriting = { (size: CGFloat) in UIFont(name: "Noteworthy-Bold", size: size) ?? UIFont.systemFont(ofSize: size, weight: .semibold) }

        switch content.style {
        case .plain, .blur, .gradient:
            prepared.front = image(size: size, opaque: false) { _ in
                drawLines(content, in: safe, unit: u, alignment: content.style == .gradient ? .center : .left)
            }
            if content.style == .plain {
                prepared.back = image(size: size) { context in
                    look.color.setFill()
                    context.fill(canvas)
                }
            }

        case .poster:
            prepared.back = image(size: size) { context in
                look.color.setFill()
                context.fill(canvas)
                let label = NSAttributedString(string: scene.title.uppercased(), attributes: attributes(
                    UIFont.systemFont(ofSize: u * 0.04, weight: .heavy, width: .condensed),
                    color: UIColor(white: 1, alpha: 0.85), kern: u * 0.005, truncates: true
                ))
                draw(label, in: CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: u * 0.06))
                UIColor(white: 1, alpha: 0.85).setFill()
                context.fill(CGRect(x: safe.minX, y: safe.minY + u * 0.07, width: safe.width, height: max(u * 0.006, 1)))
                let box = CGRect(x: safe.minX, y: safe.minY + u * 0.11, width: safe.width, height: max(safe.height - u * 0.26, u * 0.1))
                let line = fitted(content.current.uppercased(), width: box.width, maxHeight: box.height, largest: u * 0.2, smallest: u * 0.08, scale: textScale) { size in
                    attributes(UIFont.systemFont(ofSize: size, weight: .black, width: .condensed), color: .white, lineHeight: 0.86)
                }
                draw(line, in: box)
                context.fill(CGRect(x: safe.minX, y: safe.maxY - u * 0.11, width: safe.width, height: max(u * 0.006, 1)))
            }
            prepared.spot = CGRect(x: stage.visible.minX, y: safe.maxY - u * 0.09, width: stage.visible.width, height: u * 0.07)

        case .record:
            let radius = min(safe.width * 0.48, safe.height * 0.33)
            let center = CGPoint(x: safe.midX, y: safe.minY + radius + u * 0.02)
            prepared.spot = circle(center, radius * 0.4)
            prepared.back = image(size: size) { context in
                let cg = context.cgContext
                look.color.setFill()
                cg.fill(canvas)
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: u * 0.012), blur: u * 0.05, color: UIColor(white: 0, alpha: 0.45).cgColor)
                UIColor(white: 0.06, alpha: 1).setFill()
                cg.fillEllipse(in: circle(center, radius))
                cg.restoreGState()
                cg.setLineWidth(max(u * 0.002, 1))
                for step in 0..<16 {
                    UIColor(white: 1, alpha: step % 4 == 0 ? 0.07 : 0.035).setStroke()
                    cg.strokeEllipse(in: circle(center, radius * (0.42 + CGFloat(step) * 0.036)))
                }
                let top = center.y + radius + u * 0.06
                let box = CGRect(x: safe.minX, y: top, width: safe.width, height: max(safe.maxY - top, u * 0.1))
                let line = fitted(content.current, width: box.width, maxHeight: box.height, largest: u * 0.085, smallest: u * 0.05, scale: textScale) { size in
                    attributes(UIFont.systemFont(ofSize: size, weight: .bold), color: .white, alignment: .center)
                }
                draw(line, in: box)
            }
            // Light on the vinyl stays put while the record turns under it.
            prepared.front = image(size: size, opaque: false) { context in
                let cg = context.cgContext
                cg.setLineWidth(radius * 0.5)
                for start in [CGFloat.pi * 1.1, CGFloat.pi * 0.1] {
                    UIColor(white: 1, alpha: 0.05).setStroke()
                    cg.addArc(center: center, radius: radius * 0.7, startAngle: start, endAngle: start + 0.5, clockwise: false)
                    cg.strokePath()
                }
                look.color.setFill()
                cg.fillEllipse(in: circle(center, u * 0.018))
            }

        case .cassette:
            let width = safe.width
            let height = width * 0.64
            let body = CGRect(x: safe.minX, y: safe.midY - height / 2, width: width, height: height)
            let reelRadius = width * 0.1
            prepared.spot = CGRect(x: body.minX + width * 0.3 - reelRadius, y: body.minY + height * 0.58 - reelRadius,
                                   width: width * 0.4 + reelRadius * 2, height: reelRadius * 2)
            prepared.back = image(size: size) { context in
                let cg = context.cgContext
                look.color.setFill()
                cg.fill(canvas)
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: u * 0.012), blur: u * 0.04, color: UIColor(white: 0, alpha: 0.4).cgColor)
                UIColor(white: 0.13, alpha: 1).setFill()
                UIBezierPath(roundedRect: body, cornerRadius: width * 0.04).fill()
                cg.restoreGState()
                // The paper label with the line on it.
                // The label reaches below the reel window, as on a real tape.
                let label = CGRect(x: body.minX + width * 0.06, y: body.minY + height * 0.07, width: width * 0.88, height: height * 0.72)
                UIColor(red: 0.96, green: 0.93, blue: 0.84, alpha: 1).setFill()
                UIBezierPath(roundedRect: label, cornerRadius: width * 0.02).fill()
                adjusted(look.palette.first ?? look.color, brightness: 2.2, saturation: 1.2).setFill()
                cg.fill(CGRect(x: label.minX, y: label.minY + label.height * 0.08, width: label.width, height: label.height * 0.06))
                let window = CGRect(x: body.minX + width * 0.22, y: body.minY + height * 0.44, width: width * 0.56, height: height * 0.28)
                UIColor(white: 0.08, alpha: 1).setFill()
                UIBezierPath(roundedRect: window, cornerRadius: window.height / 2).fill()
                let text = CGRect(x: label.minX + label.width * 0.05, y: label.minY + label.height * 0.18,
                                  width: label.width * 0.9, height: max(window.minY - label.minY - label.height * 0.2, 1))
                let line = fitted(content.current, width: text.width, maxHeight: text.height, largest: u * 0.07, smallest: u * 0.035, scale: textScale) { size in
                    attributes(handwriting(size), color: UIColor(white: 0.12, alpha: 1), alignment: .center, lineHeight: 0.85)
                }
                let lineHeight = min(Self.height(of: line, width: text.width), text.height)
                draw(line, in: CGRect(x: text.minX, y: text.midY - lineHeight / 2, width: text.width, height: lineHeight))
                // The raised part at the bottom, where the tape meets the head.
                let foot = UIBezierPath()
                foot.move(to: CGPoint(x: body.minX + width * 0.2, y: body.maxY))
                foot.addLine(to: CGPoint(x: body.minX + width * 0.25, y: body.minY + height * 0.84))
                foot.addLine(to: CGPoint(x: body.maxX - width * 0.25, y: body.minY + height * 0.84))
                foot.addLine(to: CGPoint(x: body.maxX - width * 0.2, y: body.maxY))
                foot.close()
                UIColor(white: 0.19, alpha: 1).setFill()
                foot.fill()
                UIColor(white: 0.06, alpha: 1).setFill()
                for x in [0.36, 0.64] {
                    cg.fillEllipse(in: circle(CGPoint(x: body.minX + width * x, y: body.minY + height * 0.92), width * 0.02))
                }
                // Screws.
                UIColor(white: 0.3, alpha: 1).setFill()
                for corner in [CGPoint(x: body.minX + width * 0.03, y: body.minY + height * 0.05),
                               CGPoint(x: body.maxX - width * 0.03, y: body.minY + height * 0.05),
                               CGPoint(x: body.minX + width * 0.03, y: body.maxY - height * 0.06),
                               CGPoint(x: body.maxX - width * 0.03, y: body.maxY - height * 0.06)] {
                    cg.fillEllipse(in: circle(corner, width * 0.012))
                }
            }

        case .messages:
            var dots = CGRect.zero
            prepared.back = image(size: size) { context in
                look.color.setFill()
                context.fill(canvas)
                dots = drawMessages(scene, stage: stage, cg: context.cgContext)
            }
            prepared.spot = dots

        case .polaroid:
            let cardWidth = min(safe.width * 0.92, safe.height * 0.75)
            let inset = cardWidth * 0.055
            let photo = cardWidth - inset * 2
            let captionHeight = cardWidth * 0.26
            let cardSize = CGSize(width: cardWidth, height: inset + photo + captionHeight)
            prepared.back = image(size: size) { context in
                look.color.setFill()
                context.fill(canvas)
            }
            let margin = u * 0.06
            let pieceSize = CGSize(width: cardSize.width + margin * 2, height: cardSize.height + margin * 2)
            prepared.piece = image(size: pieceSize, opaque: false) { context in
                let cg = context.cgContext
                let card = CGRect(x: margin, y: margin * 0.6, width: cardSize.width, height: cardSize.height)
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: u * 0.012), blur: u * 0.04, color: UIColor(white: 0, alpha: 0.4).cgColor)
                UIColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1).setFill()
                cg.fill(card)
                cg.restoreGState()
                let photoRect = CGRect(x: card.minX + inset, y: card.minY + inset, width: photo, height: photo)
                if let cover = look.cover {
                    cover.draw(in: photoRect)
                } else {
                    look.color.setFill()
                    cg.fill(photoRect)
                }
                let caption = CGRect(x: photoRect.minX, y: photoRect.maxY + inset * 0.5, width: photo, height: max(captionHeight - inset, 1))
                let line = fitted(content.current, width: caption.width, maxHeight: caption.height, largest: u * 0.065, smallest: u * 0.032, scale: textScale) { size in
                    attributes(handwriting(size), color: UIColor(white: 0.15, alpha: 1), alignment: .center, lineHeight: 0.9)
                }
                let lineHeight = min(height(of: line, width: caption.width), caption.height)
                draw(line, in: CGRect(x: caption.minX, y: caption.midY - lineHeight / 2, width: caption.width, height: lineHeight))
            }
            prepared.pieceRect = CGRect(x: safe.midX - pieceSize.width / 2, y: safe.midY - pieceSize.height / 2,
                                        width: pieceSize.width, height: pieceSize.height)

        case .neon:
            let tube = adjusted(look.palette.first ?? look.color, brightness: 3, saturation: 1.3)
            prepared.back = image(size: size) { context in
                let cg = context.cgContext
                adjusted(look.color, brightness: 0.35).setFill()
                cg.fill(canvas)
                // A wall lit by the sign.
                radialGlow(tube.withAlphaComponent(0.22), at: CGPoint(x: safe.midX, y: safe.midY), radius: u * 0.75, cg)
            }
            let sign = { (glow: CGFloat, alpha: CGFloat) in
                image(size: size, opaque: false) { context in
                    let cg = context.cgContext
                    let font = { (size: CGFloat) in UIFont(name: "SnellRoundhand-Black", size: size * 1.15) ?? UIFont.systemFont(ofSize: size, weight: .bold) }
                    let line = fitted(content.current, width: safe.width, maxHeight: safe.height * 0.7, largest: u * 0.12, smallest: u * 0.06, scale: textScale) { size in
                        attributes(font(size), color: UIColor(white: 1, alpha: alpha), alignment: .center, lineHeight: 0.95)
                    }
                    let lineHeight = min(height(of: line, width: safe.width), safe.height * 0.7)
                    let rect = CGRect(x: safe.minX, y: safe.midY - lineHeight / 2, width: safe.width, height: lineHeight)
                    cg.saveGState()
                    cg.setShadow(offset: .zero, blur: u * 0.05 * glow, color: tube.cgColor)
                    draw(line, in: rect)
                    cg.setShadow(offset: .zero, blur: u * 0.015 * glow, color: tube.cgColor)
                    draw(line, in: rect)
                    cg.restoreGState()
                }
            }
            prepared.front = sign(1, 1)
            prepared.frontAlternate = sign(0.25, 0.55)
        }
        return prepared
    }

    /// Draws one frame at `time` seconds into the track. With `lines`
    /// false, styles that keep their lines in `front` leave them out.
    static func drawFrame(_ prepared: Prepared, time: Double, _ cg: CGContext, lines: Bool = true) {
        let scene = prepared.scene
        let look = scene.look
        let canvas = prepared.canvas
        let stage = prepared.stage
        let u = stage.unit
        prepared.back?.draw(in: canvas)

        switch scene.content.style {
        case .plain:
            // A soft light going round behind the text.
            let angle = 2 * Double.pi * phase(time, 8)
            let center = CGPoint(x: stage.safe.midX + CGFloat(cos(angle)) * u * 0.25,
                                 y: stage.safe.midY + CGFloat(sin(angle)) * u * 0.3)
            radialGlow(adjusted(look.color, brightness: 1.9).withAlphaComponent(0.55), at: center, radius: u * 0.75, cg)

        case .blur:
            let breathe = 1.25 + 0.07 * CGFloat(sin(2 * Double.pi * phase(time, 8)))
            if let blurred = look.blurred {
                let side = max(canvas.width, canvas.height) * breathe
                let drift = u * 0.03 * CGFloat(cos(2 * Double.pi * phase(time, 8)))
                cg.interpolationQuality = .high
                blurred.draw(in: CGRect(x: canvas.midX - side / 2 + drift, y: canvas.midY - side / 2, width: side, height: side))
            } else {
                look.color.setFill()
                cg.fill(canvas)
            }
            UIColor(white: 0, alpha: 0.28).setFill()
            cg.fill(canvas)

        case .gradient:
            look.color.setFill()
            cg.fill(canvas)
            let colors = look.palette + [adjusted(look.color, brightness: 1.8)]
            for (index, color) in colors.prefix(4).enumerated() {
                let a = 2 * Double.pi * (phase(time, 10) + Double(index) * 0.27)
                let center = CGPoint(
                    x: stage.visible.midX + CGFloat(cos(a)) * stage.visible.width * 0.45,
                    y: stage.safe.midY + CGFloat(sin(2 * a + Double(index))) * canvas.height * 0.25
                )
                radialGlow(adjusted(color, brightness: 1.6).withAlphaComponent(0.8), at: center, radius: u * 0.9, cg)
            }

        case .poster:
            // The artist and title running past, one copy after another.
            let spot = prepared.spot
            let text = NSAttributedString(string: "\(scene.artist) · \(scene.title) · ".uppercased(), attributes: attributes(
                UIFont.systemFont(ofSize: max(spot.height * 0.7, 1), weight: .heavy, width: .condensed),
                color: UIColor(white: 1, alpha: 0.9), kern: u * 0.004
            ))
            let width = max(text.size().width, 1)
            let shift = CGFloat(phase(time, 6)) * width
            cg.saveGState()
            cg.clip(to: spot)
            var x = spot.minX - shift
            while x < spot.maxX {
                text.draw(at: CGPoint(x: x, y: spot.minY))
                x += width
            }
            cg.restoreGState()

        case .record:
            let label = prepared.spot
            let half = label.width / 2
            cg.saveGState()
            cg.addEllipse(in: label)
            cg.clip()
            cg.translateBy(x: label.midX, y: label.midY)
            cg.rotate(by: CGFloat(2 * Double.pi * phase(time, 3)))
            if let cover = look.cover {
                cover.draw(in: CGRect(x: -half, y: -half, width: half * 2, height: half * 2))
            } else {
                adjusted(look.color, brightness: 1.8).setFill()
                cg.fill(CGRect(x: -half, y: -half, width: half * 2, height: half * 2))
                UIColor(white: 1, alpha: 0.5).setFill()
                cg.fill(CGRect(x: -half * 0.1, y: -half, width: half * 0.2, height: half))
            }
            cg.restoreGState()

        case .cassette:
            // Six spokes repeat every sixth of a turn, so a one second clip loops.
            let spot = prepared.spot
            let radius = spot.height / 2
            let angle = CGFloat(2 * Double.pi / 6 * phase(time, 1))
            for center in [CGPoint(x: spot.minX + radius, y: spot.midY), CGPoint(x: spot.maxX - radius, y: spot.midY)] {
                UIColor(red: 0.25, green: 0.18, blue: 0.12, alpha: 1).setFill()
                cg.fillEllipse(in: circle(center, radius * 0.95))
                UIColor(white: 0.92, alpha: 1).setFill()
                cg.fillEllipse(in: circle(center, radius * 0.5))
                cg.saveGState()
                cg.translateBy(x: center.x, y: center.y)
                cg.rotate(by: angle)
                UIColor(white: 0.2, alpha: 1).setFill()
                for spoke in 0..<6 {
                    cg.saveGState()
                    cg.rotate(by: CGFloat(spoke) * .pi / 3)
                    cg.fill(CGRect(x: -radius * 0.05, y: radius * 0.16, width: radius * 0.1, height: radius * 0.28))
                    cg.restoreGState()
                }
                cg.restoreGState()
                UIColor(white: 0.2, alpha: 1).setFill()
                cg.fillEllipse(in: circle(center, radius * 0.14))
            }

        case .messages:
            // Three dots in the typing bubble, rising one after another.
            let spot = prepared.spot
            if spot.width > 0 {
                let dot = u * 0.022
                for index in 0..<3 {
                    let wave = max(sin(2 * Double.pi * (phase(time, 1.2) - Double(index) * 0.15)), 0)
                    let lift = CGFloat(wave) * dot * 0.8
                    UIColor(white: 1, alpha: 0.45 + 0.4 * CGFloat(wave)).setFill()
                    let x = spot.midX + (CGFloat(index) - 1) * dot * 1.8 - dot / 2
                    cg.fillEllipse(in: CGRect(x: x, y: spot.midY - dot / 2 - lift, width: dot, height: dot))
                }
            }

        case .polaroid:
            if let piece = prepared.piece {
                let sway = -0.05 + 0.03 * sin(2 * Double.pi * phase(time, 4))
                let rect = prepared.pieceRect
                cg.saveGState()
                cg.translateBy(x: rect.midX, y: rect.minY + rect.height * 0.1)
                cg.rotate(by: CGFloat(sway))
                piece.draw(in: CGRect(x: -rect.width / 2, y: -rect.height * 0.1, width: rect.width, height: rect.height))
                cg.restoreGState()
            }

        case .neon:
            guard lines else { return }
            // Steady, with a hum, and short flickers twice in five seconds.
            let p = phase(time, 5)
            let flicker = (0.30..<0.32).contains(p) || (0.34..<0.355).contains(p) || (0.78..<0.795).contains(p)
            if flicker {
                prepared.frontAlternate?.draw(in: canvas)
            } else {
                prepared.front?.draw(in: canvas, blendMode: .normal, alpha: CGFloat(neonHum(time)))
            }
            return
        }
        if lines { prepared.front?.draw(in: canvas) }
    }

    // MARK: - Transitions

    /// Frames a second while one line gives way to the next.
    static let transitionFPS = 30

    /// Whether the style keeps its lines in `front`, over the moving parts,
    /// so they can move on their own. The other styles draw the line into
    /// the picture, so the whole picture cross-fades instead.
    static func movesLinesAlone(_ style: LyricArtworkStyle) -> Bool {
        switch style {
        case .plain, .blur, .gradient, .neon: true
        case .poster, .record, .cassette, .messages, .polaroid: false
        }
    }

    /// What showed before `content`: the previous line as the current one,
    /// and this one as the next. Nil for the first line.
    static func outgoing(_ content: Content) -> Content? {
        guard let previous = content.previous else { return nil }
        var old = content
        old.previous = nil
        old.current = previous
        old.next = content.current
        old.transition = .cut
        return old
    }

    /// Whether the clip of `content` opens with the previous line giving way to it.
    static func hasIntro(_ content: Content) -> Bool {
        content.transition != .cut && content.previous != nil && content.transitionSeconds > 0
    }

    /// Transition frames in an intro, at `transitionFPS`.
    static func introFrames(_ content: Content) -> Int {
        max(Int((content.transitionSeconds * Double(transitionFPS)).rounded()), 2)
    }

    /// How long an intro clip is: the transition and the rest of the line,
    /// in whole loops of the style so its movements end where they started.
    static func introSeconds(_ content: Content) -> Double {
        let loop = content.style.loopSeconds
        let transition = Double(introFrames(content)) / Double(transitionFPS)
        let line = max((content.lineEnd ?? content.lineStart + 6) - content.lineStart, 0)
        let wanted = min(max(line + 1, transition + 1), 24)
        return loop * max((wanted / loop).rounded(.up), 1)
    }

    /// Slow at both ends, quick in the middle.
    private static func eased(_ value: Double) -> CGFloat {
        let t = min(max(value, 0), 1)
        return CGFloat(t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2)
    }

    /// One frame of `from` giving way to `to`, `progress` from 0 to 1, at
    /// `time` seconds into the track. The kind of transition is `to`'s.
    static func drawTransition(from: Prepared, to: Prepared, progress: Double, time: Double, _ cg: CGContext) {
        let p = eased(progress)
        let style = to.scene.content.style
        guard movesLinesAlone(style) else {
            // The line is part of the picture: the new picture fades in.
            drawFrame(from, time: time, cg)
            guard p > 0 else { return }
            cg.saveGState()
            cg.setAlpha(p)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            drawFrame(to, time: time, cg)
            cg.endTransparencyLayer()
            cg.restoreGState()
            return
        }

        // The background and its movements are the same for both lines.
        drawFrame(to, time: time, cg, lines: false)
        let canvas = to.canvas
        let box = to.stage.safe
        let u = to.stage.unit
        // The neon sign hums while it changes too. It doesn't flicker then.
        let strength: CGFloat = style == .neon ? CGFloat(neonHum(time)) : 1
        func layer(_ image: UIImage?, dy: CGFloat = 0, scale: CGFloat = 1, alpha: CGFloat) {
            let alpha = alpha * strength
            guard let image, alpha > 0.001 else { return }
            cg.saveGState()
            cg.translateBy(x: box.midX, y: box.midY + dy)
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -box.midX, y: -box.midY)
            image.draw(in: canvas, blendMode: .normal, alpha: min(alpha, 1))
            cg.restoreGState()
        }
        switch to.scene.content.transition {
        case .cut:
            layer(to.front, alpha: 1)
        case .fade:
            layer(from.front, alpha: 1 - p)
            layer(to.front, alpha: p)
        case .rise:
            let distance = u * 0.08
            layer(from.front, dy: -distance * p, alpha: 1 - p)
            layer(to.front, dy: distance * (1 - p), alpha: p)
        case .push:
            // Like a list scrolling up, kept between the clock and the controls.
            let distance = box.height * 0.6
            cg.saveGState()
            cg.clip(to: box.insetBy(dx: -u * 0.2, dy: -u * 0.12))
            layer(from.front, dy: -distance * p, alpha: 1 - p * p)
            layer(to.front, dy: distance * (1 - p), alpha: min(p * 2, 1))
            cg.restoreGState()
        case .zoom:
            layer(from.front, scale: 1 + 0.15 * p, alpha: 1 - p)
            layer(to.front, scale: 0.85 + 0.15 * p, alpha: p)
        }
    }

    /// The first frame of an intro clip: the previous line, as it showed.
    static func introPreview(_ scene: Scene) -> UIImage {
        guard let old = outgoing(scene.content) else { return preview(scene) }
        let canvas = CGRect(origin: .zero, size: clipSize)
        var oldScene = scene
        oldScene.content = old
        let from = prepare(oldScene, canvas: canvas, tall: true)
        let to = prepare(scene, canvas: canvas, tall: true)
        return image(size: clipSize) { context in
            drawTransition(from: from, to: to, progress: 0, time: scene.content.lineStart, context.cgContext)
        }
    }

    /// How bright the neon sign is at `time`, between flickers.
    private static func neonHum(_ time: Double) -> Double {
        0.94 + 0.06 * sin(2 * Double.pi * phase(time, 0.5))
    }

    /// From 0 up to 1, how far `time` is into the current `period`.
    private static func phase(_ time: Double, _ period: Double) -> Double {
        guard period > 0, time.isFinite else { return 0 }
        let value = time.truncatingRemainder(dividingBy: period) / period
        return value < 0 ? value + 1 : value
    }

    private static func radialGlow(_ color: UIColor, at center: CGPoint, radius: CGFloat, _ cg: CGContext) {
        let colors = [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
        cg.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    /// The current line in big bold text and the next one dimmed below it,
    /// centred in `box` as a block.
    private static func drawLines(_ content: Content, in box: CGRect, unit u: CGFloat, alignment: NSTextAlignment) {
        let width = box.width
        let current = fitted(content.current, width: width, maxHeight: box.height * 0.75, largest: u * 0.1, smallest: u * 0.06, scale: content.textScale) { size in
            attributes(UIFont.systemFont(ofSize: size, weight: .bold), color: .white, alignment: alignment, shadow: u)
        }
        var next: NSAttributedString?
        if let text = content.next, !text.isEmpty {
            next = fitted(text, width: width, maxHeight: box.height * 0.22, largest: u * 0.055, smallest: u * 0.042, scale: content.textScale) { size in
                attributes(UIFont.systemFont(ofSize: size, weight: .semibold), color: UIColor(white: 1, alpha: 0.5), alignment: alignment)
            }
        }
        let currentHeight = min(height(of: current, width: width), box.height * 0.75)
        let gap = u * 0.04
        let nextHeight = next.map { min(height(of: $0, width: width), box.height * 0.22) } ?? 0
        let total = currentHeight + (next == nil ? 0 : gap + nextHeight)
        var y = box.minY + (box.height - total) / 2
        draw(current, in: CGRect(x: box.minX, y: y, width: width, height: currentHeight))
        y += currentHeight + gap
        if let next {
            draw(next, in: CGRect(x: box.minX, y: y, width: width, height: nextHeight))
        }
    }

    /// Draws the chat and returns where the typing dots go, or an empty
    /// rect when no line follows.
    private static func drawMessages(_ scene: Scene, stage: Stage, cg: CGContext) -> CGRect {
        let u = stage.unit
        let safe = stage.safe

        let avatar = u * 0.13
        let avatarRect = CGRect(x: safe.midX - avatar / 2, y: safe.minY, width: avatar, height: avatar)
        cg.saveGState()
        cg.addEllipse(in: avatarRect)
        cg.clip()
        if let cover = scene.look.cover {
            cover.draw(in: avatarRect)
        } else {
            UIColor(white: 1, alpha: 0.2).setFill()
            cg.fill(avatarRect)
        }
        cg.restoreGState()
        let name = NSAttributedString(string: scene.artist, attributes: attributes(
            UIFont.systemFont(ofSize: u * 0.038, weight: .semibold), color: UIColor(white: 1, alpha: 0.85),
            alignment: .center, truncates: true
        ))
        draw(name, in: CGRect(x: safe.minX, y: avatarRect.maxY + u * 0.015, width: safe.width, height: u * 0.06))
        let contentTop = avatarRect.maxY + u * 0.1

        let maxBubble = safe.width * 0.88
        let padX = u * 0.04, padY = u * 0.026
        let textWidth = maxBubble - padX * 2
        let spacing = u * 0.024

        struct Bubble {
            var text: NSAttributedString?
            var fill: UIColor
            var size: CGSize
        }
        func bubble(_ text: NSAttributedString, fill: UIColor, maxHeight: CGFloat) -> Bubble {
            let bounds = text.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            return Bubble(text: text, fill: fill, size: CGSize(
                width: min(bounds.width.rounded(.up), textWidth) + padX * 2,
                height: min(bounds.height.rounded(.up), maxHeight) + padY * 2
            ))
        }

        var bubbles: [Bubble] = []
        if let previous = scene.content.previous, !previous.isEmpty {
            let text = NSAttributedString(string: previous, attributes: attributes(
                UIFont.systemFont(ofSize: u * 0.05 * CGFloat(scene.content.textScale)), color: UIColor(white: 1, alpha: 0.8), truncates: true
            ))
            bubbles.append(bubble(text, fill: UIColor(white: 1, alpha: 0.16), maxHeight: u * 0.14))
        }
        let current = fitted(scene.content.current, width: textWidth, maxHeight: u * 0.36, largest: u * 0.072, smallest: u * 0.05, scale: scene.content.textScale) { size in
            attributes(UIFont.systemFont(ofSize: size, weight: .medium), color: UIColor(white: 0.08, alpha: 1))
        }
        bubbles.append(bubble(current, fill: .white, maxHeight: u * 0.36))
        if let next = scene.content.next, !next.isEmpty {
            bubbles.append(Bubble(text: nil, fill: UIColor(white: 1, alpha: 0.16), size: CGSize(width: u * 0.18, height: u * 0.095)))
        }

        // Newest at the bottom. The oldest goes when there's no room.
        var dots = CGRect.zero
        var y = safe.maxY
        for item in bubbles.reversed() {
            let top = y - item.size.height
            guard top >= contentTop else { break }
            let rect = CGRect(x: safe.minX, y: top, width: item.size.width, height: item.size.height)
            item.fill.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: min(u * 0.05, rect.height / 2)).fill()
            if let text = item.text {
                draw(text, in: rect.insetBy(dx: padX, dy: padY))
            } else {
                dots = rect
            }
            y = top - spacing
        }
        return dots
    }

    // MARK: - Drawing helpers

    static func image(size: CGSize, opaque: Bool = true, _ actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image(actions: actions)
    }

    private static func attributes(
        _ font: UIFont, color: UIColor, alignment: NSTextAlignment = .left,
        lineHeight: CGFloat = 1, kern: CGFloat = 0, truncates: Bool = false, shadow unit: CGFloat? = nil
    ) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = truncates ? .byTruncatingTail : .byWordWrapping
        paragraph.lineHeightMultiple = lineHeight
        var result: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if kern != 0 { result[.kern] = kern }
        if let unit {
            let shadow = NSShadow()
            shadow.shadowColor = UIColor(white: 0, alpha: 0.3)
            shadow.shadowBlurRadius = unit * 0.012
            shadow.shadowOffset = CGSize(width: 0, height: unit * 0.004)
            result[.shadow] = shadow
        }
        return result
    }

    /// The text at the largest font size, from `largest` down to `smallest`,
    /// at which it fits the box without breaking a word. At the smallest
    /// size, the end is cut off.
    private static func fitted(
        _ text: String, width: CGFloat, maxHeight: CGFloat, largest: CGFloat, smallest: CGFloat, scale: Double = 1,
        attributes make: (CGFloat) -> [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        // A bigger scale raises only the largest size, so long lines still
        // shrink to fit. A smaller one lowers both.
        let scale = CGFloat(min(max(scale, 0.5), 2))
        let largest = largest * scale
        let smallest = smallest * min(scale, 1)
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let floor = max(min(smallest, largest), 1)
        var size = max(largest, floor)
        while true {
            let attributes = make(size)
            let string = NSAttributedString(string: text, attributes: attributes)
            let widest = words.map { NSAttributedString(string: $0, attributes: attributes).size().width }.max() ?? 0
            if size <= floor || (widest <= width && height(of: string, width: width) <= maxHeight) {
                return string
            }
            size = max(size * 0.93, floor)
        }
    }

    private static func height(of text: NSAttributedString, width: CGFloat) -> CGFloat {
        text.boundingRect(with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height.rounded(.up)
    }

    private static func draw(_ text: NSAttributedString, in rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }
}
