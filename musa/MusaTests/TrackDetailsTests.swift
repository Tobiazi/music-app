import XCTest
@testable import Musa

/// The saved track details, which are read on another thread at a launch.
@MainActor
final class TrackDetailsTests: XCTestCase {
    private let files = FileManager.default
    private let file = TrackDetailsStore.fileURL
    private var kept: Data?

    override func setUp() async throws {
        kept = try? Data(contentsOf: file)
        try? files.removeItem(at: file)
    }

    override func tearDown() async throws {
        try? files.removeItem(at: file)
        for name in asideNames { try? files.removeItem(at: file.deletingLastPathComponent().appending(path: name)) }
        try kept?.write(to: file)
    }

    private var asideNames: [String] {
        ((try? files.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? [])
            .filter { $0.hasPrefix("track-details.bad-") }
    }

    private func store(early: EarlyLoad<TrackDetailsStore.Saved>?) -> TrackDetailsStore {
        let auth = TidalAuth()
        let downloads = DownloadStore(auth: auth, settings: AppSettings(), network: NetworkMonitor())
        return TrackDetailsStore(catalog: TidalCatalog(auth: auth), downloads: downloads, early: early)
    }

    func testTheDetailsReadEarlyAreTheSavedOnes() throws {
        let saved = ["1": TrackDetails(id: "1", status: .complete, genres: ["Pop"], bpm: 116)]
        try JSONEncoder().encode(saved).write(to: file)
        XCTAssertEqual(store(early: TrackDetailsStore.startLoading()).details, saved)
        XCTAssertEqual(store(early: nil).details, saved)
    }

    func testNoFileGivesNoDetails() {
        XCTAssertTrue(store(early: TrackDetailsStore.startLoading()).details.isEmpty)
        XCTAssertTrue(asideNames.isEmpty)
    }

    func testAFileThatCannotBeReadIsKeptAside() throws {
        try Data("not details".utf8).write(to: file)
        XCTAssertTrue(store(early: TrackDetailsStore.startLoading()).details.isEmpty)
        XCTAssertFalse(files.fileExists(atPath: file.path))
        XCTAssertEqual(asideNames.count, 1)
    }
}
