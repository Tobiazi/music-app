import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Draws the lock screen artwork that shows lyrics: the blurred cover with
/// the line being sung in bold and the next line dimmed below it.
///
/// Nothing here touches the main actor, because the system asks for the
/// image on a background thread.
enum LyricArtwork {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// The cover, blurred and darkened. Made once per track.
    static func background(from cover: UIImage) -> UIImage? {
        guard let input = CIImage(image: cover) else { return nil }
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = input.clampedToExtent()
        blur.radius = Float(max(input.extent.width, input.extent.height) * 0.04)
        guard let blurred = blur.outputImage?.cropped(to: input.extent),
              let image = context.createCGImage(blurred, from: input.extent)
        else { return nil }
        return UIImage(cgImage: image)
    }

    static func render(background: UIImage?, current: String, next: String?, size: CGSize) -> UIImage {
        let size = CGSize(width: max(size.width.rounded(), 1), height: max(size.height.rounded(), 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            UIColor(white: 0.08, alpha: 1).setFill()
            context.fill(bounds)
            if let background, background.size.width > 0, background.size.height > 0 {
                let scale = max(size.width / background.size.width, size.height / background.size.height)
                let drawn = CGSize(width: background.size.width * scale, height: background.size.height * scale)
                background.draw(in: CGRect(
                    x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                    width: drawn.width, height: drawn.height
                ))
            }
            UIColor(white: 0, alpha: 0.3).setFill()
            context.fill(bounds, blendMode: .normal)

            // A square artwork fills the tall lock screen, which cuts off
            // its sides, so the text stays within the middle part that shows.
            let visibleWidth = min(size.width, size.height * 0.46)
            let left = (size.width - visibleWidth) / 2 + visibleWidth * 0.08
            let textWidth = visibleWidth * 0.84

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .left
            paragraph.lineBreakMode = .byWordWrapping
            let shadow = NSShadow()
            shadow.shadowColor = UIColor(white: 0, alpha: 0.35)
            shadow.shadowBlurRadius = visibleWidth * 0.012
            shadow.shadowOffset = CGSize(width: 0, height: visibleWidth * 0.004)

            let currentText = NSAttributedString(string: current, attributes: [
                .font: UIFont.systemFont(ofSize: visibleWidth * 0.078, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph,
                .shadow: shadow,
            ])
            let maxCurrentHeight = size.height * 0.24
            let currentHeight = min(
                currentText.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height.rounded(.up),
                maxCurrentHeight
            )
            var y = size.height * 0.40
            currentText.draw(with: CGRect(x: left, y: y, width: textWidth, height: currentHeight),
                             options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
            y += currentHeight + visibleWidth * 0.035

            if let next, !next.isEmpty {
                let nextText = NSAttributedString(string: next, attributes: [
                    .font: UIFont.systemFont(ofSize: visibleWidth * 0.046, weight: .semibold),
                    .foregroundColor: UIColor(white: 1, alpha: 0.55),
                    .paragraphStyle: paragraph,
                ])
                nextText.draw(with: CGRect(x: left, y: y, width: textWidth, height: size.height * 0.1),
                              options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
            }
        }
    }
}
