import XCTest

/// The steps from musa/uitest/prepare.py.
private struct Replay: Decodable {
    let width: Double
    let height: Double
    let events: [Step]

    struct Step: Decodable {
        let index: Int
        let kind: String
        let gap: Double
        let screen: String
        var x: Double?
        var y: Double?
        var duration: Double?
        var points: [[Double]]?
        var text: String?
        var label: String?
    }
}

/// Plays back a session recorded on the phone and takes a screenshot after
/// every step. Musa runs in test mode against the fake Tidal server, so it
/// shows the recorded data. Runs only in the UI replay workflow, which sets
/// MUSA_REPLAY_EVENTS.
final class ReplayTests: XCTestCase {
    private var app: XCUIApplication!
    private var scaleX = 1.0
    private var scaleY = 1.0

    func testReplay() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MUSA_REPLAY_EVENTS"] else {
            throw XCTSkip("MUSA_REPLAY_EVENTS isn't set. The UI replay workflow sets it.")
        }
        let replay = try JSONDecoder().decode(Replay.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        // A step that fails, such as typing with no field focused, shouldn't
        // stop the replay. The screenshots show what happened.
        continueAfterFailure = true

        launch()
        pause(4)
        let frame = app.windows.firstMatch.frame
        if frame.width > 0, frame.height > 0 {
            scaleX = frame.width / replay.width
            scaleY = frame.height / replay.height
        }
        screenshot("0000 launch")

        var drifted = 0
        for step in replay.events {
            // A screenshot and its settle time come after each step, so wait
            // only for the rest of the recorded pause, up to 3 seconds.
            pause(min(max(step.gap - 1, 0.1), 3))
            var note = ""
            if let actual = currentScreen(), actual != step.screen {
                drifted += 1
                note = resync(from: actual, to: step.screen) ? " (back from \(actual))" : " (DRIFTED, showing \(actual))"
            }
            perform(step)
            pause(1)
            let label = step.label.map { " [\($0)]" } ?? ""
            screenshot(String(format: "%04d ", step.index) + "\(step.kind)\(label) on \(step.screen)\(note)")
        }
        print("Replay: \(drifted) of \(replay.events.count) steps started on another screen than recorded.")
    }

    /// The pages other than Home are built a moment after the launch. One
    /// that is opened before that, by a tap or a swipe, must be there anyway.
    func testTabsRightAfterTheLaunch() throws {
        guard ProcessInfo.processInfo.environment["MUSA_REPLAY_EVENTS"] != nil else {
            throw XCTSkip("Needs the fake Tidal server of the UI replay workflow.")
        }
        for tab in ["settings", "library", "search", "stats"] {
            launch()
            let button = app.descendants(matching: .any)["tab.\(tab)"]
            XCTAssertTrue(button.waitForExistence(timeout: 20))
            button.tap()
            let title = app.staticTexts[tab.capitalized]
            XCTAssertTrue(title.waitForExistence(timeout: 5), "\(tab) is empty after a tap at once")
            pause(0.6)
            XCTAssertEqual(currentScreen(), tab)
            screenshot("0000 at once \(tab)")
            app.terminate()
        }
    }

    private func launch() {
        let environment = ProcessInfo.processInfo.environment
        app = XCUIApplication()
        for key in ["MUSA_FAKE_TIDAL", "MUSA_USER_ID", "MUSA_COUNTRY", "MUSA_STATS_ADDRESS", "MUSA_STATS_TOKEN"] {
            app.launchEnvironment[key] = environment[key]
        }
        app.launch()
    }

    /// The screen Musa shows, as ContentView names it in test mode. Nil while
    /// a sheet covers it, since the name is behind the sheet then.
    private func currentScreen() -> String? {
        let element = app.staticTexts["musa.screen"]
        return element.exists ? element.label : nil
    }

    /// Goes back to the recorded tab, or to the tab's first screen, when the
    /// replay ended up elsewhere. Deeper paths can't be rebuilt by tapping.
    private func resync(from actual: String, to recorded: String) -> Bool {
        guard !actual.contains("|"), !recorded.contains("|") else { return false }
        let actualTab = actual.components(separatedBy: " > ")[0]
        let recordedTab = recorded.components(separatedBy: " > ")[0]
        let recordedIsRoot = !recorded.contains(" > ")
        guard actualTab != recordedTab || recordedIsRoot else { return false }
        let tab = app.descendants(matching: .any)["tab.\(recordedTab)"]
        guard tab.exists else { return false }
        tab.tap()
        pause(1.2)
        if actualTab == recordedTab || recordedIsRoot, currentScreen() != recorded, tab.exists {
            // Tapping the selected tab again goes back to its first screen.
            tab.tap()
            pause(1.2)
        }
        return currentScreen() == recorded
    }

    private func perform(_ step: Replay.Step) {
        switch step.kind {
        case "tap":
            point(step.x, step.y).tap()
        case "longPress":
            point(step.x, step.y).press(forDuration: step.duration ?? 0.6)
        case "drag":
            guard let points = step.points, let first = points.first, let last = points.last, points.count > 1 else { return }
            let distance = hypot((last[0] - first[0]) * scaleX, (last[1] - first[1]) * scaleY)
            let seconds = max(last[2], 0.05)
            point(first[0], first[1]).press(
                forDuration: 0.02,
                thenDragTo: point(last[0], last[1]),
                withVelocity: XCUIGestureVelocity(distance / seconds),
                thenHoldForDuration: 0
            )
        case "text":
            type(step.text ?? "")
        case "submit":
            // XCTest stops the whole test when it types with no field focused.
            if focusedField().exists { app.typeText("\n") }
        case "background":
            XCUIDevice.shared.press(.home)
        case "foreground":
            app.activate()
        case "relaunch":
            app.terminate()
            app.launch()
            pause(3)
        default:
            break
        }
    }

    /// Changes the focused field's text to `text`: deletes back to the part
    /// they share, then types the rest.
    private func type(_ text: String) {
        let focused = focusedField()
        // The recorded tap may have missed the field, for example when the
        // screen loaded more slowly than on the phone. Skip rather than stop.
        guard focused.exists else { return }
        // An empty field reports its prompt, such as "Tracks, albums,
        // artists", as its value.
        var current = focused.value as? String ?? ""
        if current == focused.placeholderValue { current = "" }
        let shared = zip(current, text).prefix { $0 == $1 }.count
        let deletions = current.count - shared
        var keys = String(repeating: XCUIKeyboardKey.delete.rawValue, count: deletions)
        keys += String(text.dropFirst(shared))
        if !keys.isEmpty { app.typeText(keys) }
    }

    private func focusedField() -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
    }

    /// A point recorded on the phone, scaled to the simulator's screen.
    private func point(_ x: Double?, _ y: Double?) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: (x ?? 0) * scaleX, dy: (y ?? 0) * scaleY))
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func pause(_ seconds: Double) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
