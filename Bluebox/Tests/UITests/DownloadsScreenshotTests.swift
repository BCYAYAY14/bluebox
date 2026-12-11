import XCTest

/// Walks the Downloads screens with the review library (`-seed-screens`: some
/// finished, some downloading, one waiting for Wi-Fi) and saves screenshots
/// for design review, with the menus opened from the top of the screen.
/// Skipped unless /tmp/bluebox-downloads-shots exists (create it to run this).
@MainActor
final class DownloadsScreenshotTests: XCTestCase {
    private let folder = "/tmp/bluebox-downloads-shots"
    private var app: XCUIApplication!
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    override func setUp() async throws {
        continueAfterFailure = true
        try XCTSkipUnless(FileManager.default.fileExists(atPath: folder), "Screenshots only on request")
        app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-seed-screens"]
    }

    func testScreenshotDownloads() {
        app.launch()
        go("Downloads")
        sleep(3)
        save("01-downloads")
        app.swipeUp(velocity: .slow)
        sleep(1)
        save("02-downloads-scrolled")
        app.swipeDown(velocity: .fast)
        sleep(1)

        // The ⋯ menu at the top of the page.
        let actions = app.buttons["downloadsActions"].firstMatch
        if actions.waitForExistence(timeout: 3) {
            actions.tap()
            sleep(1)
            save("03-actions-menu")
            dismissMenu()
        }

        let queue = app.buttons["downloadsQueueCard"].firstMatch
        if queue.waitForExistence(timeout: 3) {
            queue.tap()
            sleep(2)
            save("04-queue")
            back()
        }

        let show = app.buttons["downloadShowPoster"].firstMatch
        if show.waitForExistence(timeout: 3) {
            show.tap()
            sleep(3)
            save("05-show")
            app.swipeUp(velocity: .slow)
            sleep(1)
            save("06-show-scrolled")
            back()
        }

        // A poster's menu (long press) high up on the page.
        let movie = app.buttons["downloadPoster"].firstMatch
        scrollTo(movie)
        if movie.exists {
            movie.press(forDuration: 1.0)
            sleep(1)
            save("07-poster-menu")
            dismissMenu()
        }
    }

    func testScreenshotSeasonDownloadBar() {
        app.launch()
        go("Search")
        let field = app.searchFields.firstMatch.exists ? app.searchFields.firstMatch : app.textFields["searchField"].firstMatch
        guard field.waitForExistence(timeout: 5) else { return }
        field.tap()
        field.typeText("harbor")
        let result = app.buttons["Harbor Lights"].firstMatch
        guard result.waitForExistence(timeout: 5) else { return }
        result.tap()
        sleep(3)
        let bar = app.otherElements["seasonDownloadBar"].firstMatch
        let button = app.buttons["downloadSeason"].firstMatch
        scrollTo(button)
        sleep(1)
        save(bar.exists ? "10-title-season-bar" : "10-title-season")
        if button.exists {
            button.tap()
            sleep(1)
            save("11-season-download-menu")
            dismissMenu()
        }
    }

    private func go(_ tab: String) {
        let bar = app.tabBars.buttons[tab]
        if bar.waitForExistence(timeout: 3) { bar.tap(); return }
        let item = app.buttons["topNav.\(tab)"].firstMatch
        if item.waitForExistence(timeout: 3) { item.tap() }
    }

    private func back() {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        if button.exists { button.tap() } else { app.swipeRight() }
        sleep(1)
    }

    private func dismissMenu() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(1)
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    private func save(_ name: String) {
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: URL(fileURLWithPath: "\(folder)/\(device)-\(name).png"))
    }
}
