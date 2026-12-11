import Domain
import Foundation
@testable import Playback
import Testing

/// "Try the Next Release": a release that fails, mid-stream or while it
/// opens, goes on to the next one, up to `maxRecoveries`, and the player
/// can tell it's still looking.
@MainActor
@Suite struct StreamRecoveryTests {
    let movie = NowPlayingItem(key: .movie(tmdbID: 7), title: "Seven")

    func make() -> (PlayerSession, MockEngine) {
        let engine = MockEngine()
        let s = PlayerSession(engine: engine, progress: MemoryProgress(), deviceID: "test")
        return (s, engine)
    }

    @Test func aFallbackThatFailsToOpenGoesOnToTheNext() async {
        let (s, engine) = make()
        s.maxRecoveries = 5
        engine.failLoad = .unreachable("dead")
        var asked: [String] = []
        s.onRecoverStream = { _, failed, _ in
            asked.append(failed.variant.id)
            // The second fallback is the one that opens.
            if asked.count == 2 { engine.failLoad = nil }
            return resource("r\(asked.count + 1)")
        }
        await s.start(movie, resource: resource("r1"))
        #expect(await waitUntil { s.currentResource?.variant.id == "r3" && s.snapshot.status == .playing })
        #expect(asked == ["r1", "r2"])
        #expect(engine.loads == 3)
        #expect(await waitUntil { !s.isRecovering })
        #expect(s.error == nil)
    }

    @Test func stopsAfterMaxRecoveries() async {
        let (s, engine) = make()
        s.maxRecoveries = 2
        engine.failLoad = .unreachable("dead")
        var asked = 0
        s.onRecoverStream = { _, _, _ in asked += 1; return resource("again\(asked)") }
        await s.start(movie, resource: resource("r1"))
        #expect(await waitUntil { asked == 2 && !s.isRecovering })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(asked == 2)
        #expect(s.error != nil)
    }

    @Test func saysItsRecoveringWhileTheSearchRuns() async {
        let (s, engine) = make()
        engine.failLoad = .unreachable("dead")
        var release = false
        s.onRecoverStream = { _, _, _ in
            while !release { try? await Task.sleep(for: .milliseconds(10)) }
            return nil
        }
        await s.start(movie, resource: resource("r1"))
        #expect(s.error != nil)
        #expect(s.isRecovering)
        release = true
        #expect(await waitUntil { !s.isRecovering })
        #expect(s.error != nil)  // nothing found: now the card
    }

    @Test func midStreamFailureRecoversAtThePlayhead() async {
        let (s, engine) = make()
        var asked = 0
        s.onRecoverStream = { _, _, _ in asked += 1; return resource("r2") }
        await s.start(movie, resource: resource("r1"))
        engine.advance(to: 300)
        engine.snapshot.status = .failed(.unreachable("gone"))
        #expect(await waitUntil { s.currentResource?.variant.id == "r2" && !s.isRecovering })
        #expect(asked == 1)
        #expect(engine.loadedStart == 300)
    }

    @Test func tellsTheAppBeforeEachItemLoads() async {
        let (s, engine) = make()
        var opened: [MediaKey] = []
        var loadsSeen: [Int] = []
        s.onItemOpening = { item in opened.append(item.key); loadsSeen.append(engine.loads) }
        await s.start(movie, resource: resource("r1"))
        #expect(opened == [movie.key])
        #expect(loadsSeen == [0])
    }
}

/// Between `beginClosing` and `end` the player is leaving: nothing may start it again.
@MainActor
@Suite struct ClosingSessionTests {
    let movie = NowPlayingItem(key: .movie(tmdbID: 8), title: "Eight")

    @Test func playCommandsAreIgnoredWhileClosing() async {
        let engine = MockEngine()
        let s = PlayerSession(engine: engine, progress: MemoryProgress(), deviceID: "test")
        await s.start(movie, resource: resource())
        s.beginClosing()
        #expect(engine.snapshot.status == .paused)
        s.togglePlayPause()  // the lock screen, AirPods
        #expect(engine.snapshot.status == .paused)
        s.scrub(to: 100)
        await s.endScrub(at: 100)
        #expect(engine.snapshot.status == .paused)
        await s.end()
    }

    @Test func closingCancelsUpNext() async {
        let engine = MockEngine()
        let next = NowPlayingItem(key: .movie(tmdbID: 9), title: "Nine")
        let s = PlayerSession(engine: engine, progress: MemoryProgress(), deviceID: "test",
                              nextProvider: { _ in (next, resource("n")) }, upNextCountdown: 30)
        await s.start(movie, resource: resource())
        engine.finish()
        #expect(await waitUntil { s.upNext != nil })
        s.beginClosing()
        #expect(s.upNext == nil)
        await s.end()
    }
}
