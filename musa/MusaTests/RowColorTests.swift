import SwiftUI
import UIKit
import XCTest
@testable import Musa

/// The rows of a list keep their card colour when the page colour changes
/// while the list is open, covered by another page or not.
final class RowColorTests: XCTestCase {
    @MainActor @Observable
    fileprivate final class Model {
        var palette: MusaPalette?
        var path: [Int] = []
    }

    fileprivate enum Coloring: String, CaseIterable {
        case musa, optional, always
    }

    fileprivate struct Rows: ViewModifier {
        let coloring: Coloring
        @Environment(\.musaPalette) private var palette

        func body(content: Content) -> some View {
            switch coloring {
            case .musa: content.musaRows()
            case .optional: content.listRowBackground(palette?.card(.dark))
            case .always: content.listRowBackground(palette?.card(.dark) ?? Color(.secondarySystemGroupedBackground))
            }
        }
    }

    fileprivate struct Page: View {
        @Bindable var model: Model
        let coloring: Coloring

        var body: some View {
            NavigationStack(path: $model.path) {
                List {
                    ForEach(0..<3) { section in
                        Section {
                            ForEach(0..<3) { row in
                                NavigationLink("Row \(section).\(row)", value: row)
                            }
                        }
                        .modifier(Rows(coloring: coloring))
                    }
                }
                .musaPage()
                .navigationDestination(for: Int.self) { _ in Color.gray }
            }
            .environment(\.musaPalette, model.palette)
            .environment(\.colorScheme, .dark)
        }
    }

    private let first = PageTheme.midnight.palette!
    private let second = PageTheme.forest.palette!

    @MainActor
    private func show(_ model: Model, _ coloring: Coloring) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: Page(model: model, coloring: coloring))
        window.isHidden = false
        try await Task.sleep(for: .seconds(1))
        return window
    }

    /// The part of the window that has the colour, and saves the picture.
    @MainActor
    private func share(of color: RGBColor, in window: UIWindow, name: String) throws -> Double {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        if let path = ProcessInfo.processInfo.environment["MUSA_FRAMES_DIR"] {
            let output = URL(fileURLWithPath: path).appendingPathComponent("rows")
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try image.pngData()?.write(to: output.appendingPathComponent("\(name).png"))
        }
        let source = try XCTUnwrap(image.cgImage)
        let width = source.width, height = source.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        var count = 0
        for index in stride(from: 0, to: pixels.count, by: 4)
        where abs(Int(pixels[index]) - color.red) <= 3 && abs(Int(pixels[index + 1]) - color.green) <= 3
            && abs(Int(pixels[index + 2]) - color.blue) <= 3 {
            count += 1
        }
        return Double(count) / Double(width * height)
    }

    /// Opens a list, changes its colours in steps, and gives how much of the
    /// card colour shows compared to a list opened with the last colours.
    @MainActor
    private func result(_ coloring: Coloring, from start: MusaPalette?, steps: [MusaPalette], covered: Bool, name: String) async throws -> Double {
        let model = Model()
        model.palette = start
        let window = try await show(model, coloring)
        defer { window.isHidden = true }
        if covered {
            model.path = [1]
            try await Task.sleep(for: .seconds(1))
        }
        for palette in steps {
            withAnimation { model.palette = palette }
            try await Task.sleep(for: .seconds(0.7))
        }
        if covered {
            model.path = []
            try await Task.sleep(for: .seconds(1))
        }
        let last = try XCTUnwrap(steps.last)
        let changed = try share(of: last.darkCard, in: window, name: "\(coloring.rawValue)-\(name)")

        let freshModel = Model()
        freshModel.palette = last
        let freshWindow = try await show(freshModel, coloring)
        defer { freshWindow.isHidden = true }
        let fresh = try share(of: last.darkCard, in: freshWindow, name: "\(coloring.rawValue)-\(name)-fresh")
        XCTAssertGreaterThan(fresh, 0.2, "The cards don't show even in a new list")
        return changed / max(fresh, 0.001)
    }

    @MainActor
    func testRowsKeepTheirColorWhenThePageColorChanges() async throws {
        let cases: [(name: String, start: MusaPalette?, steps: [MusaPalette], covered: Bool)] = [
            ("open-on", nil, [first], false),
            ("open-change", first, [second], false),
            ("covered-on", nil, [first], true),
            ("covered-change", first, [second], true),
            ("covered-on-change", nil, [first, second], true),
        ]
        for coloring in Coloring.allCases {
            for item in cases {
                let part = try await result(coloring, from: item.start, steps: item.steps, covered: item.covered, name: item.name)
                print("ROWCOLOR \(coloring.rawValue) \(item.name) \(String(format: "%.2f", part))")
                if coloring == .musa { XCTAssertGreaterThan(part, 0.9, item.name) }
            }
        }
    }
}
