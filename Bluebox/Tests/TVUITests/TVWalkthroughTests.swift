import XCTest

/// Walks the Apple TV app with the Siri Remote and saves screenshots for
/// design review. Skipped unless /tmp/bluebox-tv-shots exists (create it to
/// run this).
final class TVWalkthroughTests: XCTestCase {
    private let folder = "/tmp/bluebox-tv-shots"
    @MainActor private var remote: XCUIRemote { .shared }

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: folder), "Create \(folder) to take Apple TV screenshots.")
        continueAfterFailure = true
    }

    @MainActor
    func testWalkthrough() throws {
        let app = launch()
        shot("01-home")

        // Down through the hero's buttons and into the rows.
        remote.press(.down); settle()
        shot("02-down")
        remote.press(.right); settle()
        shot("03-right")
        remote.press(.down); settle()
        shot("04-row")
        remote.press(.right); settle()
        shot("05-row-next")
        remote.press(.down); settle()
        shot("06-row-below")

        // Back to the tab bar, then across to Settings.
        remote.press(.menu); settle()
        shot("07-menu")
        for _ in 0..<4 { remote.press(.right); settle(0.6) }
        settle(2)
        shot("08-settings")
        for _ in 0..<3 { remote.press(.down); settle(0.6) }
        shot("09-settings-list")
        remote.press(.select); settle(1.5)
        shot("10-settings-page")
        remote.press(.down); settle()
        shot("11-settings-page-down")
        remote.press(.menu); settle()
        shot("12-settings-back")
        app.terminate()
    }

    /// A show's episodes as a row of stills, and the More menu with Start a Party.
    @MainActor
    func testEpisodeStillsAndMore() throws {
        _ = launch(["-open-title", "tmdb:tv:9100001"], showcase: false)
        settle(8)  // the page, so focus starts on Resume rather than the tab bar
        // The buttons, the tabs, the season row, then the stills.
        for _ in 0..<4 { remote.press(.down); settle(1.5) }
        shot("70-episode-stills")
        remote.press(.right); settle(1.5)
        shot("71-episode-stills-moved")
        // Back up to the buttons (season row, tabs, buttons), then along to More.
        for _ in 0..<3 { remote.press(.up); settle(0.8) }
        for _ in 0..<6 { remote.press(.right); settle(0.6) }
        shot("72-more-focused")
        remote.press(.select); settle(2)
        shot("73-more-menu")
        remote.press(.down); settle(1)
        shot("74-more-menu-down")
    }

    /// Settings › Sources: each source one row saying On or Off, pressed for its actions.
    @MainActor
    func testSourceRowActions() throws {
        _ = launch(["-open-tab", "settings", "-open-settings", "sources"])
        settle(3)
        remote.press(.down); settle(1)
        shot("80-sources-row-focused")
        remote.press(.select); settle(2)
        shot("81-sources-row-actions")
        remote.press(.menu); settle(1)
        remote.press(.down); settle(1)
        shot("82-sources-next-row")
    }

    /// The Top Shelf over the Home Screen, with Bluebox focused in the top row
    /// (the third icon there on the test simulator, after Settings and the test runner). It shows whatever the
    /// App Group's snapshot holds.
    @MainActor
    func testTopShelf() throws {
        _ = launch()
        remote.press(.home); settle(3)
        for _ in 0..<4 { remote.press(.up); settle(0.5) }
        for _ in 0..<5 { remote.press(.left); settle(0.5) }
        // Settings, the test runner, then Bluebox.
        remote.press(.right); settle(1)
        remote.press(.right); settle(6)
        // The Home Screen isn't Bluebox, so this skips `shot`'s focus read.
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: URL(fileURLWithPath: "\(folder)/60-top-shelf.png"))
    }

    /// A show's page, opened at launch (it once said "Couldn't load").
    @MainActor
    func testTitlePage() throws {
        // Not -showcase: its catalogue has no Harbor Lights.
        let app = launch(["-open-title", "tmdb:tv:9100001"], showcase: false)
        settle(3)
        shot("20-title")
        remote.press(.down); settle()
        shot("21-title-down")
        remote.press(.down); settle()
        shot("22-title-down2")
        app.terminate()
    }

    /// The player, on an MP4 (AVPlayer) and an MKV with a subtitle track (VLC), served
    /// from this Mac on port 8765 (/tmp/bluebox-tv-media). Skipped when nothing answers there.
    @MainActor
    func testPlayerMP4() throws { try player("test.mp4", prefix: "30") }

    @MainActor
    func testPlayerMKV() throws { try player("test.mkv", prefix: "40") }

    @MainActor
    private func player(_ file: String, prefix: String) throws {
        let url = "http://127.0.0.1:8765/\(file)"
        try XCTSkipUnless((try? Data(contentsOf: URL(string: url.replacingOccurrences(of: file, with: "sub.srt"))!)) != nil,
                          "Serve /tmp/bluebox-tv-media on port 8765 first.")
        let app = launch(["-test-link", url, "-log-focus"])
        settle(6)
        shot("\(prefix)-playing")
        remote.press(.right); settle(0.8)
        shot("\(prefix)-skipped")
        // Down: the tabs, with the first one's card. Up: into the card. Menu: back to the tab.
        remote.press(.down); settle(1.5)
        shot("\(prefix)-tabs")
        remote.press(.right); settle()
        shot("\(prefix)-tab-right")
        remote.press(.left); settle()
        shot("\(prefix)-tab-left")
        remote.press(.up); settle()
        shot("\(prefix)-in-card")
        remote.press(.menu); settle()
        shot("\(prefix)-back-to-tab")
        // Across the tabs, the card follows.
        remote.press(.right); settle(1.5)
        shot("\(prefix)-card2")
        remote.press(.menu); settle()
        shot("\(prefix)-tabs-closed")
        remote.press(.playPause); settle()
        shot("\(prefix)-paused")
        app.terminate()
    }

    @MainActor
    private func launch(_ extra: [String] = [], showcase: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-seed-screens", "-open-tab", "home"] + (showcase ? ["-showcase"] : []) + extra
        app.launch()
        settle(4)
        return app
    }

    private func settle(_ seconds: TimeInterval = 1.2) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func shot(_ name: String) {
        // Which element has focus, for reading the run back.
        let focused = XCUIApplication().descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        let label = focused.exists ? "\(focused.elementType.rawValue) '\(focused.label)' \(focused.identifier)" : "nothing"
        try? label.write(toFile: "\(folder)/\(name).focus.txt", atomically: true, encoding: .utf8)
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
}
