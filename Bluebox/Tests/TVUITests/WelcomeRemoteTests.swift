import XCTest

@MainActor
final class WelcomeRemoteTests: XCTestCase {
    func testFirstSelectOpensSetup() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-welcome"]
        app.launch()
        XCTAssertTrue(app.buttons["welcome.returning"].waitForExistence(timeout: 20))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Already Use Bluebox?"].waitForExistence(timeout: 6))
    }
}
