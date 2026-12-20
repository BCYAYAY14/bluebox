import XCTest

@MainActor
final class ViewingDecisionsUITests: XCTestCase {
    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-ui-testing"]
        if !args.contains("-showcase") { app.launchArguments.append("-seed-screens") }
        if !args.contains("-open-tab") { app.launchArguments += ["-open-tab", "home"] }
        app.launchArguments += args
        app.launch()
        return app
    }

    private func capture(_ name: String) {
        // The focus engine reports its destination before the animation ends.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testPhoneTypesInSearch() {
        let app = launch(["-open-tab", "search", "-phone-type", "Harbor"])
        let field = app.textFields["searchField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Harbor"), object: field)
        wait(for: [typed], timeout: 10)
        capture("Search")
    }

    func testSettings() {
        let app = launch(["-open-tab", "settings"])
        XCTAssertTrue(app.textFields["settings.search"].firstMatch.waitForExistence(timeout: 20))
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.down)
        capture("Settings")
    }

    func testPlayerControlsOnLocalVideo() throws {
        let base = "http://127.0.0.1:8765/"
        try XCTSkipUnless((try? Data(contentsOf: URL(string: base + "sub.srt")!)) != nil,
                          "Serve the MP4 and SRT from the TV walkthrough on port 8765.")
        let app = launch(["-test-link", base + "test.mp4"])
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        let remote = XCUIRemote.shared
        remote.press(.down)
        let tracks = app.buttons["tvPlayer.tracks"].firstMatch
        XCTAssertTrue(tracks.waitForExistence(timeout: 12))
        capture("Playback")
        remote.press(.select)
        capture("Tracks")
        remote.press(.menu)
        XCTAssertTrue(tracks.wait(for: \.hasFocus, toEqual: true, timeout: 6))
    }

    // Run the artwork catalogue before the progress fixtures share this app container.
    func testArtwork() {
        let app = launch(["-showcase"])
        XCTAssertTrue(app.buttons["resume:tmdb:movie:358332"].firstMatch.waitForExistence(timeout: 20))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        capture("Showcase")
    }

    func testArtworkTitle() {
        let app = launch(["-showcase", "-open-title", "tmdb:movie:358332"])
        XCTAssertTrue(app.buttons["playButton"].firstMatch.waitForExistence(timeout: 20))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        capture("Art title")
    }

    func testResumeIsFirstAndBackDismisses() {
        let app = launch(["-show-switch-failure"])
        let first = app.buttons["Resume Previous Release"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 30))
        XCTAssertTrue(first.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        capture("Resume first")
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(app.buttons["Try Again"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
    }

    func testPhoneSwipeMovesNativeFocusThenTheSiriRemoteTakesOver() {
        let app = launch(["-phone-swipe"])
        let orbit = app.buttons["resume:tmdb:tv:9100002"].firstMatch
        XCTAssertTrue(orbit.waitForExistence(timeout: 30))
        XCTAssertTrue(orbit.wait(for: \.hasFocus, toEqual: true, timeout: 12))
        capture("Phone swipe")
        XCUIRemote.shared.press(.right)
        let harbor = app.buttons["resume:tmdb:tv:9100001"].firstMatch
        XCTAssertTrue(harbor.wait(for: \.hasFocus, toEqual: true, timeout: 8))
    }

    func testBackReturnsToMore() {
        let app = launch(["-open-title", "tmdb:tv:9100001"])
        let more = app.buttons["moreActions"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        let remote = XCUIRemote.shared
        if !app.buttons["playButton"].firstMatch.hasFocus { remote.press(.down) }
        for _ in 0..<7 {
            if more.hasFocus { break }
            remote.press(.right)
        }
        XCTAssertTrue(more.hasFocus)
        remote.press(.select)
        let panel = app.descendants(matching: .any)["blueboxMenuPanel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 15))
        capture("More open")
        remote.press(.menu)
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(more.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        capture("Back to More")
        for _ in 0..<3 {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        capture("Episodes")
    }
}
