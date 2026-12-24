import Observation
import XCTest
@testable import Musa

/// The download list: what it reads at a launch, what it deletes, and how it
/// counts. The login is made up and its answers are held back or refused, so
/// no track is asked for.
@MainActor
final class DownloadTests: XCTestCase {
    /// Tidal's login. It answers with an error once it isn't held any more.
    private actor Login {
        private var isHeld = true

        func release() { isHeld = false }

        func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
            while isHeld { try await Task.sleep(for: .milliseconds(5)) }
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil))
            return (Data(), response)
        }
    }

    private final class Flag: @unchecked Sendable {
        var isSet = false
    }

    private let files = FileManager.default
    private let folder = DownloadStore.folder
    private var kept: URL { folder.deletingLastPathComponent().appending(path: "Downloads-kept-by-tests") }
    private let login = Login()
    private var auth: TidalAuth!
    private var settings: AppSettings!
    private var network: NetworkMonitor!
    private var hadMobileData = true

    /// The simulator's own downloads are moved away, since a launch deletes
    /// the files that its index doesn't have.
    override func setUp() async throws {
        if files.fileExists(atPath: kept.path) {
            try files.removeItem(at: folder)
        } else {
            try files.moveItem(at: folder, to: kept)
        }
        try files.createDirectory(at: folder.appending(path: "covers"), withIntermediateDirectories: true)
        let session = TidalSession(accessToken: "old", refreshToken: "refresh", expiresAt: .distantPast, userId: 7, countryCode: "FI")
        auth = TidalAuth(session: session) { [login] in try await login.answer($0) }
        settings = AppSettings()
        hadMobileData = settings.downloadsOnMobileData
        settings.downloadsOnMobileData = true
        network = NetworkMonitor()
    }

    override func tearDown() async throws {
        await login.release()
        auth?.logout()
        auth = nil
        settings?.downloadsOnMobileData = hadMobileData
        settings = nil
        network = nil
        // A save that was asked for lands before the files come back.
        try await Task.sleep(for: .milliseconds(500))
        try? files.removeItem(at: folder)
        try files.moveItem(at: kept, to: folder)
        // Made once per launch otherwise, and the tests of covers use it.
        try files.createDirectory(at: folder.appending(path: "covers"), withIntermediateDirectories: true)
    }

    private func makeStore() -> DownloadStore {
        DownloadStore(auth: auth, settings: settings, network: network)
    }

    /// A store that starts downloads at once, as after the first network update.
    private func onlineStore() async throws -> DownloadStore {
        try await settle { self.network.pathChanges > 0 }
        try XCTSkipIf(network.kind == .offline, "downloads wait without a connection")
        return makeStore()
    }

    private func settle(until condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("It didn't happen in 5 seconds")
    }

    private func track(_ id: String) -> Track {
        Track(
            id: id, title: "Song \(id)", version: nil, artists: [], album: nil, duration: 180, isrc: nil, explicit: false,
            mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
        )
    }

    private func write(_ name: String, _ text: String = "x") throws {
        try Data(text.utf8).write(to: folder.appending(path: name))
    }

    private func exists(_ name: String) -> Bool {
        files.fileExists(atPath: folder.appending(path: name).path)
    }

    /// An index as Musa 0.14.3 writes it, where files are named by the track only.
    private func writeOldIndex() throws {
        func song(_ id: String) -> String {
            #"{"id":"\#(id)","title":"Song \#(id)","artists":[],"duration":180,"explicit":false,"mediaTags":["LOSSLESS"],"isStreamable":true}"#
        }
        func saved(_ id: String, bytes: Int, at time: Int, single: Bool) -> String {
            #""\#(id)":{"track":\#(song(id)),"fileName":"\#(id).mp4","bytes":\#(bytes),"formats":["FLAC"],"downloadedAt":\#(time),"isSingle":\#(single)}"#
        }
        try write("index.json", """
        {"tracks":{\(saved("5", bytes: 100, at: 1000, single: true)),\(saved("6", bytes: 20, at: 2000, single: false)),\
        \(saved("7", bytes: 3, at: 3000, single: false))},
        "collections":[{"kind":"album","itemID":"a","name":"Album","trackIDs":["6","7","8"],"addedAt":500}],
        "pending":[{"track":\(song("8")),"isSingle":false}]}
        """)
        try write("5.mp4")
        try write("6.mp4")
    }

    // MARK: - The launch

    func testAnIndexFromAnOlderVersionLoads() throws {
        try writeOldIndex()
        DownloadStore.startLoading()
        let store = makeStore()
        // The file of track 7 is gone, so it drops out.
        XCTAssertEqual(store.downloadedTracks.map(\.id), ["6", "5"])
        XCTAssertEqual(store.totalBytes, 120)
        XCTAssertEqual(store.fileURL(for: "5")?.lastPathComponent, "5.mp4")
        XCTAssertEqual(store.status(of: "5"), .downloaded)
        XCTAssertEqual(store.status(of: "7"), .none)
        XCTAssertEqual(store.status(of: "8"), .queued)
        XCTAssertEqual(store.activeCount, 1)
        let album = try XCTUnwrap(store.collection(.album, id: "a"))
        XCTAssertEqual(store.progress(of: album).done, 1)
        XCTAssertEqual(store.progress(of: album).total, 3)
        XCTAssertTrue(store.isAnyActive(album.trackIDs))
        XCTAssertFalse(store.isAnyActive(["5", "6"]))
    }

    func testLeftoversGoAtTheLaunchAndDownloadsStay() async throws {
        try writeOldIndex()
        try write("5-old.part")
        try write("9-unknown.mp4")
        try files.createDirectory(at: folder.appending(path: "covers-removed-x"), withIntermediateDirectories: true)
        try write("covers-removed-x/a.jpg")
        let store = makeStore()
        try await settle { !self.exists("5-old.part") && !self.exists("9-unknown.mp4") && !self.exists("covers-removed-x") }
        XCTAssertTrue(exists("5.mp4"))
        XCTAssertTrue(exists("6.mp4"))
        XCTAssertTrue(exists("covers"))
        XCTAssertEqual(store.downloadedTracks.count, 2)
    }

    func testTracksStayWhenAnIndexCouldNotBeRead() async throws {
        try write("index.json", "not an index")
        try write("5.mp4")
        try write("5-old.part")
        let first = makeStore()
        try await settle { !self.exists("5-old.part") }
        XCTAssertTrue(first.downloadedTracks.isEmpty)
        XCTAssertTrue(exists("5.mp4"))
        XCTAssertFalse(exists("index.json"))
        let names = try files.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("index.bad-") })

        // Also at the launches after it, with an index that can be read.
        try write("index.json", #"{"tracks":{},"collections":[]}"#)
        try write("6-old.part")
        let second = makeStore()
        try await settle { !self.exists("6-old.part") }
        XCTAssertTrue(second.downloadedTracks.isEmpty)
        XCTAssertTrue(exists("5.mp4"))
    }

    func testTheQueueIsSavedInItsOrder() async throws {
        let first = try await onlineStore()
        first.download(["c", "a", "b", "d"].map(track))
        try await settle { self.exists("index.json") }
        struct Saved: Decodable {
            struct Waiting: Decodable { let track: Track }
            let pending: [Waiting]
        }
        let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: folder.appending(path: "index.json")))
        XCTAssertEqual(saved.pending.map(\.track.id), ["c", "a", "b", "d"])
        let second = makeStore()
        XCTAssertEqual(second.activeCount, 4)
        first.cancelAll()
        second.cancelAll()
    }

    // MARK: - States

    func testTheCountsFollowTheQueue() async throws {
        let store = try await onlineStore()
        store.download(["a", "b", "c", "d"].map(track))
        XCTAssertEqual(store.activeCount, 4)
        XCTAssertEqual(store.status(of: "a"), .downloading(0))
        XCTAssertEqual(store.status(of: "b"), .downloading(0))
        XCTAssertEqual(store.status(of: "c"), .queued)
        store.remove(trackID: "d")
        XCTAssertEqual(store.activeCount, 3)
        XCTAssertFalse(store.isActive("d"))

        // Each one fails now.
        await login.release()
        try await settle { store.failedCount == 3 }
        XCTAssertEqual(store.activeCount, 0)
        XCTAssertFalse(store.isAnyActive(["a", "b", "c", "d"]))
        guard case .failed = store.status(of: "a") else { return XCTFail("a didn't fail") }

        store.retryFailed()
        XCTAssertEqual(store.failedCount, 0)
        XCTAssertEqual(store.activeCount, 3)
        try await settle { store.failedCount == 3 }

        store.cancelAll()
        XCTAssertEqual(store.failedCount, 0)
        XCTAssertEqual(store.activeCount, 0)
        XCTAssertEqual(store.status(of: "a"), .none)
    }

    func testAChangeToOneTrackLeavesTheOthersAlone() async throws {
        let store = try await onlineStore()
        store.download([track("a")])
        let changed = Flag()
        withObservationTracking {
            _ = store.status(of: "a")
            _ = store.isActive("a")
        } onChange: {
            changed.isSet = true
        }
        store.download([track("b")])
        store.remove(trackID: "b")
        XCTAssertFalse(changed.isSet)
        store.remove(trackID: "a")
        XCTAssertTrue(changed.isSet)
    }

    func testRemovingATrackDeletesItsFileAndUpdatesTheList() async throws {
        try writeOldIndex()
        let store = makeStore()
        XCTAssertEqual(store.totalBytes, 120)
        store.remove(trackID: "6")
        XCTAssertEqual(store.downloadedTracks.map(\.id), ["5"])
        XCTAssertEqual(store.totalBytes, 100)
        XCTAssertNil(store.fileURL(for: "6"))
        XCTAssertEqual(store.collection(.album, id: "a")?.removedIDs, ["6"])
        try await settle { !self.exists("6.mp4") }
        XCTAssertTrue(exists("5.mp4"))

        store.removeAll()
        XCTAssertTrue(store.downloadedTracks.isEmpty)
        XCTAssertTrue(store.collections.isEmpty)
        XCTAssertEqual(store.activeCount, 0)
        try await settle { !self.exists("5.mp4") }
    }
}

/// The segments of a track, which load several at a time and are written in order.
final class DownloadOrderTests: XCTestCase {
    private struct Refused: Error {}

    private actor Loads {
        private var now = 0
        private(set) var most = 0
        private(set) var started = 0
        func start() {
            now += 1
            started += 1
            most = max(most, now)
        }
        func end() { now -= 1 }
        var isIdle: Bool { now == 0 }
    }

    /// Loads `count` parts and gives the order they were used in.
    private func load(
        _ count: Int, quick: Duration, loads: Loads, delay: @escaping @Sendable (Int) -> Duration, failing: Int? = nil
    ) async -> (order: [Int], failed: Bool) {
        var order: [Int] = []
        do {
            try await DownloadStore.inOrder(count: count, window: 4, quick: quick) { index in
                await loads.start()
                do {
                    try await Task.sleep(for: delay(index))
                    if index == failing { throw Refused() }
                } catch {
                    await loads.end()
                    throw error
                }
                await loads.end()
                return Data([UInt8(index)])
            } use: { index, data in
                XCTAssertEqual(data, Data([UInt8(index)]))
                order.append(index)
            }
            return (order, false)
        } catch {
            return (order, true)
        }
    }

    func testPartsAreUsedInOrderWithFourAtATime() async {
        let loads = Loads()
        // Later parts of each four come first.
        let result = await load(40, quick: .seconds(60), loads: loads, delay: { .milliseconds(20 - 5 * ($0 % 4)) })
        XCTAssertEqual(result.order, Array(0..<40))
        XCTAssertFalse(result.failed)
        let most = await loads.most
        XCTAssertGreaterThan(most, 1)
        XCTAssertLessThanOrEqual(most, 4)
    }

    func testASlowConnectionLoadsOneAtATime() async {
        let loads = Loads()
        let result = await load(6, quick: .milliseconds(1), loads: loads, delay: { _ in .milliseconds(20) })
        XCTAssertEqual(result.order, Array(0..<6))
        let most = await loads.most
        XCTAssertEqual(most, 1)
    }

    func testAnErrorStopsTheRest() async {
        let loads = Loads()
        let result = await load(40, quick: .seconds(60), loads: loads, delay: { _ in .milliseconds(5) }, failing: 11)
        XCTAssertTrue(result.failed)
        XCTAssertEqual(result.order, Array(0..<result.order.count))
        XCTAssertLessThanOrEqual(result.order.count, 11)
        let started = await loads.started, isIdle = await loads.isIdle
        XCTAssertLessThan(started, 40)
        XCTAssertTrue(isIdle)
    }

    func testCancellingStopsTheRest() async {
        let loads = Loads()
        let task = Task { await self.load(100, quick: .seconds(60), loads: loads, delay: { _ in .milliseconds(50) }) }
        try? await Task.sleep(for: .milliseconds(120))
        task.cancel()
        let result = await task.value
        XCTAssertTrue(result.failed)
        XCTAssertLessThan(result.order.count, 100)
        let isIdle = await loads.isIdle
        XCTAssertTrue(isIdle)
    }
}
