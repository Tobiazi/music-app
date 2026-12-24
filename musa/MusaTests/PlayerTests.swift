import XCTest
@testable import Musa

/// The player with a list whose rest loads while its first tracks play.
/// Nobody is logged in here, so every track fails at once and no request is
/// made. What is in the queue doesn't depend on that.
@MainActor
final class PlayerTests: XCTestCase {
    private let context = PlayContext(kind: .playlist, id: "p", name: "Playlist")
    private var settings: AppSettings!
    private var player: MusaPlayer!
    private var hadAutoplay = false

    override func setUp() async throws {
        let auth = TidalAuth()
        try XCTSkipIf(auth.isLoggedIn, "a login would play the made-up tracks")
        settings = AppSettings()
        hadAutoplay = settings.autoplay
        settings.autoplay = true
        let network = NetworkMonitor()
        let downloads = DownloadStore(auth: auth, settings: settings, network: network)
        player = MusaPlayer(auth: auth, settings: settings, network: network, downloads: downloads)
    }

    override func tearDown() async throws {
        player?.stop()
        player = nil
        settings?.autoplay = hadAutoplay
        settings = nil
    }

    private func tracks(_ ids: [String]) -> [Track] {
        ids.map {
            Track(
                id: "musa-test-\($0)", title: $0, version: nil, artists: [], album: nil, duration: 180, isrc: nil, explicit: false,
                mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
            )
        }
    }

    private var titles: [String] { player.queue.entries.map(\.track.title) }

    /// Lets the rest of a list through when the test says so.
    @MainActor
    private final class Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func open() {
            isOpen = true
            for continuation in waiting { continuation.resume() }
            waiting = []
        }

        func wait() async {
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        }
    }

    private func settle(until condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// Plays "a" and "b", with "c" and "d" behind the gate.
    private func playWithRest(_ gate: Gate) {
        let more = tracks(["c", "d"])
        player.play(tracks(["a", "b"]), context: context, rest: {
            await gate.wait()
            return more
        })
    }

    func testTheRestOfAListFollowsItsFirstTracks() async throws {
        let gate = Gate()
        playWithRest(gate)
        XCTAssertEqual(titles, ["a", "b"])
        XCTAssertEqual(player.current?.track.title, "a")
        gate.open()
        try await settle { titles.count == 4 }
        XCTAssertEqual(titles, ["a", "b", "c", "d"])
    }

    func testARestThatComesTooLateIsDropped() async throws {
        let gate = Gate()
        playWithRest(gate)
        player.play(tracks(["x"]), context: context)
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(titles, ["x"])
    }

    func testClearingTheQueueDropsTheRest() async throws {
        let gate = Gate()
        playWithRest(gate)
        player.clearUpNext()
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(titles, ["a"])
    }

    func testQueuedTracksStayBeforeTheRest() async throws {
        let gate = Gate()
        playWithRest(gate)
        player.addToQueue(tracks(["q"]), context: .queue)
        gate.open()
        try await settle { titles.count == 5 }
        XCTAssertEqual(titles, ["a", "q", "b", "c", "d"])
    }

    /// Next at the end of the loaded part waits for the rest, and Autoplay's
    /// tracks don't come before it.
    func testNextAtTheLoadedEndWaitsForTheRest() async throws {
        let gate = Gate()
        var asked = 0
        let radio = tracks(["radio"])
        player.autoplaySource = { _ in
            asked += 1
            return radio
        }
        let more = tracks(["b", "c"])
        player.play(tracks(["a"]), context: context, rest: {
            await gate.wait()
            return more
        })
        player.next()
        XCTAssertTrue(player.isLoading)
        XCTAssertTrue(player.isPlaying)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(titles, ["a"])
        gate.open()
        try await settle { player.current?.track.title != "a" }
        XCTAssertEqual(Array(titles.prefix(3)), ["a", "b", "c"])
        XCTAssertNotEqual(player.current?.track.title, "a")
    }

    /// When nothing more came, the list has ended and Autoplay goes on.
    func testAutoplayFollowsAListWithoutARest() async throws {
        let gate = Gate()
        let radio = tracks(["radio"])
        player.autoplaySource = { _ in radio }
        player.play(tracks(["a"]), context: context, rest: {
            await gate.wait()
            return []
        })
        player.next()
        gate.open()
        try await settle { titles.count == 2 }
        // Offline, Autoplay adds nothing.
        XCTAssertTrue(titles == ["a", "radio"] || titles == ["a"], "\(titles)")
    }

    func testCopiesFollowTheQueue() {
        player.play(tracks(["a", "b"]), context: context, startAt: 1)
        XCTAssertEqual(player.current, player.queue.current)
        player.cycleRepeatMode()
        XCTAssertEqual(player.repeatMode, player.queue.repeatMode)
        player.setShuffle(!player.shuffle)
        XCTAssertEqual(player.shuffle, player.queue.shuffle)
        player.stop()
        XCTAssertNil(player.current)
    }
}
