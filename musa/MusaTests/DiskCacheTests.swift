import XCTest
@testable import Musa

/// Saved pages: the order of reads and writes, and one account's saves
/// staying away from the next account.
final class DiskCacheTests: XCTestCase {
    private let key = "test-\(UUID().uuidString)"

    override func tearDown() {
        DiskCache.remove(key: key)
        super.tearDown()
    }

    func testALoadSeesTheSaveBeforeIt() async {
        for number in 0..<50 {
            DiskCache.saveLater([number], key: key)
            let read = await DiskCache.loadLater([Int].self, key: key)
            XCTAssertEqual(read, [number])
        }
        XCTAssertEqual(DiskCache.load([Int].self, key: key), [49])
        let other = await DiskCache.loadLater([String].self, key: key)
        XCTAssertNil(other, "another type, as after an update that changed the format")
    }

    func testADeleteWinsOverTheSaveBeforeIt() async {
        DiskCache.saveLater(Array(0..<100_000), key: key)
        DiskCache.remove(key: key)
        let read = await DiskCache.loadLater([Int].self, key: key)
        XCTAssertNil(read)
    }

    func testAPageInMemoryFollowsEverySave() async {
        DiskCache.saveLater(["a"], key: key)
        _ = await DiskCache.loadLater([String].self, key: key)
        DiskCache.save(["b"], key: key)
        let read = await DiskCache.loadLater([String].self, key: key)
        XCTAssertEqual(read, ["b"])
    }

    func testSavesOfTheAccountBeforeAreDropped() async {
        let before = DiskCache.account
        DiskCache.saveLater(["first account"], key: key)
        DiskCache.startNewAccount()
        let cleared = await DiskCache.loadLater([String].self, key: key)
        XCTAssertNil(cleared)
        // Work that began for the first account and ends only now.
        DiskCache.saveLater(["first account"], key: key, account: before)
        let late = await DiskCache.loadLater([String].self, key: key)
        XCTAssertNil(late)
        DiskCache.saveLater(["second account"], key: key)
        let read = await DiskCache.loadLater([String].self, key: key)
        XCTAssertEqual(read, ["second account"])
    }
}
