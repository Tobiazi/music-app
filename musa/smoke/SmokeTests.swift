import XCTest

/// Walks through Musa's screens with a made-up account, in the released
/// version and the new one. Each step prints SMOKE with its result and takes
/// a screenshot, and a failed step doesn't stop the rest.
final class SmokeTests: XCTestCase {
    private var app: XCUIApplication!
    private var count = 0

    override func setUp() { continueAfterFailure = true }

    func testWalk() {
        launch()
        check("home shows", find("tab.library", 20) != nil)
        pause(3); shot("home")
        tab("library")
        check("library lists playlists", find("Playlist 1", 10) != nil)
        shot("library")
        tap("Liked tracks")
        check("liked tracks show", find("Song 001", 10) != nil)
        pause(1.5); shot("liked")
        for _ in 0..<7 { app.swipeUp(velocity: .fast); pause(0.7) }
        pause(1.5)
        check("the last liked track shows after scrolling", find("Song 065", 5) != nil)
        shot("liked end")
        for _ in 0..<9 { app.swipeDown(velocity: .fast) }
        pause(1)
        tap("Song 003")
        pause(4); shot("playing in the mini player")
        // The title in the bar above the tabs.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86)).tap()
        pause(3)
        check("now playing opens", find("Next track", 5) != nil)
        check("it plays the tapped track", find("Song 003", 2) != nil)
        shot("now playing")
        tap("Next track")
        pause(3)
        check("next goes to the track after it", find("Song 004", 5) != nil)
        shot("next")
        tap("Previous track")
        pause(3)
        check("previous goes back", find("Song 003", 5) != nil)
        shot("previous")
        app.swipeUp()
        pause(2); shot("lower in now playing")
        app.swipeDown(); pause(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        pause(1.5); shot("closed now playing")
        tab("library"); tab("library")
        tap("Albums")
        check("albums show", find("Album 01", 10) != nil)
        pause(1.5); shot("albums")
        tap("Album 01")
        pause(3)
        check("the album has its tracks", find("Song 024", 8) != nil)
        shot("album")
        tab("library"); tab("library")
        tap("Artists")
        check("artists show", find("Artist 01", 10) != nil)
        pause(1); shot("artists")
        tap("Artist 01")
        pause(3); shot("artist")
        tab("library"); tab("library")
        pause(1)
        tap("Playlist 1")
        check("the playlist has its tracks", find("Song 002", 10) != nil)
        pause(1); shot("playlist")
        tab("search"); pause(1.5); shot("search")
        tab("stats"); pause(8); shot("stats")
        app.swipeUp(); pause(4); shot("stats lower")
        tab("settings"); pause(1.5); shot("settings")
        tab("home"); pause(1.5); shot("home again")
        XCUIDevice.shared.press(.home)
        pause(4)
        app.terminate()
        launch()
        check("the queue is there after a relaunch", find("Song 003", 10) != nil)
        pause(2); shot("relaunched")
    }

    /// Run in the new version on top of the old one's files, with the fake
    /// Tidal server stopped.
    func testUpgradedWithoutTidal() {
        launch()
        check("upgrade: the queue is there", find("Song 003", 15) != nil)
        pause(3); shot("upgraded home")
        tab("library")
        check("upgrade: playlists are there", find("Playlist 1", 10) != nil)
        pause(1); shot("upgraded library")
        tap("Liked tracks")
        check("upgrade: liked tracks are there", find("Song 001", 10) != nil)
        pause(2); shot("upgraded liked")
        tab("library"); tab("library")
        tap("Albums")
        check("upgrade: albums are there", find("Album 01", 10) != nil)
        pause(1); shot("upgraded albums")
        tab("library"); tab("library")
        tap("Artists")
        check("upgrade: artists are there", find("Artist 01", 10) != nil)
        pause(1); shot("upgraded artists")
        tab("stats"); pause(5); shot("upgraded stats")
    }

    // MARK: - Helpers

    private func launch() {
        let environment = ProcessInfo.processInfo.environment
        app = XCUIApplication()
        for key in ["MUSA_FAKE_TIDAL", "MUSA_USER_ID", "MUSA_COUNTRY", "MUSA_STATS_ADDRESS", "MUSA_STATS_TOKEN"] {
            app.launchEnvironment[key] = environment[key]
        }
        app.launch()
    }

    /// The first element with this text or id that can be tapped now.
    private func find(_ text: String, _ timeout: Double) -> XCUIElement? {
        let matches = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ OR label == %@ OR label BEGINSWITH %@", text, text, text + ",")
        )
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for index in 0..<min(matches.count, 8) {
                let element = matches.element(boundBy: index)
                if element.exists, element.isHittable { return element }
            }
            pause(0.3)
        } while Date() < end
        return nil
    }

    private func tap(_ text: String) {
        guard let element = find(text, 8) else { return check("tap \(text)", false) }
        element.tap()
        pause(1)
    }

    private func tab(_ name: String) {
        app.descendants(matching: .any)["tab.\(name)"].firstMatch.tap()
        pause(1)
    }

    private func check(_ what: String, _ isRight: Bool) {
        print("SMOKE \(isRight ? "ok" : "WRONG"): \(what)")
        XCTAssertTrue(isRight, what)
        if !isRight { shot("wrong \(what)") }
    }

    private func shot(_ name: String) {
        count += 1
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = String(format: "%04d ", count) + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
}
