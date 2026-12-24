import CoreImage
import UIKit

/// How the lyric artwork on the lock screen looks.
enum LyricArtworkStyle: String, CaseIterable, Identifiable, Sendable {
    /// Floating patches of the cover's colours behind the line.
    case gradient
    /// The cover as the label of a turning record, the line under it.
    case record
    /// The line as a glowing neon sign that flickers now and then.
    case neon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gradient: "Gradient"
        case .record: "Record"
        case .neon: "Neon"
        }
    }

    /// Frames a second. Slow movements need fewer.
    var framesPerSecond: Int {
        switch self {
        case .gradient, .neon: 12
        case .record: 24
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
        /// The background: the track's accent colour, as Musa's accent is
        /// when it's taken from the cover art.
        var color: UIColor
        /// The cover's main colours, strongest first. At least one.
        var palette: [UIColor]
        var cover: UIImage?

        /// The text colour: white, or near black on a light accent.
        var ink: UIColor { Self.isLight(color) ? UIColor(white: 0.08, alpha: 1) : .white }

        static func isLight(_ color: UIColor) -> Bool {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            return 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.55
        }

        static let fallback = Look(
            color: UIColor(red: 0.64, green: 0.47, blue: 1.0, alpha: 1),
            palette: [UIColor(red: 0.35, green: 0.25, blue: 0.6, alpha: 1), UIColor(red: 0.6, green: 0.2, blue: 0.45, alpha: 1)],
            cover: nil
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
        let color = accent(of: cover) ?? Look.fallback.color
        return Look(color: color, palette: palette.isEmpty ? Look.fallback.palette : palette, cover: cover)
    }

    /// The track's accent colour, worked out as Musa's accent "From cover
    /// art" is: the cover's average colour, made bright and colourful.
    static func accent(of cover: UIImage) -> UIColor? {
        ArtworkColors.averageColor(of: cover)?.adjusted(saturation: 0.35...0.9, brightness: 0.85...1.0)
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
            // A still stands for the whole line, so not in a flicker.
            drawFrame(prepared, time: scene.content.lineStart, context.cgContext, flickers: false)
        }
    }

    /// The first frame of the clip, which the lock screen shows while the
    /// clip loads.
    static func preview(_ scene: Scene) -> UIImage {
        let prepared = prepare(scene, canvas: CGRect(origin: .zero, size: clipSize), tall: true)
        return image(size: clipSize) { context in
            // A still stands for the whole line, so not in a flicker.
            drawFrame(prepared, time: scene.content.lineStart, context.cgContext, flickers: false)
        }
    }

    /// The parts of a frame that stay the same for a whole line, drawn once.
    struct Prepared: @unchecked Sendable {
        var scene: Scene
        var canvas: CGRect
        var stage: Stage
        /// Under the moving parts.
        var back: UIImage?
        /// Over the moving parts, drawn in `frontRect` only: blending a
        /// layer as big as the frame each frame would take far longer.
        var front: UIImage?
        var frontRect: CGRect = .zero
        /// A second front for styles that switch between two, such as a neon sign that dims.
        var frontAlternate: UIImage?
        /// The record's label: the cover, scaled once to its size.
        var label: UIImage?
        /// Where the moving part goes, such as the label of a record.
        var spot: CGRect = .zero
        /// The gradient's drifting colours.
        var glows: [UIColor] = []
        /// The part that differs between two lines, for styles that draw
        /// the line into `back`.
        var lineRect: CGRect = .zero

        /// The part that moves between two frames of the same line, on
        /// whole pixels, or its edges would be blended twice.
        var moving: CGRect {
            switch scene.content.style {
            case .gradient: canvas
            case .record: spot.insetBy(dx: -2, dy: -2).integral.intersection(canvas)
            case .neon: frontRect
            }
        }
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

    /// `wall` is the `back` of another line of the same neon song on the
    /// same canvas, which looks the same.
    static func prepare(_ scene: Scene, canvas: CGRect, tall: Bool, wall: UIImage? = nil) -> Prepared {
        let stage = Self.stage(for: canvas, tall: tall)
        var prepared = Prepared(scene: scene, canvas: canvas, stage: stage)
        let size = canvas.size
        let u = stage.unit
        let safe = stage.safe
        let look = scene.look
        let content = scene.content
        let textScale = content.textScale

        switch content.style {
        case .gradient:
            prepared.glows = [UIColor(white: 1, alpha: 0.45), adjusted(look.color, brightness: 0.6).withAlphaComponent(0.6)]
                + look.palette.prefix(2).map { $0.adjusted(saturation: 0.4...0.85, brightness: 0.75...0.95).withAlphaComponent(0.65) }
            prepared.frontRect = around(safe, by: u * 0.08, in: canvas)
            prepared.front = layerImage(prepared.frontRect) { _ in
                drawLines(content, in: safe, unit: u, alignment: .center, ink: look.ink)
            }

        case .record:
            let radius = min(safe.width * 0.48, safe.height * 0.33)
            let center = CGPoint(x: safe.midX, y: safe.minY + radius + u * 0.02)
            prepared.spot = circle(center, radius * 0.4)
            // Scaled down once, not in every frame.
            if let cover = look.cover {
                let side = prepared.spot.width.rounded(.up)
                prepared.label = image(size: CGSize(width: side, height: side)) { _ in
                    cover.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
                }
            }
            let top = center.y + radius + u * 0.06
            let box = CGRect(x: safe.minX, y: top, width: safe.width, height: max(safe.maxY - top, u * 0.1))
            // With room for accents and tails that reach out of the box.
            prepared.lineRect = around(box, by: u * 0.1, in: canvas)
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
                let line = fitted(content.current, width: box.width, maxHeight: box.height, largest: u * 0.085, smallest: u * 0.05, scale: textScale) { size in
                    attributes(UIFont.systemFont(ofSize: size, weight: .bold), color: look.ink, alignment: .center)
                }
                draw(line, in: box)
                // Light on the vinyl stays put while the record turns under
                // it. It stays off the label, so it's drawn here once.
                cg.setLineWidth(radius * 0.5)
                for start in [CGFloat.pi * 1.1, CGFloat.pi * 0.1] {
                    UIColor(white: 1, alpha: 0.05).setStroke()
                    cg.addArc(center: center, radius: radius * 0.7, startAngle: start, endAngle: start + 0.5, clockwise: false)
                    cg.strokePath()
                }
            }

        case .neon:
            // On a light wall the white tube glows in a deep shade of the
            // accent, so it stands out.
            let tube = Look.isLight(look.color)
                ? adjusted(look.color, brightness: 0.35, saturation: 1.3)
                : adjusted(look.palette.first ?? look.color, brightness: 3, saturation: 1.3)
            prepared.back = wall ?? image(size: size) { context in
                let cg = context.cgContext
                look.color.setFill()
                cg.fill(canvas)
                // Darker towards the edges, so the sign's light shows.
                radialGlow(UIColor(white: 1, alpha: 0.25), at: CGPoint(x: safe.midX, y: safe.midY), radius: u * 0.6, cg)
                let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
                    UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.45).cgColor,
                ] as CFArray, locations: [0.3, 1])
                if let shade {
                    let center = CGPoint(x: safe.midX, y: safe.midY)
                    cg.drawRadialGradient(shade, startCenter: center, startRadius: 0, endCenter: center,
                                          endRadius: max(size.width, size.height) * 0.7, options: .drawsAfterEndLocation)
                }
            }
            prepared.frontRect = around(safe, by: u * 0.2, in: canvas)
            let sign = { (line: NSAttributedString, rect: CGRect, glow: CGFloat, cg: CGContext) -> Void in
                cg.saveGState()
                cg.setShadow(offset: .zero, blur: u * 0.05 * glow, color: tube.cgColor)
                draw(line, in: rect)
                cg.setShadow(offset: .zero, blur: u * 0.015 * glow, color: tube.cgColor)
                draw(line, in: rect)
                cg.restoreGState()
            }
            // The size that fits is searched for once: the dimmed sign has
            // the same line in the same place, only paler.
            var line = NSAttributedString()
            var rect = CGRect.zero
            prepared.front = layerImage(prepared.frontRect) { context in
                let font = { (size: CGFloat) in UIFont(name: "SnellRoundhand-Black", size: size * 1.15) ?? UIFont.systemFont(ofSize: size, weight: .bold) }
                line = fitted(content.current, width: safe.width, maxHeight: safe.height * 0.7, largest: u * 0.12, smallest: u * 0.06, scale: textScale) { size in
                    attributes(font(size), color: UIColor(white: 1, alpha: 1), alignment: .center, lineHeight: 0.95)
                }
                let lineHeight = min(height(of: line, width: safe.width), safe.height * 0.7)
                rect = CGRect(x: safe.minX, y: safe.midY - lineHeight / 2, width: safe.width, height: lineHeight)
                sign(line, rect, 1, context.cgContext)
            }
            let dimmed = NSMutableAttributedString(attributedString: line)
            dimmed.addAttribute(.foregroundColor, value: UIColor(white: 1, alpha: 0.55), range: NSRange(location: 0, length: dimmed.length))
            prepared.frontAlternate = layerImage(prepared.frontRect) { context in
                sign(dimmed, rect, 0.25, context.cgContext)
            }
        }
        return prepared
    }

    /// Draws one frame at `time` seconds into the track. With `lines`
    /// false, styles that keep their lines in `front` leave them out.
    static func drawFrame(_ prepared: Prepared, time: Double, _ cg: CGContext, lines: Bool = true, flickers: Bool = true) {
        let scene = prepared.scene
        let look = scene.look
        let canvas = prepared.canvas
        let stage = prepared.stage
        let u = stage.unit
        prepared.back?.draw(in: canvas)

        switch scene.content.style {
        case .gradient:
            // Lighter and deeper patches of the accent and the cover's
            // colours drift over it. They're soft, so they're drawn at a
            // quarter of the size and stretched, which is many times quicker.
            drawSmall(canvas, scale: 0.25, into: cg) { small in
                small.setFillColor(look.color.cgColor)
                small.fill(canvas)
                for (index, color) in prepared.glows.enumerated() {
                    let a = 2 * Double.pi * (phase(time, 10) + Double(index) * 0.27)
                    let center = CGPoint(
                        x: stage.visible.midX + CGFloat(cos(a)) * stage.visible.width * 0.45,
                        y: stage.safe.midY + CGFloat(sin(2 * a + Double(index))) * canvas.height * 0.25
                    )
                    radialGlow(color, at: center, radius: u * 0.9, small)
                }
            }

        case .record:
            drawLabel(prepared, time: time, cg)

        case .neon:
            guard lines else { return }
            // Steady, with a hum, and short flickers twice in five seconds.
            let p = phase(time, 5)
            let flicker = (0.30..<0.32).contains(p) || (0.34..<0.355).contains(p) || (0.78..<0.795).contains(p)
            if flicker, flickers {
                prepared.frontAlternate?.draw(in: prepared.frontRect)
            } else {
                prepared.front?.draw(in: prepared.frontRect, blendMode: .normal, alpha: CGFloat(neonHum(time)))
            }
            return
        }
        if lines { prepared.front?.draw(in: prepared.frontRect) }
    }

    /// The record's label, turned as far as it is at `time`.
    private static func drawLabel(_ prepared: Prepared, time: Double, _ cg: CGContext) {
        let look = prepared.scene.look
        let label = prepared.spot
        let half = label.width / 2
        cg.saveGState()
        cg.addEllipse(in: label)
        cg.clip()
        cg.translateBy(x: label.midX, y: label.midY)
        cg.rotate(by: CGFloat(2 * Double.pi * phase(time, 3)))
        if let cover = prepared.label ?? look.cover {
            cover.draw(in: CGRect(x: -half, y: -half, width: half * 2, height: half * 2))
        } else {
            adjusted(look.color, brightness: 1.8).setFill()
            cg.fill(CGRect(x: -half, y: -half, width: half * 2, height: half * 2))
            UIColor(white: 1, alpha: 0.5).setFill()
            cg.fill(CGRect(x: -half * 0.1, y: -half, width: half * 0.2, height: half))
        }
        cg.restoreGState()
        // The spindle.
        look.color.setFill()
        cg.fillEllipse(in: circle(CGPoint(x: label.midX, y: label.midY), prepared.stage.unit * 0.018))
    }

    // MARK: - Transitions

    /// Frames a second while one line gives way to the next.
    static let transitionFPS = 30

    /// Whether the style keeps its lines in `front`, over the moving parts,
    /// so they can move on their own. The other styles draw the line into
    /// the picture, so the part of the picture around it cross-fades instead.
    static func movesLinesAlone(_ style: LyricArtworkStyle) -> Bool {
        switch style {
        case .gradient, .neon: true
        case .record: false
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
            // The line is part of the picture. Only the part around it
            // differs between the two, so only that fades. Fading the whole
            // frame took 100 ms on the phone.
            from.back?.draw(in: from.canvas)
            if p > 0 {
                cg.saveGState()
                cg.clip(to: to.lineRect)
                to.back?.draw(in: to.canvas, blendMode: .normal, alpha: p)
                cg.restoreGState()
            }
            // The label turns the same under both lines.
            drawLabel(to, time: time, cg)
            return
        }

        // The background and its movements are the same for both lines.
        drawFrame(to, time: time, cg, lines: false)
        let box = to.stage.safe
        let u = to.stage.unit
        // The neon sign hums while it changes too. It doesn't flicker then.
        let strength: CGFloat = style == .neon ? CGFloat(neonHum(time)) : 1
        func layer(_ prepared: Prepared, dy: CGFloat = 0, scale: CGFloat = 1, alpha: CGFloat) {
            let alpha = alpha * strength
            guard let image = prepared.front, alpha > 0.001 else { return }
            cg.saveGState()
            cg.translateBy(x: box.midX, y: box.midY + dy)
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -box.midX, y: -box.midY)
            image.draw(in: prepared.frontRect, blendMode: .normal, alpha: min(alpha, 1))
            cg.restoreGState()
        }
        switch to.scene.content.transition {
        case .cut:
            layer(to, alpha: 1)
        case .fade:
            layer(from, alpha: 1 - p)
            layer(to, alpha: p)
        case .rise:
            let distance = u * 0.08
            layer(from, dy: -distance * p, alpha: 1 - p)
            layer(to, dy: distance * (1 - p), alpha: p)
        case .push:
            // Like a list scrolling up. The old line is gone before it
            // reaches the clock.
            let distance = box.height * 0.6
            layer(from, dy: -distance * p, alpha: max(1 - p * 1.6, 0))
            layer(to, dy: distance * (1 - p), alpha: min(p * 2, 1))
        case .zoom:
            layer(from, scale: 1 + 0.15 * p, alpha: 1 - p)
            layer(to, scale: 0.85 + 0.15 * p, alpha: p)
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
    private static func drawLines(_ content: Content, in box: CGRect, unit u: CGFloat, alignment: NSTextAlignment, ink: UIColor) {
        let width = box.width
        let current = fitted(content.current, width: width, maxHeight: box.height * 0.75, largest: u * 0.1, smallest: u * 0.06, scale: content.textScale) { size in
            attributes(UIFont.systemFont(ofSize: size, weight: .bold), color: ink, alignment: alignment, shadow: ink == .white ? u : nil)
        }
        var next: NSAttributedString?
        if let text = content.next, !text.isEmpty {
            next = fitted(text, width: width, maxHeight: box.height * 0.22, largest: u * 0.055, smallest: u * 0.042, scale: content.textScale) { size in
                attributes(UIFont.systemFont(ofSize: size, weight: .semibold), color: ink.withAlphaComponent(0.55), alignment: alignment)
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

    static func image(size: CGSize, opaque: Bool = true, _ actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        // 8 bits a colour, as the clips are. Wide colour would take twice
        // the memory and a conversion each time the image is drawn.
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image(actions: actions)
    }

    /// `rect` grown by `margin` on each side, on whole pixels and inside `canvas`.
    private static func around(_ rect: CGRect, by margin: CGFloat, in canvas: CGRect) -> CGRect {
        rect.insetBy(dx: -margin, dy: -margin).integral.intersection(canvas)
    }

    /// A see-through layer of the part `rect` of the canvas, drawn by
    /// `body` in the canvas's own units.
    private static func layerImage(_ rect: CGRect, _ body: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        image(size: rect.size, opaque: false) { context in
            context.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
            body(context)
        }
    }

    /// Draws `body` into a copy of `canvas` at `scale` of its size, then
    /// stretches that over the canvas. For soft parts only.
    private static func drawSmall(_ canvas: CGRect, scale: CGFloat, into cg: CGContext, _ body: (CGContext) -> Void) {
        let width = max(Int((canvas.width * scale).rounded(.up)), 1)
        let height = max(Int((canvas.height * scale).rounded(.up)), 1)
        guard let small = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        // The same top-left origin and units as the canvas.
        small.translateBy(x: 0, y: CGFloat(height))
        small.scaleBy(x: CGFloat(width) / canvas.width, y: -CGFloat(height) / canvas.height)
        small.translateBy(x: -canvas.minX, y: -canvas.minY)
        body(small)
        guard let picture = small.makeImage() else { return }
        cg.saveGState()
        cg.interpolationQuality = .medium
        UIImage(cgImage: picture).draw(in: canvas)
        cg.restoreGState()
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
        // Thai, Japanese and Chinese have no spaces, and lines can break inside the text.
        let words = text.split(whereSeparator: \.isWhitespace).flatMap { word -> [String] in
            let breaksAnywhere = word.unicodeScalars.contains {
                switch $0.value {
                case 0x0E00...0x0E7F, 0x3040...0x30FF, 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true
                default: false
                }
            }
            return breaksAnywhere ? word.map(String.init) : [String(word)]
        }
        // Choruses repeat words, and each is measured once.
        let measured = Set(words)
        let floor = max(min(smallest, largest), 1)
        var size = max(largest, floor)
        while true {
            let attributes = make(size)
            let string = NSAttributedString(string: text, attributes: attributes)
            if size <= floor { return string }
            // One word that is too wide is enough to try a smaller size.
            let tooWide = measured.contains { NSAttributedString(string: $0, attributes: attributes).size().width > width }
            if !tooWide, height(of: string, width: width) <= maxHeight { return string }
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
