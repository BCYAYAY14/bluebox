import XCTest

/// iPhone player checks against a real stream. Needs a video served over HTTP
/// with ranges (a slow one shows seeks that take a while to land), passed as
/// `TEST_RUNNER_BLUEBOX_TEST_LINK=http://127.0.0.1:8765/test.mkv`; skipped
/// without it.
@MainActor
final class PhonePlayerTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
    }

    /// Drag the timeline forward: the play button comes back once the finger
    /// lifts, and the position never falls back to before the drag while the
    /// seek lands. Then close, photographing the way out.
    func testScrubThenClose() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone only")
        guard let link = ProcessInfo.processInfo.environment["BLUEBOX_TEST_LINK"] else {
            throw XCTSkip("Set TEST_RUNNER_BLUEBOX_TEST_LINK to a served video")
        }
        app.launchArguments += ["-test-link", link]
        app.launch()

        let timeline = app.descendants(matching: .any)["Playback position"].firstMatch
        let playPause = app.buttons["playPause"].firstMatch
        XCTAssertTrue(playPause.waitForExistence(timeout: 30), "The player never opened")
        // Let it play a few seconds so there is a "before" to fall back to.
        waitUntil(timeout: 30) { (self.position(timeline) ?? 0) >= 4 }
        let before = position(timeline) ?? 0
        showControls(playPause)

        let start = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let end = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        start.press(forDuration: 0.2, thenDragTo: end)

        // For the next eight seconds: where the timeline says it is.
        var seen: [Double] = []
        var playHittableSoon = false
        let started = Date()
        while Date().timeIntervalSince(started) < 8 {
            if !timeline.exists { showControls(playPause) }
            if let p = position(timeline) { seen.append(p) }
            if Date().timeIntervalSince(started) < 3, playPause.exists, playPause.isHittable { playHittableSoon = true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        let log = XCTAttachment(string: "before \(before)\nafter release: \(seen.map { String(Int($0)) }.joined(separator: " "))")
        log.name = "positions"; log.lifetime = .keepAlways
        add(log)
        showControls(playPause)
        XCTAssertTrue(playHittableSoon || playPause.isHittable, "The play button didn't come back after the drag")
        let target = seen.first ?? 0
        XCTAssertGreaterThan(target, before + 60, "The drag didn't move the film")
        XCTAssertFalse(seen.contains { $0 < target - 30 }, "The position fell back after the seek: \(seen)")
        shoot("after-scrub")

        // Close, photographing the way out as fast as screenshots allow.
        showControls(playPause)
        app.buttons["closePlayer"].firstMatch.tap()
        for i in 0..<12 { shoot(String(format: "close-%02d", i)) }
    }

    private func showControls(_ playPause: XCUIElement) {
        if playPause.isHittable { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        _ = playPause.waitForExistence(timeout: 2)
    }

    /// The timeline's value, "1:23 of 25:00", as seconds.
    private func position(_ timeline: XCUIElement) -> Double? {
        guard timeline.exists, let value = timeline.value as? String,
              let first = value.components(separatedBy: " of ").first else { return nil }
        let parts = first.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { Thread.sleep(forTimeInterval: 0.5) }
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
}
