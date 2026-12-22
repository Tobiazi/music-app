import SwiftUI
import UIKit
import XCTest
@testable import Musa

/// The app's shell: time texts, Tidal links, the navigation state and covers
/// whose URL changes while they load.
final class NavigationTests: XCTestCase {
    private func track(_ id: String) -> Track {
        Track(
            id: id, title: "Track \(id)", version: nil, artists: [], album: nil, duration: 180, isrc: nil,
            explicit: false, mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
        )
    }

    // MARK: - Texts

    func testFormatTime() {
        let cases: [(Double, String)] = [
            (0, "0:00"), (-0.5, "0:00"), (-90, "0:00"), (.nan, "0:00"), (.infinity, "0:00"), (-.infinity, "0:00"),
            (0.99, "0:00"), (9, "0:09"), (59.99, "0:59"), (60, "1:00"), (185, "3:05"), (3599.9, "59:59"),
            (3600, "1:00:00"), (3723, "1:02:03"), (360_000, "100:00:00"),
        ]
        for (seconds, text) in cases { XCTAssertEqual(formatTime(seconds), text, "\(seconds)") }
    }

    func testFormatTotal() {
        let cases: [(Double, String)] = [
            (0, "0 min"), (29, "0 min"), (31, "1 min"), (2040, "34 min"), (3569, "59 min"), (3571, "1 h 0 min"),
            (5040, "1 h 24 min"), (90_000, "25 h 0 min"),
        ]
        for (seconds, text) in cases { XCTAssertEqual(formatTotal(seconds), text, "\(seconds)") }
    }

    // MARK: - Tidal links

    func testLinksOpen() throws {
        let cases: [(String, TidalLink)] = [
            ("https://tidal.com/browse/album/123", .album("123")),
            ("https://tidal.com/album/123/u", .album("123")),
            ("https://listen.tidal.com/track/456?play=true", .track("456")),
            ("https://TIDAL.com/browse/artist/7", .artist("7")),
            ("https://tidal.com/browse/album/1/track/2", .track("2")),
            ("https://tidal.com/playlist/0a1B-c", .playlist("0a1B-c")),
            ("https://tidal.com/mix/00ab", .mix("00ab")),
            ("musa://album/123", .album("123")),
            ("musa://playlist/0a1B-c", .playlist("0a1B-c")),
            ("musa://track/5", .track("5")),
            ("musa://open?url=https%3A%2F%2Ftidal.com%2Fbrowse%2Ftrack%2F9%3Fu", .track("9")),
            ("musa://open?url=https://tidal.com/album/123?u=1", .album("123")),
            ("musa://open?url=musa://artist/4", .artist("4")),
        ]
        for (text, link) in cases {
            XCTAssertEqual(TidalLink(url: try XCTUnwrap(URL(string: text), text)), link, text)
        }
        let short = try XCTUnwrap(URL(string: "https://link.tidal.com/ABCDE"))
        XCTAssertEqual(TidalLink(url: short), .short(short))
    }

    func testMalformedLinksDoNotOpen() {
        for text in [
            "musa://", "musa://open", "musa://open?url=", "musa://open?other=1", "musa://album", "musa://album/",
            "musa://open?url=https://example.com/album/1", "https://tidal.com/", "https://tidal.com/album/",
            "https://tidal.com/browse", "https://eviltidal.com/album/1", "https://tidal.com.example.com/album/1",
            "https://tidal.com/settings/account",
        ] {
            // Some of these may not even be URLs.
            guard let url = URL(string: text) else { continue }
            XCTAssertNil(TidalLink(url: url), text)
        }
    }

    func testLinksInTypedText() {
        XCTAssertEqual(TidalLink(text: "  tidal.com/browse/track/5\n"), .track("5"))
        XCTAssertEqual(TidalLink(text: "listen.tidal.com/album/5"), .album("5"))
        XCTAssertEqual(TidalLink(text: "musa://artist/5"), .artist("5"))
        for text in ["", "   ", "tidal", "album/5", "tidal.com", "http", "daft punk 🎧", "https://example.com/?a=tidal.com/album/1"] {
            XCTAssertNil(TidalLink(text: text), text)
        }
    }

    /// The keyboard starts a search with a capital letter.
    func testTypedLinkWithACapitalLetter() {
        XCTAssertEqual(TidalLink(text: "Tidal.com/album/5"), .album("5"))
        XCTAssertEqual(TidalLink(text: "Https://tidal.com/album/5"), .album("5"))
    }

    // MARK: - Navigation

    @MainActor
    func testOpeningPages() {
        let navigation = AppNavigation()
        let artist = Route.artist(ArtistRef(id: "1", name: "One"))
        navigation.showsNowPlaying = true
        navigation.open(artist)
        XCTAssertFalse(navigation.showsNowPlaying)
        XCTAssertEqual(navigation.homePath, [artist])
        // The page that already shows isn't opened on top of itself.
        navigation.open(artist)
        XCTAssertEqual(navigation.homePath, [artist])
        navigation.open(.downloads)
        navigation.open(artist)
        XCTAssertEqual(navigation.homePath, [artist, .downloads, artist])
        // Settings has no detail pages.
        navigation.tab = .settings
        navigation.open(.updates)
        XCTAssertEqual(navigation.tab, .library)
        XCTAssertEqual(navigation.libraryPath, [.updates])
        XCTAssertEqual(navigation.homePath.count, 3)
    }

    @MainActor
    func testReselectingTabs() {
        let navigation = AppNavigation()
        navigation.homePath = [.updates, .downloads]
        navigation.searchPath = [.updates]
        navigation.reselect(.home)
        XCTAssertEqual(navigation.homePath, [])
        navigation.reselect(.search)
        XCTAssertEqual(navigation.searchPath, [])
        XCTAssertEqual(navigation.searchFocusRequest, 0)
        navigation.reselect(.search)
        XCTAssertEqual(navigation.searchFocusRequest, 1)
        navigation.reselect(.home)
        XCTAssertEqual(navigation.homePath, [])
    }

    @MainActor
    func testSwipingBetweenTabsOnlyOnFirstScreens() {
        let navigation = AppNavigation()
        XCTAssertFalse(navigation.canSwipeTabs)
        navigation.visibleRoots = [.home, .search]
        XCTAssertTrue(navigation.canSwipeTabs)
        navigation.searchLocksPaging = true
        XCTAssertTrue(navigation.canSwipeTabs)
        navigation.tab = .search
        XCTAssertFalse(navigation.canSwipeTabs)
        navigation.searchLocksPaging = false
        XCTAssertTrue(navigation.canSwipeTabs)
        navigation.tab = .library
        XCTAssertFalse(navigation.canSwipeTabs)
    }

    @MainActor
    func testScreenDescription() {
        let navigation = AppNavigation()
        XCTAssertEqual(navigation.screenDescription, "home")
        navigation.open(.album(AlbumRef(id: "123", title: "A > B", cover: nil)))
        navigation.showsNowPlaying = true
        navigation.addToPlaylist = AddToPlaylistRequest(tracks: [], title: "")
        XCTAssertEqual(navigation.screenDescription, "home > album 123 | nowPlaying | addToPlaylist")
        navigation.tab = .settings
        navigation.showsNowPlaying = false
        navigation.addToPlaylist = nil
        XCTAssertEqual(navigation.screenDescription, "settings")
    }

    @MainActor
    func testASecondToastGetsItsWholeTime() async throws {
        let navigation = AppNavigation()
        navigation.showToast("one")
        try await Task.sleep(for: .seconds(1.5))
        navigation.showToast("two")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(navigation.toast, "two")
        try await Task.sleep(for: .seconds(2))
        XCTAssertNil(navigation.toast)
    }

    /// The first page keeps its checkmarks, and nothing on
    /// screen can end its selection.
    @MainActor
    func testANewSelectionEndsTheOneOnAnotherTab() {
        let navigation = AppNavigation()
        let first = TrackSelection(context: .favorites), second = TrackSelection(context: .queue)
        first.begin(with: 0, track: track("a"))
        navigation.activeSelection = first
        second.begin(with: 1, track: track("b"))
        navigation.activeSelection = second
        XCTAssertFalse(first.isActive)
        XCTAssertTrue(second.isActive)
        XCTAssertEqual(second.tracks.map(\.id), ["b"])
    }

    // MARK: - Settings' first screen

    fileprivate struct SettingsStack: View {
        let navigation: AppNavigation

        var body: some View {
            NavigationStack {
                Text("Settings").tabRoot(.settings)
            }
            .id(navigation.settingsRootID)
            .environment(navigation)
        }
    }

    /// The old stack's onDisappear runs after the new one's onAppear.
    @MainActor
    func testReselectingSettingsKeepsItsFirstScreenVisible() async throws {
        let navigation = AppNavigation()
        navigation.tab = .settings
        let window = try show(SettingsStack(navigation: navigation))
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(navigation.canSwipeTabs)
        navigation.reselect(.settings)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(navigation.canSwipeTabs)
    }

    // MARK: - Paged lists

    /// Only what needs no catalog. Making a TidalCatalog reads the Keychain.
    @MainActor
    func testSavedListAndRemoving() {
        let loader = PagedLoader<Int> { _, _ in Page(items: [], nextCursor: nil) }
        XCTAssertFalse(loader.isComplete)
        loader.show(cached: [1, 2, 3])
        XCTAssertTrue(loader.isFromCache)
        XCTAssertTrue(loader.isComplete)
        loader.show(cached: [9])
        XCTAssertEqual(loader.items, [1, 2, 3])
        for index in [-1, 3, 99] { loader.remove(at: index) }
        XCTAssertEqual(loader.items, [1, 2, 3])
        loader.remove(at: 2)
        loader.remove(at: 0)
        XCTAssertEqual(loader.items, [2])
    }

    func testCancellations() {
        XCTAssertTrue(PagedLoader<Int>.isCancellation(CancellationError()))
        XCTAssertTrue(PagedLoader<Int>.isCancellation(URLError(.cancelled)))
        XCTAssertFalse(PagedLoader<Int>.isCancellation(URLError(.timedOut)))
        XCTAssertFalse(PagedLoader<Int>.isCancellation(TidalError.notLoggedIn))
    }

    // MARK: - Covers

    /// Answers for the made-up host covers.invalid, so nothing reaches the network.
    fileprivate final class Covers: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "covers.invalid" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { return }
            let isSlow = url.path().hasPrefix("/slow-red")
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
            let data = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
                (isSlow ? UIColor.red : UIColor.blue).setFill()
                context.fill(bounds)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + (isSlow ? 4 : 0)) {
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    @MainActor @Observable
    fileprivate final class CoverModel {
        var url: URL?
    }

    fileprivate struct Cover: View {
        let model: CoverModel

        var body: some View {
            RemoteImage(url: model.url) { Color.green }
                .frame(width: 200, height: 200)
                .clipped()
                .ignoresSafeArea()
        }
    }

    @MainActor
    private func show(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        return window
    }

    /// Red, green and blue in the middle of the window.
    @MainActor
    private func middle(of window: UIWindow) throws -> [Int] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let source = try XCTUnwrap(image.cgImage)
        let point = CGRect(x: source.width / 2, y: source.height / 2, width: 1, height: 1)
        let pixel = try XCTUnwrap(source.cropping(to: point))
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

    /// A cover that loads slowly arrives after the view
    /// has moved on to another cover, and replaces it.
    @MainActor
    func testALateCoverDoesNotReplaceTheNewOne() async throws {
        XCTAssertTrue(URLProtocol.registerClass(Covers.self))
        defer { URLProtocol.unregisterClass(Covers.self) }
        let id = UUID().uuidString
        let model = CoverModel()
        model.url = URL(string: "https://covers.invalid/slow-red-\(id)")
        let window = try show(Cover(model: model))
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(0.5))
        model.url = URL(string: "https://covers.invalid/blue-\(id)")
        // A busy Mac can take seconds to show it.
        var before = try middle(of: window)
        for _ in 0..<50 where before[2] <= 200 {
            try await Task.sleep(for: .seconds(0.2))
            before = try middle(of: window)
        }
        XCTAssertGreaterThan(before[2], 200, "The new cover didn't load: \(before)")
        // Past the moment the slow one arrives.
        try await Task.sleep(for: .seconds(4.5))
        let after = try middle(of: window)
        XCTAssertGreaterThan(after[2], 200, "\(after)")
        XCTAssertLessThan(after[0], 60, "\(after)")
    }
}
