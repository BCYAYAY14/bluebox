import XCTest

/// Send to Apple TV from the iPhone, against Bluebox running on an Apple TV
/// simulator on this Mac (left on Settings › Account & Sync). Skipped unless
/// /tmp/bluebox-handoff exists; saves its screenshots there.
@MainActor
final class SendToAppleTVTests: XCTestCase {
    private let folder = "/tmp/bluebox-handoff"

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: folder), "Create \(folder) and open Bluebox on an Apple TV simulator.")
        continueAfterFailure = false
    }

    func testSendsKeysToTheAppleTV() throws {
        let app = XCUIApplication()
        // A placeholder Real-Debrid key, so there's something to send.
        app.launchArguments = ["-ui-testing", "-demo-debrid", "-open-settings", "account"]
        app.launch()

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Send to Apple TV'")).firstMatch
        for _ in 0..<6 where !row.waitForExistence(timeout: 2) { app.swipeUp() }
        shot("0-account")
        XCTAssertTrue(row.exists)
        row.tap()

        // The TV turns up in the list.
        let tv = app.buttons.matching(identifier: "keyHandoffTV").firstMatch
        XCTAssertTrue(tv.waitForExistence(timeout: 20))
        shot("1-list")
        tv.tap()

        let code = app.staticTexts["keyHandoffCode"]
        let paired = code.waitForExistence(timeout: 15)
        shot("2-after-tap")
        XCTAssertTrue(paired)
        try code.label.write(toFile: "\(folder)/code.txt", atomically: true, encoding: .utf8)
        shot("2-code")
        // Time to screenshot the TV showing its number.
        Thread.sleep(forTimeInterval: 6)

        app.buttons["It Matches, Send"].tap()
        XCTAssertTrue(app.staticTexts["Sent"].waitForExistence(timeout: 15))
        shot("3-sent")
    }

    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/phone-\(name).png"))
    }
}
