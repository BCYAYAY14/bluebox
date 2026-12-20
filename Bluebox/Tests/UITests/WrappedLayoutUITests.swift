import UIKit
import XCTest

@MainActor
final class WrappedLayoutUITests: XCTestCase {
    func testStorySurvivesRotationAndCanBeDismissed() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "The side buttons appear in a wide iPad window.")
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-seed-screens", "-open-wrapped", "-AppleLanguages", "(en)"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()
        let story = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Bluebox · ")).firstMatch
        XCTAssertTrue(story.waitForExistence(timeout: 30))
        let close = app.buttons["Close"].firstMatch
        let next = app.buttons["Next"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        for _ in 0..<14 {
            if !next.isEnabled { break }
            next.tap()
        }
        let share = app.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 6))
        for pose in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = pose
            RunLoop.current.run(until: Date().addingTimeInterval(1.4))
            XCTAssertEqual(app.frame.width > app.frame.height, pose.isLandscape)
            XCTAssertTrue(share.isHittable)
            XCTAssertTrue(app.frame.contains(share.frame))
            XCTAssertTrue(close.isHittable)
            XCTAssertTrue(app.frame.contains(close.frame))
            XCTAssertTrue(app.frame.contains(story.frame))
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = pose.isLandscape ? "Wrapped landscape" : "Wrapped portrait"
            shot.lifetime = .keepAlways
            add(shot)
        }
        close.tap()
        XCTAssertTrue(story.waitForNonExistence(timeout: 6))
    }
}
