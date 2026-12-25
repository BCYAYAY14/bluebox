import XCTest

/// The welcome flow on a fresh install (`-welcome`), walked with taps: new to
/// Bluebox, a name, sources, three taste picks, Not Now, Start Watching, then
/// Finish Setting Up on Home. Saves screenshots when /tmp/bluebox-setup-shots exists.
@MainActor
final class WelcomeFlowUITests: XCTestCase {
    private let folder = "/tmp/bluebox-setup-shots"

    func testReturningUserCanOpenSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-welcome", "-intro"]
        app.launch()
        let returning = app.buttons["welcome.returning"]
        XCTAssertTrue(returning.waitForExistence(timeout: 20))
        returning.tap()
        let connect = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Connect to My Server")).firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 6))
        connect.tap()
        XCTAssertTrue(app.buttons["restoreBackupButton"].firstMatch.waitForExistence(timeout: 6))
    }

    func testWalkTheWelcomeFlow() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-welcome", "-setup-checklist"]
        app.launch()

        let new = app.buttons["welcome.new"]
        XCTAssertTrue(new.waitForExistence(timeout: 20))
        save("iphone-1-welcome")
        new.tap()

        let name = app.textFields["welcome.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Sam")
        save("iphone-2-profile")
        app.buttons["welcome.continue"].firstMatch.tap()

        XCTAssertTrue(app.staticTexts["Ready to Play"].waitForExistence(timeout: 5))
        save("iphone-3-sources")
        app.buttons["welcome.continue"].firstMatch.tap()

        XCTAssertTrue(app.staticTexts["Pick a Few You Like"].waitForExistence(timeout: 5))
        sleep(3)
        let posters = app.buttons.matching(identifier: "taste.poster")
        XCTAssertGreaterThanOrEqual(posters.count, 3)
        for i in 0..<min(3, posters.count) { posters.element(boundBy: i).tap() }
        XCTAssertTrue(app.buttons["welcome.continue"].label.contains("3"))
        save("iphone-4-taste")
        app.buttons["welcome.continue"].firstMatch.tap()

        XCTAssertTrue(app.staticTexts["New Episodes, When They Land"].waitForExistence(timeout: 5))
        save("iphone-5-notifications")
        app.buttons["Not Now"].tap()

        let finish = app.buttons["welcome.finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        save("iphone-6-done")
        finish.tap()

        // The tab last used comes back; Finish Setting Up is on Home.
        let home = app.tabBars.buttons["Home"]
        if home.waitForExistence(timeout: 5) { home.tap() }

        XCTAssertTrue(app.otherElements["setupChecklist"].waitForExistence(timeout: 10) || app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Finish Setting Up'")).firstMatch.waitForExistence(timeout: 5))
        save("iphone-7-home-checklist")
    }

    private func save(_ name: String) {
        guard FileManager.default.fileExists(atPath: folder) else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
}
