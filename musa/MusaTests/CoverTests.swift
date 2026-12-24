import CryptoKit
import SwiftUI
import UIKit
import XCTest
@testable import Musa

/// Now Playing's cover shows a smaller copy of itself first, and the names
/// of saved covers stay what they were.
@MainActor
final class CoverTests: XCTestCase {
    /// Answers for the made-up host standin.invalid. The start of the path
    /// says what comes: "blue" at once, "red" after 5 seconds, "gone" never.
    fileprivate final class Covers: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "standin.invalid" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url else { return }
            let isRed = url.path().hasPrefix("/red"), isGone = url.path().hasPrefix("/gone")
            guard let response = HTTPURLResponse(url: url, statusCode: isGone ? 404 : 200, httpVersion: nil, headerFields: nil) else { return }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
            let data = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
                (isRed ? UIColor.red : UIColor.blue).setFill()
                context.fill(bounds)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + (isRed ? 5 : 0)) {
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: isGone ? Data() : data)
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    private func show(cover: String, standIn: String) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let id = UUID().uuidString
        window.rootViewController = UIHostingController(rootView: RemoteImage(
            url: URL(string: "https://standin.invalid/\(cover)-\(id)"), standIn: URL(string: "https://standin.invalid/\(standIn)-\(id)")
        ) { Color.green }.frame(width: 200, height: 200).clipped().ignoresSafeArea())
        window.isHidden = false
        return window
    }

    /// Red, green and blue in the middle of the window.
    private func middle(of window: UIWindow) throws -> [Int] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let source = try XCTUnwrap(image.cgImage)
        let pixel = try XCTUnwrap(source.cropping(to: CGRect(x: source.width / 2, y: source.height / 2, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drawn)
        return bytes.prefix(3).map(Int.init)
    }

    private func waitFor(_ channel: Int, in window: UIWindow, _ message: String) async throws {
        var color = try middle(of: window)
        for _ in 0..<60 where color[channel] <= 200 {
            try await Task.sleep(for: .seconds(0.2))
            color = try middle(of: window)
        }
        XCTAssertGreaterThan(color[channel], 200, "\(message): \(color)")
    }

    func testTheStandInShowsUntilTheCoverIsThere() async throws {
        XCTAssertTrue(URLProtocol.registerClass(Covers.self))
        defer { URLProtocol.unregisterClass(Covers.self) }
        let window = try show(cover: "red", standIn: "blue")
        defer { window.isHidden = true }
        try await waitFor(2, in: window, "The stand-in didn't show")
        try await waitFor(0, in: window, "The cover didn't replace it")
    }

    func testTheStandInStaysWithoutTheCover() async throws {
        XCTAssertTrue(URLProtocol.registerClass(Covers.self))
        defer { URLProtocol.unregisterClass(Covers.self) }
        let window = try show(cover: "gone", standIn: "blue")
        defer { window.isHidden = true }
        try await waitFor(2, in: window, "The stand-in didn't show")
        try await Task.sleep(for: .seconds(1))
        try await waitFor(2, in: window, "The stand-in left")
    }

    func testASlowStandInDoesNotReplaceTheCover() async throws {
        XCTAssertTrue(URLProtocol.registerClass(Covers.self))
        defer { URLProtocol.unregisterClass(Covers.self) }
        let window = try show(cover: "blue", standIn: "red")
        defer { window.isHidden = true }
        try await waitFor(2, in: window, "The cover didn't show")
        try await Task.sleep(for: .seconds(5.5))
        let color = try middle(of: window)
        XCTAssertGreaterThan(color[2], 200, "\(color)")
        XCTAssertLessThan(color[0], 60, "\(color)")
    }

    /// Covers saved with downloads by older versions must be found again.
    func testSavedCoversKeepTheirNames() throws {
        let url = try XCTUnwrap(URL(string: "https://covers.invalid/a/160x160.jpg"))
        XCTAssertEqual(ImageStore.localFile(for: url).lastPathComponent, "58d5ec83e2dc6befef6bce6ade809bc0a94a1bfe.jpg")
        for index in 0..<50 {
            let other = try XCTUnwrap(URL(string: "https://covers.invalid/\(index)"))
            let name = Insecure.SHA1.hash(data: Data(other.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(ImageStore.localFile(for: other).lastPathComponent, name + ".jpg")
        }
    }
    /// A download asks for the covers it already finds in place. Their date
    /// keeps them from a sweep that was asked for before the download.
    func testSavingACoverAgainDatesIt() async throws {
        let url = try XCTUnwrap(URL(string: "https://covers.invalid/\(UUID().uuidString).jpg"))
        let file = ImageStore.localFile(for: url)
        try Data("cover".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: file.path)
        await ImageStore.save(url)
        let saved = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        XCTAssertLessThan(abs(saved.timeIntervalSinceNow), 60)
        XCTAssertEqual(try Data(contentsOf: file), Data("cover".utf8))
    }

    func testSavedCoversMoveAwayInOneStep() throws {
        let covers = ImageStore.coversFolder
        let kept = DownloadStore.folder.appending(path: "covers-kept-by-tests")
        try FileManager.default.moveItem(at: covers, to: kept)
        defer {
            try? FileManager.default.removeItem(at: covers)
            try? FileManager.default.moveItem(at: kept, to: covers)
        }
        try FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        try Data("cover".utf8).write(to: covers.appending(path: "a.jpg"))
        let name = try XCTUnwrap(ImageStore.takeAwaySavedCovers())
        let away = DownloadStore.folder.appending(path: name)
        defer { try? FileManager.default.removeItem(at: away) }
        XCTAssertTrue(name.hasPrefix(ImageStore.removedCoversPrefix))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: away.path), ["a.jpg"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: covers.path), [])
    }
}
