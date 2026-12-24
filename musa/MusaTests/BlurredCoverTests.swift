import SwiftUI
import UIKit
import XCTest
@testable import Musa

/// The background of Now Playing, blurred once into a small picture, against
/// SwiftUI's own blur that it replaced.
@MainActor
final class BlurredCoverTests: XCTestCase {
    private enum Way: String { case live, small, sharp }

    /// The background as NowPlayingView draws it, in each of the ways.
    private struct Background: View {
        let url: URL
        let way: Way

        var body: some View {
            Group {
                Color.black
                    .overlay {
                        if way == .small {
                            GeometryReader { proxy in
                                BlurredCoverView(url: url, area: proxy.size)
                            }
                            .saturation(1.4)
                            .opacity(0.9)
                        } else {
                            RemoteImage(url: url) { Color.clear }
                                .blur(radius: way == .live ? 70 : 0)
                                .saturation(1.4)
                                .opacity(0.9)
                        }
                    }
                    .overlay {
                        LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                    }
                    .clipped()
            }
            .ignoresSafeArea()
        }
    }

    private func picture(_ size: CGSize = CGSize(width: 640, height: 640), draw: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
    }

    /// Dark, bright, two colours, and a lot going on.
    private var covers: [(name: String, image: UIImage)] {
        let whole = CGRect(x: 0, y: 0, width: 640, height: 640)
        return [
            ("dark", picture { context in
                context.setFillColor(UIColor(red: 0.05, green: 0.04, blue: 0.10, alpha: 1).cgColor)
                context.fill(whole)
                context.setFillColor(UIColor(red: 0.35, green: 0.05, blue: 0.10, alpha: 1).cgColor)
                context.fillEllipse(in: CGRect(x: 180, y: 220, width: 260, height: 260))
            }),
            ("bright", picture { context in
                context.setFillColor(UIColor(red: 0.98, green: 0.95, blue: 0.85, alpha: 1).cgColor)
                context.fill(whole)
                context.setFillColor(UIColor(red: 1, green: 0.75, blue: 0.2, alpha: 1).cgColor)
                context.fill(CGRect(x: 0, y: 400, width: 640, height: 240))
            }),
            ("two-colours", picture { context in
                context.setFillColor(UIColor(red: 0.05, green: 0.2, blue: 0.9, alpha: 1).cgColor)
                context.fill(whole)
                context.setFillColor(UIColor(red: 1, green: 0.3, blue: 0.1, alpha: 1).cgColor)
                context.fill(CGRect(x: 320, y: 0, width: 320, height: 640))
            }),
            ("blocks", picture { context in
                for row in 0..<8 {
                    for column in 0..<8 {
                        let hue = CGFloat((row * 13 + column * 7) % 16) / 16
                        context.setFillColor(UIColor(hue: hue, saturation: 0.8, brightness: (row + column) % 3 == 0 ? 0.2 : 0.95, alpha: 1).cgColor)
                        context.fill(CGRect(x: column * 80, y: row * 80, width: 80, height: 80))
                    }
                }
            }),
        ]
    }

    /// Puts the cover where downloads keep theirs, so no request is made.
    private func store(_ image: UIImage) throws -> URL {
        let url = try XCTUnwrap(URL(string: "https://covers.invalid/blur-\(UUID().uuidString)/640x640.jpg"))
        try XCTUnwrap(image.pngData()).write(to: ImageStore.localFile(for: url))
        return url
    }

    private func pixels(of image: UIImage) throws -> [UInt8] {
        let source = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: buffer.baseAddress, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: source.width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
            return true
        }
        XCTAssertTrue(drawn)
        return bytes
    }

    /// What the window shows, at one pixel a point.
    private func shot(of url: URL, _ way: Way, wait: Double, name: String) async throws -> [UInt8] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: Background(url: url, way: way))
        window.isHidden = false
        defer { window.isHidden = true }
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        if let path = ProcessInfo.processInfo.environment["MUSA_FRAMES_DIR"] {
            let output = URL(fileURLWithPath: path).appendingPathComponent("blur")
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try image.pngData()?.write(to: output.appendingPathComponent("\(name)-\(way.rawValue).png"))
        }
        return try pixels(of: image)
    }

    /// The mean and the largest difference of a colour, of 255.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> (mean: Double, most: Int) {
        var sum = 0, most = 0, count = 0
        for index in a.indices where index % 4 != 3 {
            let one = abs(Int(a[index]) - Int(b[index]))
            sum += one
            most = max(most, one)
            count += 1
        }
        return (Double(sum) / Double(max(count, 1)), most)
    }

    /// Nobody may see that the background is made in another way. When this
    /// fails, the change goes, not the limits.
    func testTheSmallPictureLooksLikeTheLiveBlur() async throws {
        for cover in covers {
            let url = try store(cover.image)
            defer { try? FileManager.default.removeItem(at: ImageStore.localFile(for: url)) }
            let loaded = await ImageStore.shared.image(for: url)
            XCTAssertNotNil(loaded)
            let live = try await shot(of: url, .live, wait: 1, name: cover.name)
            let sharp = try await shot(of: url, .sharp, wait: 1, name: cover.name)
            let small = try await shot(of: url, .small, wait: 1, name: cover.name)
            XCTAssertEqual(live.count, small.count)
            // A simulator that draws no blur would prove nothing.
            let blur = difference(live, sharp)
            XCTAssertGreaterThan(blur.most, 20, "\(cover.name): the simulator draws no blur")
            let found = difference(live, small)
            print("BLUR \(cover.name) mean \(String(format: "%.3f", found.mean)) largest \(found.most), of the blur itself \(String(format: "%.1f", blur.mean))")
            XCTAssertLessThanOrEqual(found.mean, 2, cover.name)
            XCTAssertLessThanOrEqual(found.most, 6, cover.name)
        }
    }

    /// With the cover in memory, as when Now Playing opens, the first frame
    /// isn't black.
    func testTheFirstFrameHasTheBlurredCover() async throws {
        let url = try store(covers[1].image)
        defer { try? FileManager.default.removeItem(at: ImageStore.localFile(for: url)) }
        let loaded = await ImageStore.shared.image(for: url)
        XCTAssertNotNil(loaded)
        let first = try await shot(of: url, .small, wait: 0, name: "first")
        let later = try await shot(of: url, .small, wait: 1, name: "later")
        XCTAssertLessThanOrEqual(difference(first, later).mean, 1)
        XCTAssertGreaterThan(difference(first, [UInt8](repeating: 0, count: first.count)).mean, 40)
    }

    /// The picture is drawn as big as the cover that fills the area, with
    /// room for its clear border.
    func testSizes() throws {
        let phone = CGSize(width: 393, height: 852)
        let square = try XCTUnwrap(BlurredCover.make(from: covers[1].image, filling: phone))
        XCTAssertEqual(square.image.size, CGSize(width: 98, height: 98))
        XCTAssertEqual(square.size.width, 852 * 98 / 96, accuracy: 0.01)
        XCTAssertEqual(square.size.height, 852 * 98 / 96, accuracy: 0.01)
        let wide = picture(CGSize(width: 640, height: 320)) { context in
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 320))
        }
        let filled = try XCTUnwrap(BlurredCover.make(from: wide, filling: phone))
        XCTAssertEqual(filled.image.size, CGSize(width: 98, height: 50))
        XCTAssertEqual(filled.size.width, 1704 * 98 / 96, accuracy: 0.01)
        XCTAssertEqual(filled.size.height, 852 * 50 / 48, accuracy: 0.01)
        XCTAssertNil(BlurredCover.make(from: wide, filling: .zero))
        XCTAssertNil(BlurredCover.make(from: UIImage(), filling: phone))
    }
}
