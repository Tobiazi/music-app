import UIKit

/// How the lyric artwork on the lock screen looks.
enum LyricArtworkStyle: String, CaseIterable, Identifiable, Sendable {
    /// The line in big bold text, the next one dimmed below it.
    case plain
    /// The line in huge condensed capitals, with the title and artist.
    case poster
    /// The cover as the label of a record, the line under it.
    case record
    /// The lines as chat bubbles from the artist, the next one typing.
    case messages
    /// The cover as an instant photo with the line written under it.
    case polaroid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plain: "Plain"
        case .poster: "Poster"
        case .record: "Record"
        case .messages: "Messages"
        case .polaroid: "Polaroid"
        }
    }
}

/// Draws the lock screen artwork that shows lyrics.
///
/// The lock screen shows the whole square artwork across its width and
/// fills the space above and below with the artwork's edge colour. So the
/// artwork is one solid colour taken from the cover, which makes the whole
/// lock screen that colour, and the text can use the full width.
///
/// Nothing here touches the main actor, because the system asks for the
/// image on a background thread.
enum LyricArtwork {
    /// The colour and cover of one track. Made once per track.
    struct Look: @unchecked Sendable {
        var color: UIColor
        var cover: UIImage?

        static let fallback = Look(color: UIColor(red: 0.16, green: 0.14, blue: 0.24, alpha: 1), cover: nil)
    }

    /// The lines to draw. A new value draws a new image.
    struct Content: Equatable, Sendable {
        var previous: String?
        var current: String
        var next: String?
        var style: LyricArtworkStyle
    }

    /// Everything one image needs.
    struct Scene: @unchecked Sendable {
        var look: Look
        var content: Content
        var title: String
        var artist: String
        /// The record's turn, in radians, so it seems to spin from line to line.
        var angle: CGFloat = 0
    }

    // MARK: - Colour

    /// The cover's strongest colour, deep enough for white text. A cover
    /// without much colour gives its average grey.
    static func look(from cover: UIImage) -> Look {
        Look(color: backgroundColor(of: cover) ?? Look.fallback.color, cover: cover)
    }

    private static func backgroundColor(of cover: UIImage) -> UIColor? {
        guard let image = cover.cgImage else { return nil }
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
        guard drawn else { return nil }

        // Twelve hue buckets, weighted by saturation, for the coloured pixels.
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
            guard saturation > 0.25, brightness > 0.2 else { continue }
            let bucket = min(Int(hue * 12), 11)
            let weight = saturation * brightness
            buckets[bucket].weight += weight
            buckets[bucket].r += r * weight
            buckets[bucket].g += g * weight
            buckets[bucket].b += b * weight
        }

        let color: UIColor
        if let best = buckets.max(by: { $0.weight < $1.weight }), best.weight > count * 0.04 {
            color = UIColor(red: best.r / best.weight, green: best.g / best.weight, blue: best.b / best.weight, alpha: 1)
        } else {
            color = UIColor(red: average.r, green: average.g, blue: average.b, alpha: 1)
        }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        return UIColor(
            hue: hue,
            saturation: saturation < 0.12 ? saturation : min(saturation * 1.1, 0.78),
            brightness: min(max(brightness * 0.6, 0.2), 0.4),
            alpha: 1
        )
    }

    // MARK: - Drawing

    static func render(_ scene: Scene, size: CGSize) -> UIImage {
        let size = CGSize(width: max(size.width.rounded(), 1), height: max(size.height.rounded(), 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            scene.look.color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let side = min(size.width, size.height)
            let square = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
            let cg = context.cgContext
            switch scene.content.style {
            case .plain: drawPlain(scene, in: square, cg)
            case .poster: drawPoster(scene, in: square, cg)
            case .record: drawRecord(scene, in: square, cg)
            case .messages: drawMessages(scene, in: square, cg)
            case .polaroid: drawPolaroid(scene, in: square, cg)
            }
        }
    }

    private static func drawPlain(_ scene: Scene, in square: CGRect, _ cg: CGContext) {
        let s = square.width
        let margin = s * 0.08
        let width = s - margin * 2
        let current = fitted(scene.content.current, width: width, maxHeight: s * 0.5, largest: s * 0.12, smallest: s * 0.06) { size in
            attributes(UIFont.systemFont(ofSize: size, weight: .bold), color: .white)
        }
        var next: NSAttributedString?
        if let text = scene.content.next, !text.isEmpty {
            next = fitted(text, width: width, maxHeight: s * 0.16, largest: s * 0.06, smallest: s * 0.045) { size in
                attributes(UIFont.systemFont(ofSize: size, weight: .semibold), color: UIColor(white: 1, alpha: 0.5))
            }
        }
        let currentHeight = min(height(of: current, width: width), s * 0.5)
        let gap = s * 0.045
        let nextHeight = next.map { min(height(of: $0, width: width), s * 0.16) } ?? 0
        let total = currentHeight + (next == nil ? 0 : gap + nextHeight)
        var y = square.minY + (s - total) / 2
        draw(current, in: CGRect(x: square.minX + margin, y: y, width: width, height: currentHeight))
        y += currentHeight + gap
        if let next {
            draw(next, in: CGRect(x: square.minX + margin, y: y, width: width, height: nextHeight))
        }
    }

    private static func drawPoster(_ scene: Scene, in square: CGRect, _ cg: CGContext) {
        let s = square.width
        let margin = s * 0.07
        let width = s - margin * 2
        let left = square.minX + margin

        let label = { (text: String, alpha: CGFloat) in
            NSAttributedString(string: text.uppercased(), attributes: attributes(
                UIFont.systemFont(ofSize: s * 0.032, weight: .heavy, width: .condensed),
                color: UIColor(white: 1, alpha: alpha), kern: s * 0.004, truncates: true
            ))
        }
        let top = square.minY + margin
        draw(label(scene.title, 0.85), in: CGRect(x: left, y: top, width: width, height: s * 0.045))
        UIColor(white: 1, alpha: 0.85).setFill()
        cg.fill(CGRect(x: left, y: top + s * 0.055, width: width, height: max(s * 0.005, 1)))

        let boxTop = top + s * 0.09
        let boxHeight = s * 0.68
        let line = fitted(scene.content.current.uppercased(), width: width, maxHeight: boxHeight, largest: s * 0.2, smallest: s * 0.075) { size in
            attributes(UIFont.systemFont(ofSize: size, weight: .black, width: .condensed), color: .white, lineHeight: 0.86)
        }
        draw(line, in: CGRect(x: left, y: boxTop, width: width, height: boxHeight))

        let bottom = square.maxY - margin - s * 0.045
        cg.fill(CGRect(x: left, y: bottom - s * 0.02, width: width, height: max(s * 0.005, 1)))
        draw(label(scene.artist, 0.85), in: CGRect(x: left, y: bottom, width: width, height: s * 0.045))
    }

    private static func drawRecord(_ scene: Scene, in square: CGRect, _ cg: CGContext) {
        let s = square.width
        let center = CGPoint(x: square.midX, y: square.minY + s * 0.39)
        let radius = s * 0.31

        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: s * 0.012), blur: s * 0.05, color: UIColor(white: 0, alpha: 0.45).cgColor)
        UIColor(white: 0.06, alpha: 1).setFill()
        cg.fillEllipse(in: circle(center, radius))
        cg.restoreGState()

        // Grooves, and a light catching the vinyl from the top left.
        cg.setLineWidth(max(s * 0.0018, 1))
        for step in 0..<16 {
            let r = radius * (0.42 + CGFloat(step) * 0.036)
            UIColor(white: 1, alpha: step % 4 == 0 ? 0.07 : 0.035).setStroke()
            cg.strokeEllipse(in: circle(center, r))
        }
        cg.setLineWidth(radius * 0.5)
        cg.setLineCap(.butt)
        for start in [CGFloat.pi * 1.1, CGFloat.pi * 0.1] {
            UIColor(white: 1, alpha: 0.045).setStroke()
            cg.addArc(center: center, radius: radius * 0.7, startAngle: start, endAngle: start + 0.5, clockwise: false)
            cg.strokePath()
        }

        let labelRadius = radius * 0.4
        cg.saveGState()
        cg.addEllipse(in: circle(center, labelRadius))
        cg.clip()
        cg.translateBy(x: center.x, y: center.y)
        cg.rotate(by: scene.angle)
        if let cover = scene.look.cover {
            cover.draw(in: CGRect(x: -labelRadius, y: -labelRadius, width: labelRadius * 2, height: labelRadius * 2))
        } else {
            scene.look.color.withAlphaComponent(1).setFill()
            cg.fill(CGRect(x: -labelRadius, y: -labelRadius, width: labelRadius * 2, height: labelRadius * 2))
        }
        cg.restoreGState()
        scene.look.color.setFill()
        cg.fillEllipse(in: circle(center, s * 0.016))

        let margin = s * 0.08
        let width = s - margin * 2
        let top = center.y + radius + s * 0.06
        let boxHeight = square.maxY - margin * 0.6 - top
        let line = fitted(scene.content.current, width: width, maxHeight: boxHeight, largest: s * 0.075, smallest: s * 0.045) { size in
            attributes(UIFont.systemFont(ofSize: size, weight: .bold), color: .white, alignment: .center)
        }
        let lineHeight = min(height(of: line, width: width), boxHeight)
        draw(line, in: CGRect(x: square.minX + margin, y: top + (boxHeight - lineHeight) / 2, width: width, height: lineHeight))
    }

    private static func drawMessages(_ scene: Scene, in square: CGRect, _ cg: CGContext) {
        let s = square.width
        let margin = s * 0.07

        // The artist as the person in the chat.
        let avatar = s * 0.12
        let avatarRect = CGRect(x: square.midX - avatar / 2, y: square.minY + s * 0.05, width: avatar, height: avatar)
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
            UIFont.systemFont(ofSize: s * 0.034, weight: .semibold), color: UIColor(white: 1, alpha: 0.85),
            alignment: .center, truncates: true
        ))
        draw(name, in: CGRect(x: square.minX + margin, y: avatarRect.maxY + s * 0.015, width: s - margin * 2, height: s * 0.05))
        let contentTop = avatarRect.maxY + s * 0.09

        let maxBubble = s * 0.76
        let padX = s * 0.04, padY = s * 0.024
        let textWidth = maxBubble - padX * 2
        let spacing = s * 0.022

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
                UIFont.systemFont(ofSize: s * 0.048), color: UIColor(white: 1, alpha: 0.8), truncates: true
            ))
            bubbles.append(bubble(text, fill: UIColor(white: 1, alpha: 0.16), maxHeight: s * 0.13))
        }
        let current = fitted(scene.content.current, width: textWidth, maxHeight: s * 0.32, largest: s * 0.068, smallest: s * 0.046) { size in
            attributes(UIFont.systemFont(ofSize: size, weight: .medium), color: UIColor(white: 0.08, alpha: 1))
        }
        bubbles.append(bubble(current, fill: .white, maxHeight: s * 0.32))
        if let next = scene.content.next, !next.isEmpty {
            bubbles.append(Bubble(text: nil, fill: UIColor(white: 1, alpha: 0.16), size: CGSize(width: s * 0.16, height: s * 0.085)))
        }

        // Newest at the bottom. The oldest goes when there's no room.
        var y = square.maxY - margin
        for item in bubbles.reversed() {
            let top = y - item.size.height
            guard top >= contentTop else { break }
            let rect = CGRect(x: square.minX + margin, y: top, width: item.size.width, height: item.size.height)
            item.fill.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: min(s * 0.045, rect.height / 2)).fill()
            if let text = item.text {
                draw(text, in: rect.insetBy(dx: padX, dy: padY))
            } else {
                let dot = s * 0.02
                UIColor(white: 1, alpha: 0.6).setFill()
                for index in 0..<3 {
                    let x = rect.midX + (CGFloat(index) - 1) * dot * 1.8 - dot / 2
                    cg.fillEllipse(in: CGRect(x: x, y: rect.midY - dot / 2, width: dot, height: dot))
                }
            }
            y = top - spacing
        }
    }

    private static func drawPolaroid(_ scene: Scene, in square: CGRect, _ cg: CGContext) {
        let s = square.width
        let cardWidth = s * 0.68
        let inset = cardWidth * 0.055
        let photo = cardWidth - inset * 2
        let caption = cardWidth * 0.26
        let cardHeight = inset + photo + caption
        let card = CGRect(x: -cardWidth / 2, y: -cardHeight / 2, width: cardWidth, height: cardHeight)

        cg.saveGState()
        cg.translateBy(x: square.midX, y: square.midY)
        cg.rotate(by: -0.06)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: s * 0.012), blur: s * 0.04, color: UIColor(white: 0, alpha: 0.4).cgColor)
        UIColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1).setFill()
        cg.fill(card)
        cg.restoreGState()

        let photoRect = CGRect(x: card.minX + inset, y: card.minY + inset, width: photo, height: photo)
        if let cover = scene.look.cover {
            cover.draw(in: photoRect)
        } else {
            scene.look.color.setFill()
            cg.fill(photoRect)
        }

        let captionRect = CGRect(x: photoRect.minX, y: photoRect.maxY + inset * 0.5, width: photo, height: caption - inset)
        let font = { (size: CGFloat) in UIFont(name: "Noteworthy-Bold", size: size) ?? UIFont.systemFont(ofSize: size, weight: .semibold) }
        let line = fitted(scene.content.current, width: captionRect.width, maxHeight: captionRect.height, largest: s * 0.06, smallest: s * 0.03) { size in
            attributes(font(size), color: UIColor(white: 0.15, alpha: 1), alignment: .center, lineHeight: 0.9)
        }
        let lineHeight = min(height(of: line, width: captionRect.width), captionRect.height)
        draw(line, in: CGRect(x: captionRect.minX, y: captionRect.midY - lineHeight / 2, width: captionRect.width, height: lineHeight))
        cg.restoreGState()
    }

    // MARK: - Text

    private static func attributes(
        _ font: UIFont, color: UIColor, alignment: NSTextAlignment = .left,
        lineHeight: CGFloat = 1, kern: CGFloat = 0, truncates: Bool = false
    ) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = truncates ? .byTruncatingTail : .byWordWrapping
        paragraph.lineHeightMultiple = lineHeight
        var result: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if kern != 0 { result[.kern] = kern }
        return result
    }

    /// The text at the largest font size, from `largest` down to `smallest`,
    /// at which it fits the box without breaking a word. At the smallest
    /// size, the end is cut off.
    private static func fitted(
        _ text: String, width: CGFloat, maxHeight: CGFloat, largest: CGFloat, smallest: CGFloat,
        attributes make: (CGFloat) -> [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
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
        text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height.rounded(.up)
    }

    private static func draw(_ text: NSAttributedString, in rect: CGRect) {
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }
}
