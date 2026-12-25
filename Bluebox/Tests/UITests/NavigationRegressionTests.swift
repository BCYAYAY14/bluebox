import XCTest

@MainActor
final class NavigationRegressionTests: XCTestCase {
    func testLocalBackupPreview() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BLUEBOX_LOCAL_FIXTURE"] == "1",
                          "Put a test backup in the app’s Documents folder")
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-open-settings", "account"]
        app.launch()
        let restore = app.buttons["restoreBackupButton"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 20))
        restore.tap()
        let file = app.buttons["localBackupFile"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        XCTAssertTrue(file.label.contains("BlueboxFixture"))
        file.tap()
        XCTAssertTrue(app.staticTexts["backupDiffHeadline"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["confirmRestoreBackupButton"].exists)
    }

    func testBackupOpensFromFiles() throws {
        let provider = ProcessInfo.processInfo.environment["BLUEBOX_BACKUP_PROVIDER"] ?? ""
        try XCTSkipIf(provider.isEmpty, "Set BLUEBOX_BACKUP_PROVIDER to the app folder containing BlueboxFixture")
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.activate()
        let file = files.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "BlueboxFixture")).firstMatch
        if !file.waitForExistence(timeout: 4) {
            let browse = files.buttons["Browse"].firstMatch
            if browse.waitForExistence(timeout: 5) { browse.tap() }
            let local = files.staticTexts[UIDevice.current.userInterfaceIdiom == .pad ? "On My iPad" : "On My iPhone"].firstMatch
            if local.waitForExistence(timeout: 6) { local.tap() }
            let folder = files.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", provider)).firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 8))
            folder.tap()
        }
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.tap()
        XCTAssertTrue(app.staticTexts["backupDiffHeadline"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["confirmRestoreBackupButton"].exists)
    }

    func testBackupPicker() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BLUEBOX_BACKUP_FIXTURE"] == "1",
                          "Put a valid BlueboxFixture.blueboxbackup in local Files and enable BLUEBOX_BACKUP_FIXTURE")
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-open-settings", "account"]
        app.launch()
        let restore = app.buttons["restoreBackupButton"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 15))
        restore.tap()
        let choose = app.buttons["chooseBackupFileButton"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        choose.tap()
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "BlueboxFixture")).firstMatch
        let provider = ProcessInfo.processInfo.environment["BLUEBOX_BACKUP_PROVIDER"]
        for attempt in 0..<2 {
            if attempt == 1 {
                app.buttons["Choose Another File"].tap()
            }
            if !file.waitForExistence(timeout: 4) {
                let browse = app.buttons["Browse"].firstMatch
                if browse.waitForExistence(timeout: 6) { browse.tap() }
                let local = app.staticTexts[UIDevice.current.userInterfaceIdiom == .pad ? "On My iPad" : "On My iPhone"].firstMatch
                if local.waitForExistence(timeout: 10) { local.tap() }
                if let provider {
                    let folder = app.descendants(matching: .any).matching(
                        NSPredicate(format: "label BEGINSWITH %@", provider)).firstMatch
                    XCTAssertTrue(folder.waitForExistence(timeout: 10))
                    folder.tap()
                }
            }
            XCTAssertTrue(file.waitForExistence(timeout: 15))
            XCTAssertTrue(file.isEnabled)
            XCTAssertTrue(file.isHittable)
            file.tap()
            XCTAssertTrue(file.waitForNonExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["backupDiffHeadline"].waitForExistence(timeout: 10))
            let preview = XCTAttachment(screenshot: app.screenshot())
            preview.lifetime = .keepAlways
            add(preview)
        }
    }

    func testDownloadsBackButton() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-seed-screens", "-open-tab", "downloads"]
        app.launch()
        for id in ["Missing Subtitles", "downloadsQueueCard"] {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 15))
            button.tap()
            let back = app.buttons["topNavBack"].firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 5))
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.lifetime = .keepAlways
            add(shot)
            back.tap()
            XCTAssertTrue(button.waitForExistence(timeout: 5))
        }
    }

    func testSettingsSubpage() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-open-settings", "advanced"]
        app.launch()
        let diagnostics = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Torrent Diagnostics")).firstMatch
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 15))
        diagnostics.tap()
        XCTAssertTrue(app.staticTexts["Nothing yet. Stream a torrent and its numbers show up here."].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        if UIDevice.current.userInterfaceIdiom == .pad {
            app.buttons["settingsDetailBack"].tap()
        } else {
            app.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 5))
    }
}
