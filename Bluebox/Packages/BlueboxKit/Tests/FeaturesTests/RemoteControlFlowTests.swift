import Domain
@testable import Features
import Foundation
import Persistence
import Playback
import Subtitles
import Sync
import Testing

/// The remote end to end: a Mac's `RemoteControl` with a real `PlayerSession`
/// and a phone's, talking over an in-memory channel that can drop messages
/// and go offline the way Realtime does. One test per way it used to fail.
@MainActor
@Suite(.serialized) struct RemoteControlFlowTests {
    static let fast = RemoteControl.Timing(tick: .milliseconds(40), retries: [.milliseconds(80), .milliseconds(80), .milliseconds(80)],
                                           settle: .milliseconds(10), helloUntilHeard: 0.1, helloUntilHeardFor: 30)

    struct Pair {
        let hub: FakeRemoteHub
        let mac: RemoteControl
        let phone: RemoteControl
        let macLink: FakeRemoteLink
        let phoneLink: FakeRemoteLink
        let engine: RemoteTestEngine
        let player: PlayerSession
    }

    func pair(macFirst: Bool = false, macClock: @escaping () -> Date = { Date() }) async throws -> Pair {
        let hub = FakeRemoteHub()
        let engine = RemoteTestEngine()
        let player = PlayerSession(engine: engine, progress: try LibraryStore.make(inMemory: true))
        await player.start(NowPlayingItem(key: .movie(tmdbID: 1), title: "Severance"), resource: Self.resource)
        let mac = RemoteControl(defaults: Self.defaults(), now: macClock, timing: Self.fast)
        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        let macLink = hub.link("mac"), phoneLink = hub.link("phone")
        if macFirst {
            mac.update(wanted: true, player: player, makeChannel: macLink.make)
            #expect(await until { mac.channelState == .joined })
        }
        phone.update(wanted: true, player: nil, makeChannel: phoneLink.make)
        if !macFirst { mac.update(wanted: true, player: player, makeChannel: macLink.make) }
        return Pair(hub: hub, mac: mac, phone: phone, macLink: macLink, phoneLink: phoneLink, engine: engine, player: player)
    }

    // MARK: Delivery

    @Test func theKeyboardCanClearSearchButCannotRetargetALateEdit() {
        let search = RemoteKeyboard(host: "tv", field: nil)
        #expect(search.action("", sent: "", host: "tv", focus: nil) == nil)
        #expect(search.action("", sent: "Dune", host: "tv", focus: nil) == .go(.search("")))
        #expect(search.action("Dune", sent: "", host: "mac", focus: nil) == nil)
        let field = RemoteKeyboard(host: "tv", field: "search")
        #expect(field.action("Dune", sent: "", host: "tv", focus: "search") == .text("Dune"))
        #expect(field.action("Dune", sent: "", host: "tv", focus: "other") == nil)
        #expect(field != RemoteKeyboard(host: "tv", field: "search"))
    }

    @Test func changingAccountWhileSignedInReplacesTheChannelAndClearsTheTarget() async {
        let server = URL(string: "https://example.invalid")!
        let first = FakeRemoteHub(), second = FakeRemoteHub()
        let old = first.link("old"), new = second.link("new")
        await old.start()
        await new.start()
        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        defer { phone.update(wanted: false, player: nil, makeChannel: second.link("phone").make) }
        phone.update(wanted: true, player: nil, identity: .init(server: server, userID: "one"), makeChannel: first.link("phone").make)
        #expect(await until { phone.channelState == .joined })
        _ = await old.send(.device(.init(id: "old", name: "Old TV", kind: .appleTV, controllable: true)))
        #expect(await until { phone.controlled?.id == "old" })
        phone.target = "old"
        phone.update(wanted: true, player: nil, identity: .init(server: server, userID: "two"), makeChannel: second.link("phone").make)
        #expect(phone.target == nil)
        #expect(phone.devices.isEmpty)
        #expect(await until { phone.channelState == .joined })
        _ = await old.send(.device(.init(id: "old", name: "Old TV", kind: .appleTV, controllable: true)))
        _ = await new.send(.device(.init(id: "new", name: "New TV", kind: .appleTV, controllable: true)))
        #expect(await until { phone.controlled?.id == "new" })
        #expect(phone.devices.map(\.id) == ["new"])
    }

    @Test func aDroppedSearchCannotReopenAfterHome() async throws {
        let p = await appPair()
        p.hub.dropCommands = true
        p.phone.send(.go(.search("Dune")))
        #expect(await until { p.hub.sent.contains { if case .command = $0 { true } else { false } } })
        p.hub.dropCommands = false
        p.phone.send(.go(.home))
        #expect(await until { p.handler.log.contains("go home") })
        try await Task.sleep(for: .milliseconds(160))
        #expect(p.handler.log == ["go home"])
    }

    @Test func disconnectDropsCommandsQueuedBehindASeek() async throws {
        let p = try await pair()
        #expect(await until { p.phone.nowPlaying != nil })
        p.engine.holdSeek = true
        p.phone.send(.seek(42))
        #expect(await until { p.engine.seekGate != nil })
        let gate = try #require(p.engine.seekGate)
        p.phone.send(.audio("a2"))
        #expect(await until { p.hub.sent.filter { if case .ack = $0 { true } else { false } }.count >= 2 })
        p.mac.update(wanted: false, player: p.player, makeChannel: p.macLink.make)
        gate.resume()
        #expect(await until { p.engine.snapshot.position == 42 })
        for _ in 0..<10 { await Task.yield() }
        #expect(p.engine.snapshot.selectedAudioID == "a1")
    }

    @Test func requestTitlesRequireTheOpenRemoteAndTheSelectedTV() async throws {
        let hub = FakeRemoteHub()
        let phone = RemoteControl(defaults: Self.defaults(id: "phone"), now: { Date() }, timing: Self.fast)
        let tv = hub.link("tv"), link = hub.link("phone")
        await tv.start()
        phone.acceptsRequests = true
        phone.screenOpen = true
        phone.update(wanted: true, player: nil, makeChannel: link.make)
        #expect(await until { phone.channelState == .joined })
        _ = await tv.send(.device(RemoteDevice(id: "tv", name: "TV", kind: .appleTV, controllable: true)))
        #expect(await until { phone.controlled?.id == "tv" })
        #expect(await until { hub.sent.contains { if case .device(let d) = $0 { d.requestTarget == "tv" } else { false } } })
        _ = await tv.send(.requestTitle(from: "other", to: "phone", title: "Wrong TV"))
        _ = await tv.send(.requestTitle(from: "tv", to: "other", title: "Wrong phone"))
        _ = await tv.send(.requestTitle(from: "tv", to: "phone", title: "Sintel"))
        #expect(await until { phone.requestedTitle != nil })
        #expect(phone.requestedTitle == "Sintel")
        phone.screenOpen = false
        #expect(phone.requestedTitle == nil)
        _ = await tv.send(.requestTitle(from: "tv", to: "phone", title: "Closed"))
        _ = await tv.send(.device(RemoteDevice(id: "tv", name: "Renamed", kind: .appleTV, controllable: true)))
        #expect(await until { phone.controlled?.name == "Renamed" })
        #expect(phone.requestedTitle == nil)
    }

    /// Was: a command sent while the Mac reconnected (every 40 minutes for a
    /// new token, on any network blip, after sleep) vanished, and the remote
    /// snapped back four seconds later.
    @Test func aCommandSentWhileTheMacReconnectsStillLands() async throws {
        let p = try await pair()
        #expect(await until { p.phone.nowPlaying != nil })
        p.macLink.goOffline()
        p.phone.send(.seek(600))
        #expect(p.phone.nowPlaying.map { abs($0.position - 600) < 2 } == true)  // drawn at once
        try await Task.sleep(for: .milliseconds(100))
        p.macLink.comeBack()
        #expect(await until { p.engine.seeks.contains(600) })
        #expect(await until { p.phone.nowPlaying.map { abs($0.position - 600) < 2 } == true })
        // Amber while its resends went unanswered, if the Mac was away that long; green once one lands.
        #expect(await until { p.phone.connection == .connected })
    }

    /// A retry the Mac already applied is acknowledged again but not applied twice.
    @Test func aRetriedCommandIsAppliedOnce() async throws {
        let p = try await pair()
        #expect(await until { p.phone.nowPlaying != nil })
        p.hub.dropAcks(1)
        p.phone.send(.seek(300))
        #expect(await until { p.hub.sent.filter { if case .command = $0 { true } else { false } }.count >= 2 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(p.engine.seeks.filter { $0 == 300 }.count == 1)
        // Retries stop once acknowledged.
        let commands = p.hub.sent.filter { if case .command = $0 { true } else { false } }.count
        try await Task.sleep(for: .milliseconds(300))
        #expect(p.hub.sent.filter { if case .command = $0 { true } else { false } }.count == commands)
    }

    /// Was: nothing said the Mac had gone deaf; the pick just undid itself.
    @Test func aMacThatNeverAnswersIsShownAsSuch() async throws {
        let p = try await pair()
        #expect(await until { p.phone.nowPlaying != nil })
        p.hub.dropCommands = true
        p.phone.send(.audio("a2"))
        #expect(p.phone.nowPlaying?.audioID == "a2")  // drawn at once
        #expect(await until(.seconds(2)) { p.phone.connection == .notAnswering })
        #expect(p.phone.nowPlaying?.audioID == "a1")  // the Mac's word again
        // Its states kept coming, so the channel works: no reconnect, which would only drop a good socket.
        #expect(p.phoneLink.reconnects == 0)
        // The next acknowledged command clears it.
        p.hub.dropCommands = false
        p.phone.send(.audio("a2"))
        #expect(await until { p.phone.connection == .connected && p.engine.snapshot.selectedAudioID == "a2" })
    }

    /// Was: quick ±10 taps went out in separate tasks and could land in either order.
    @Test func quickSkipsLandInOrder() async throws {
        let p = try await pair()
        #expect(await until { p.phone.nowPlaying != nil })
        let start = try #require(p.phone.nowPlaying).position
        for _ in 0..<5 { p.phone.skip(by: 10) }
        #expect(await until { p.engine.seeks.count >= 5 })
        #expect(p.engine.seeks == p.engine.seeks.sorted())
        #expect(abs(try #require(p.engine.seeks.last) - (start + 50)) < 1.5)
    }

    /// Was: Next Episode could be sent twice to a Mac from before acks, which
    /// would skip two; such a Mac gets each command once.
    @Test func olderMacsAreNotRetried() async throws {
        let hub = FakeRemoteHub()
        let oldMac = hub.link("old-mac"), phoneLink = hub.link("phone")
        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        oldMac.bind(onMessage: { _ in }, onState: { _ in })
        await oldMac.start()
        phone.update(wanted: true, player: nil, makeChannel: phoneLink.make)
        #expect(await until { phone.channelState == .joined })
        let old = RemoteNowPlaying(deviceID: "old", deviceName: "Old", title: "T", position: 0, duration: 100, paused: false, hasNext: true,
                                   seq: 1, version: nil)
        await oldMac.send(.state(old))
        #expect(await until { phone.nowPlaying != nil })
        phone.send(.nextEpisode)
        try await Task.sleep(for: .milliseconds(500))
        #expect(hub.sent.filter { if case .command = $0 { true } else { false } }.count == 1)
    }

    // MARK: Joining

    /// Was: the phone's hello could be lost (the Mac mid-reconnect), and then
    /// nothing showed until the Mac's slow publish, up to 15 s later.
    @Test func aLostHelloIsSaidAgain() async throws {
        let hub = FakeRemoteHub()
        let engine = RemoteTestEngine()
        let player = PlayerSession(engine: engine, progress: try LibraryStore.make(inMemory: true))
        await player.start(NowPlayingItem(key: .movie(tmdbID: 1), title: "Severance"), resource: Self.resource)
        let mac = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        mac.update(wanted: true, player: player, makeChannel: hub.link("mac").make)
        #expect(await until { mac.channelState == .joined })
        try await Task.sleep(for: .milliseconds(100))  // its join-time state went out to nobody

        hub.dropHellos(1)
        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        phone.update(wanted: true, player: nil, makeChannel: hub.link("phone").make)
        #expect(await until(.seconds(1)) { phone.nowPlaying?.title == "Severance" })
    }

    /// Was: a relaunched Mac started its seq at 1 again, and a phone that had
    /// seen the old one ignored every state from the new one.
    @Test func aRelaunchedMacIsHeard() async throws {
        let p = try await pair()
        #expect(await until { p.phone.nowPlaying != nil })
        let before = try #require(p.phone.nowPlaying).seq
        // The Mac quits without a farewell and comes back as a new process, with the same device ID.
        p.macLink.goOffline()
        p.mac.update(wanted: false, player: nil, makeChannel: p.macLink.make)
        let relaunched = RemoteControl(defaults: Self.defaults(id: p.mac.deviceID), now: { Date().addingTimeInterval(5) },
                                       timing: Self.fast)
        let link = p.hub.link("mac-2")
        relaunched.update(wanted: true, player: p.player, makeChannel: link.make)
        #expect(await until { (p.phone.nowPlaying?.seq ?? 0) > before })
    }

    // MARK: The whole app (protocol 3)

    struct AppPair {
        let hub: FakeRemoteHub
        let mac: RemoteControl
        let phone: RemoteControl
        let handler: FakeAppHandler
    }

    /// A controllable Mac with nothing playing, and a phone that has chosen it.
    func appPair() async -> AppPair {
        let hub = FakeRemoteHub()
        let handler = FakeAppHandler()
        let mac = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        mac.handler = handler
        handler.remote = mac
        mac.update(wanted: true, controllable: true, player: nil, makeChannel: hub.link("mac").make)
        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        phone.update(wanted: true, player: nil, makeChannel: hub.link("phone").make)
        _ = await until { phone.devices.count == 1 }
        phone.target = phone.devices.first?.id
        return AppPair(hub: hub, mac: mac, phone: phone, handler: handler)
    }

    /// The Mac announces itself when it joins, and the phone hears it whenever
    /// it joined, so "Play on" lists it without anything playing.
    @Test func aControllableMacIsListedWithNothingPlaying() async {
        let p = await appPair()
        #expect(p.phone.devices.map(\.id) == [p.mac.deviceID])
        #expect(p.phone.devices.first?.controllable == true)
        #expect(p.phone.devices.first?.version == RemoteDevice.currentVersion)
        #expect(p.phone.nowPlaying == nil)
    }

    /// Go, move, select and play reach the Mac's app, once each, in order,
    /// even when acks are lost and the phone resends them.
    @Test func appCommandsLandOnceAndInOrder() async {
        let p = await appPair()
        p.hub.dropAcks(2)
        p.phone.send(.go(.title(.movie(tmdbID: 7))))
        p.phone.send(.move(.right))
        p.phone.send(.move(.right))
        p.phone.send(.select)
        #expect(await until { p.handler.log.count >= 4 })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(p.handler.log == ["go title(tmdb:movie:7)", "move right", "move right", "select"])
    }

    /// The better remote's commands reach the Mac's app in order. A scroll
    /// while the fingers move and a pointer move are sent once, never
    /// acknowledged or retried; the scroll's last message (the coast) is.
    @Test func theBetterRemotesCommandsLand() async {
        let p = await appPair()
        p.phone.send(.jump(RemoteJump(.right, count: 3)))
        p.phone.send(.scroll(RemoteScroll(dx: 0, dy: 40)))
        p.phone.send(.pointer(RemotePointerMove(dx: 5, dy: -2)))
        p.phone.send(.scroll(RemoteScroll(dx: 0, dy: 10, velocityX: 0, velocityY: 900)))
        p.phone.send(.menu)
        #expect(await until { p.handler.log.count >= 5 })
        #expect(p.handler.log == ["jump right 3", "scroll 40", "pointer 5,-2", "scroll 10 coast", "menu"])
        let acked = Set(p.hub.sent.compactMap { if case .ack(let a) = $0 { a.commandID } else { nil } })
        let continuous = p.hub.sent.compactMap { m -> UUID? in
            guard case .command(let c) = m, c.action.isContinuous else { return nil }
            return c.id
        }
        #expect(continuous.count == 2)
        #expect(continuous.allSatisfy { !acked.contains($0) })
    }

    /// Opening a stream can take a minute: the moves and Back sent meanwhile
    /// land at once, not after it.
    @Test func aSlowPlayDoesntHoldUpWhatFollows() async {
        let p = await appPair()
        p.handler.playTakes = .seconds(5)
        p.phone.send(.play(RemotePlay(key: .movie(tmdbID: 9), title: "Dune")))
        #expect(await until { p.handler.log.contains("play Dune") })
        p.phone.send(.move(.right))
        p.phone.send(.go(.back))
        #expect(await until { p.handler.log.contains("move right") && p.handler.log.count >= 3 })
        #expect(!p.handler.log.contains("opened Dune"))
    }

    /// The screen carries the Mac's player too, so a phone that misses every
    /// state still shows the player's controls, and drops them when it closes.
    @Test func theScreenCarriesThePlayer() async throws {
        let hub = FakeRemoteHub()
        hub.dropStates = true
        let handler = FakeAppHandler()
        let player = PlayerSession(engine: RemoteTestEngine(), progress: try LibraryStore.make(inMemory: true))
        await player.start(NowPlayingItem(key: .movie(tmdbID: 3), title: "Dune"), resource: Self.resource)
        let mac = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        mac.handler = handler
        mac.update(wanted: true, controllable: true, player: player, makeChannel: hub.link("mac").make)
        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        phone.update(wanted: true, player: nil, makeChannel: hub.link("phone").make)
        #expect(await until { phone.devices.count == 1 })
        phone.target = mac.deviceID
        phone.send(.move(.down))
        #expect(await until { phone.nowPlaying?.title == "Dune" })
        mac.update(wanted: true, controllable: true, player: nil, makeChannel: hub.link("mac").make)
        #expect(await until { phone.nowPlaying == nil })
    }

    /// The Mac reports where it is and what's highlighted; the phone's Touch pad names it.
    @Test func theScreenFollowsTheHighlight() async {
        let p = await appPair()
        p.handler.focused = ("episode:x", "3 · In Perpetuity")
        p.phone.send(.move(.down))
        #expect(await until { p.phone.screen?.focusedLabel == "3 · In Perpetuity" })
        #expect(p.phone.screen?.title == "Severance")
    }

    /// Play on the phone goes to the chosen Mac (and opens the remote); with
    /// This iPhone chosen it plays here.
    @Test func playGoesToTheChosenDevice() async {
        let p = await appPair()
        let play = RemotePlay(key: .movie(tmdbID: 9), title: "Dune")
        let before = p.phone.presentRequest
        #expect(p.phone.playOnTarget(play))
        #expect(p.phone.presentRequest == before + 1)
        #expect(await until { p.handler.log.contains("play Dune") })
        p.phone.target = nil
        #expect(!p.phone.playOnTarget(play))
    }

    /// Picking an idle Mac in Play On opens its remote straight away (its Touch
    /// pad, since nothing plays); Open Remote opens it again, and This iPhone doesn't.
    @Test func pickingAnIdleMacOpensItsRemote() async {
        let p = await appPair()
        p.phone.choose(nil)
        let before = p.phone.presentRequest
        p.phone.choose(p.mac.deviceID)
        #expect(p.phone.presentRequest == before + 1)
        #expect(p.phone.controlled?.id == p.mac.deviceID)
        #expect(p.phone.nowPlaying == nil)
        p.phone.openRemote()
        #expect(p.phone.presentRequest == before + 2)
        p.phone.choose(nil)
        #expect(p.phone.target == nil)
        #expect(p.phone.presentRequest == before + 2)
    }

    /// With two Macs playing, the remote follows the one chosen, not whichever published last.
    @Test func theRemoteFollowsTheChosenMac() async throws {
        let hub = FakeRemoteHub()
        var players: [PlayerSession] = []
        var macs: [RemoteControl] = []
        for title in ["Severance", "Dune"] {
            let player = PlayerSession(engine: RemoteTestEngine(), progress: try LibraryStore.make(inMemory: true))
            await player.start(NowPlayingItem(key: .movie(tmdbID: title.count), title: title), resource: Self.resource)
            let mac = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
            mac.update(wanted: true, controllable: true, player: player, makeChannel: hub.link(title).make)
            players.append(player); macs.append(mac)
        }
        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        phone.update(wanted: true, player: nil, makeChannel: hub.link("phone").make)
        #expect(await until { phone.devices.count == 2 })
        phone.target = macs[1].deviceID
        #expect(await until { phone.nowPlaying?.title == "Dune" })
        try await Task.sleep(for: .milliseconds(300))  // Severance keeps publishing: still ignored
        #expect(phone.nowPlaying?.title == "Dune")
        #expect(phone.controlled?.id == macs[1].deviceID)
    }

    /// Scrubbing from the phone moves the Mac's picture as it goes (quick
    /// seeks) and lands with one exact seek.
    @Test func scrubbingMovesTheMacLive() async throws {
        let p = try await pair()
        #expect(await until { p.phone.nowPlaying != nil })
        p.phone.scrub(to: 100)
        try await Task.sleep(for: .milliseconds(150))  // past the scrub interval
        p.phone.scrub(to: 200)
        p.phone.scrub(to: 210)  // too soon: skipped
        #expect(await until { p.engine.scrubs.count >= 2 })
        #expect(p.engine.scrubs == [100, 200])
        p.phone.endScrub(at: 220)
        #expect(await until { p.engine.seeks.last == 220 })
        #expect(!p.player.isScrubbing)
    }

    // MARK: Idling

    /// A Mac nobody is using ticks slowly, but a phone that opens Bluebox still
    /// finds it at once: its arrival is answered, not left for the next announce.
    @Test func aPhoneFindsAnIdleMacAtOnce() async {
        final class Clock { var date = Date() }
        let clock = Clock()
        var timing = Self.fast
        timing.idleTick = .seconds(60)  // no announce of its own during the test
        let hub = FakeRemoteHub()
        let mac = RemoteControl(defaults: Self.defaults(), now: { clock.date }, timing: timing)
        let handler = FakeAppHandler()
        mac.handler = handler
        mac.update(wanted: true, controllable: true, player: nil, makeChannel: hub.link("mac").make)
        #expect(await until { mac.channelState == .joined })
        try? await Task.sleep(for: .milliseconds(100))  // its join-time announce went out to nobody
        #expect(mac.isIdle(at: clock.date))

        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        phone.update(wanted: true, player: nil, makeChannel: hub.link("phone").make)
        #expect(await until(.seconds(1)) { phone.devices.map(\.id) == [mac.deviceID] })
        // Its hello wakes the Mac up for `remoteLinger`, then it idles again.
        #expect(await until { !mac.isIdle(at: clock.date) })
        clock.date += RemoteControl.remoteLinger + 1
        #expect(mac.isIdle(at: clock.date))
    }

    /// The screen (on the Mac, a walk of the window's accessibility tree) is
    /// worked out only once a remote has said hello: not on joining, and not
    /// on the player's clock with no phone about.
    @Test func theScreenWaitsForARemote() async throws {
        let hub = FakeRemoteHub()
        let handler = FakeAppHandler()
        let player = PlayerSession(engine: RemoteTestEngine(), progress: try LibraryStore.make(inMemory: true))
        await player.start(NowPlayingItem(key: .movie(tmdbID: 3), title: "Dune"), resource: Self.resource)
        let mac = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        mac.handler = handler
        mac.update(wanted: true, controllable: true, player: player, makeChannel: hub.link("mac").make)
        #expect(await until { mac.channelState == .joined })
        try await Task.sleep(for: .milliseconds(300))  // several ticks
        #expect(handler.screensWorkedOut == 0)
        #expect(!hub.sent.contains { if case .screen = $0 { true } else { false } })
        #expect(hub.sent.contains { if case .state = $0 { true } else { false } })  // what's playing still goes out

        let phone = RemoteControl(defaults: Self.defaults(), now: { Date() }, timing: Self.fast)
        phone.update(wanted: true, player: nil, makeChannel: hub.link("phone").make)
        #expect(await until { hub.sent.contains { if case .screen = $0 { true } else { false } } })
        #expect(handler.screensWorkedOut > 0)
    }

    // MARK: Helpers

    static let resource = PlaybackResource(
        variant: MediaVariant(id: "v", sourceID: SourceID("s"), mediaKey: nil, displayName: "v", container: "mp4", location: .remote),
        url: URL(string: "https://example.invalid/v.mp4")!
    )

    static func defaults(id: String? = nil) -> UserDefaults {
        let d = UserDefaults(suiteName: "remote.\(UUID().uuidString)")!
        if let id { d.set(id, forKey: "bluebox.remote.deviceID") }
        return d
    }

    /// Long by default, since it returns as soon as the condition holds: in the whole suite
    /// the snapshot tests can hold the main actor for half a minute. Timing claims pass their own.
    func until(_ timeout: Duration = .seconds(30), _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

/// The Mac's app, as the remote sees it: records what it was asked.
@MainActor
final class FakeAppHandler: RemoteAppHandler {
    var log: [String] = []
    var focused: (id: String, label: String)?
    /// How long Play takes to open the stream.
    var playTakes: Duration = .zero

    func remoteGo(_ destination: RemoteDestination) {
        if case .title(let key) = destination { log.append("go title(\(key))") } else { log.append("go \(destination)") }
    }
    func remotePlay(_ play: RemotePlay) async {
        log.append("play \(play.title)")
        try? await Task.sleep(for: playTakes)
        log.append("opened \(play.title)")
    }
    func remoteClosePlayer() async { log.append("close") }
    func remoteFocus(_ id: String, driver: String) { log.append("focus \(id)") }
    /// The Mac's highlight tells the remote when it moves (`RemoteFocus.onChange` in the app).
    weak var remote: RemoteControl?
    func remoteMove(_ direction: RemoteDirection, driver: String) {
        log.append("move \(direction.rawValue)")
        remote?.screenChanged()
    }
    func remoteSelect(driver: String) { log.append("select") }
    func remote4(_ action: RemoteCommand.Action, driver: String) {
        switch action {
        case .jump(let j): log.append("jump \(j.direction.rawValue) \(j.count)")
        case .scroll(let s): log.append("scroll \(Int(s.dy))\(s.ends ? " coast" : "")")
        case .pointer(let m): log.append("pointer \(Int(m.dx)),\(Int(m.dy))")
        case .menu: log.append("menu")
        default: log.append("\(action)")
        }
    }
    /// How many times the screen was worked out (on the Mac, a walk of the window).
    var screensWorkedOut = 0
    func remoteScreen() -> RemoteScreen {
        screensWorkedOut += 1
        return RemoteScreen(deviceID: "", title: "Severance", focusedID: focused?.id, focusedLabel: focused?.label)
    }
}

// MARK: - The in-memory channel

/// Realtime broadcast in memory: every joined link hears what the others send
/// (never its own), in order. Messages can be lost on purpose.
final class FakeRemoteHub: @unchecked Sendable {
    private let lock = NSLock()
    private var links: [FakeRemoteLink] = []
    private var _sent: [RemoteMessage] = []
    private var acksToDrop = 0, hellosToDrop = 0
    private var _dropCommands = false, _dropStates = false

    /// Everything a joined link sent, lost or not.
    var sent: [RemoteMessage] { lock.withLock { _sent } }
    var dropCommands: Bool {
        get { lock.withLock { _dropCommands } }
        set { lock.withLock { _dropCommands = newValue } }
    }
    var dropStates: Bool {
        get { lock.withLock { _dropStates } }
        set { lock.withLock { _dropStates = newValue } }
    }
    func dropAcks(_ n: Int) { lock.withLock { acksToDrop = n } }
    func dropHellos(_ n: Int) { lock.withLock { hellosToDrop = n } }

    func link(_ name: String) -> FakeRemoteLink {
        let link = FakeRemoteLink(name: name, hub: self)
        lock.withLock { links.append(link) }
        return link
    }

    func deliver(_ message: RemoteMessage, from sender: FakeRemoteLink) {
        let targets: [FakeRemoteLink]? = lock.withLock {
            _sent.append(message)
            switch message {
            case .ack where acksToDrop > 0: acksToDrop -= 1; return nil
            case .hello where hellosToDrop > 0: hellosToDrop -= 1; return nil
            case .command where _dropCommands: return nil
            case .state where _dropStates: return nil
            default: return links.filter { $0 !== sender }
            }
        }
        for link in targets ?? [] { link.hear(message) }
    }
}

final class FakeRemoteLink: RemoteTransport, @unchecked Sendable {
    let name: String
    private weak var hub: FakeRemoteHub?
    private let lock = NSLock()
    private var onMessage: (@Sendable (RemoteMessage) -> Void)?
    private var onState: (@Sendable (RemoteChannel.State) -> Void)?
    private var started = false, online = true, joined = false
    private var _reconnects = 0

    init(name: String, hub: FakeRemoteHub) { self.name = name; self.hub = hub }

    var reconnects: Int { lock.withLock { _reconnects } }

    /// For `RemoteControl.update(…makeChannel:)`.
    var make: (@escaping @Sendable (RemoteMessage) -> Void, @escaping @Sendable (RemoteChannel.State) -> Void) -> (any RemoteTransport)? {
        { [self] onMessage, onState in bind(onMessage: onMessage, onState: onState); return self }
    }

    func bind(onMessage: @escaping @Sendable (RemoteMessage) -> Void, onState: @escaping @Sendable (RemoteChannel.State) -> Void) {
        lock.withLock { self.onMessage = onMessage; self.onState = onState }
    }

    func start() async {
        let (state, online) = lock.withLock { started = true; joined = self.online; return (onState, self.online) }
        state?(online ? .joined : .connecting)
    }

    func stop() async {
        let state = lock.withLock { started = false; joined = false; return onState }
        state?(.stopped)
    }

    func send(_ message: RemoteMessage) async -> Bool {
        guard lock.withLock({ joined }), let hub else { return false }
        hub.deliver(message, from: self)
        return true
    }

    func reconnect() async {
        let (state, joinedNow) = lock.withLock { _reconnects += 1; joined = started && online; return (onState, joined) }
        if joinedNow { state?(.joined) }
    }

    /// The socket drops: sends fail and nothing is heard until `comeBack`.
    func goOffline() {
        let state = lock.withLock { online = false; joined = false; return onState }
        state?(.connecting)
    }

    func comeBack() {
        let state = lock.withLock { online = true; joined = started; return onState }
        state?(.joined)
    }

    func hear(_ message: RemoteMessage) {
        let handler = lock.withLock { joined ? onMessage : nil }
        handler?(message)
    }
}

// MARK: - A player engine

@MainActor
final class RemoteTestEngine: PlaybackEngine {
    static let supportedContainers: Set<String> = ["mp4"]
    var snapshot = PlaybackSnapshot() { didSet { onChange?(snapshot) } }
    var onChange: ((PlaybackSnapshot) -> Void)?
    var seeks: [TimeInterval] = []
    var scrubs: [TimeInterval] = []

    func load(_ resource: PlaybackResource, startAt: TimeInterval?) async throws {
        var s = PlaybackSnapshot()
        s.status = .paused
        s.duration = 3600
        s.position = startAt ?? 0
        s.audioTracks = [MediaTrack(id: "a1", kind: .audio, label: "English", languageCode: "en"),
                         MediaTrack(id: "a2", kind: .audio, label: "French", languageCode: "fr")]
        s.selectedAudioID = "a1"
        s.embeddedSubtitles = [MediaTrack(id: "s0", kind: .subtitle, label: "English", languageCode: "en")]
        snapshot = s
    }
    func play() { snapshot.status = .playing }
    func pause() { snapshot.status = .paused }
    var holdSeek = false
    var seekGate: CheckedContinuation<Void, Never>?
    func seek(to seconds: TimeInterval) async {
        seeks.append(seconds)
        if holdSeek {
            holdSeek = false
            await withCheckedContinuation { seekGate = $0 }
            seekGate = nil
        }
        snapshot.position = seconds
    }
    func scrub(to seconds: TimeInterval) { scrubs.append(seconds) }
    func setRate(_ rate: Float) { snapshot.rate = rate }
    func selectAudio(_ trackID: String?) { snapshot.selectedAudioID = trackID }
    func selectEmbeddedSubtitle(_ trackID: String?) {}
    func selectSecondaryEmbeddedSubtitle(_ trackID: String?) {}
    func stop() { snapshot.status = .idle }
    func setVideoAdjustments(_ adjustments: VideoAdjustments) {}
    func setVolume(_ volume: Float, muted: Bool) {}
    func setAudioDelay(_ seconds: TimeInterval) {}
    var supportsAudioDelay: Bool { true }
    func setSubtitleBurnIn(_ burnIn: SubtitleBurnIn?) {}
}
