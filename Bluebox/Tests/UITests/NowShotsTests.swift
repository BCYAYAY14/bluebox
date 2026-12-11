import XCTest

/// Temporary: screenshots of the current screens for a design decision page.
@MainActor
final class NowShotsTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
    }

    func testLibraryShots() {
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Search"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Search"].tap()
        let field = app.searchFields.firstMatch
        if field.waitForExistence(timeout: 5) { field.tap(); field.typeText("steel\n") }
        Thread.sleep(forTimeInterval: 3)
        shoot("search")
        app.tabBars.buttons["Downloads"].tap()
        Thread.sleep(forTimeInterval: 2)
        shoot("downloads")
        app.tabBars.buttons["Home"].tap()
        let profile = app.buttons["profileMenu"].firstMatch
        if profile.waitForExistence(timeout: 10) {
            profile.tap()
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Settings")).firstMatch.tap()
            if app.buttons["settings.sources"].waitForExistence(timeout: 5) {
                app.buttons["settings.sources"].tap()
                Thread.sleep(forTimeInterval: 2)
                shoot("sources-1")
                app.swipeUp()
                Thread.sleep(forTimeInterval: 1)
                shoot("sources-2")
            }
        }
    }

    func testPlayerToolsShots() throws {
        guard let link = ProcessInfo.processInfo.environment["BLUEBOX_TEST_LINK"] else { throw XCTSkip("no link") }
        app.launchArguments += ["-test-link", link, "-player-popover", "tools"]
        app.launch()
        Thread.sleep(forTimeInterval: 15)
        shoot("player-tools")
        let picture = app.buttons["Picture"].firstMatch
        if picture.exists { picture.tap(); Thread.sleep(forTimeInterval: 1.5); shoot("player-tools-picture") }
    }

    func testPlayerControlsShot() throws {
        guard let link = ProcessInfo.processInfo.environment["BLUEBOX_TEST_LINK"] else { throw XCTSkip("no link") }
        app.launchArguments += ["-test-link", link]
        app.launch()
        let play = app.buttons["playPause"].firstMatch
        _ = play.waitForExistence(timeout: 30)
        Thread.sleep(forTimeInterval: 6)
        if !play.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap() }
        Thread.sleep(forTimeInterval: 0.8)
        shoot("player-controls")
    }

    func testPlayerErrorShot() throws {
        app.launchArguments += ["-test-link", "http://127.0.0.1:8765/missing.mkv"]
        app.launch()
        Thread.sleep(forTimeInterval: 25)
        shoot("player-error")
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
}
