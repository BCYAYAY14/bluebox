import Addons
@testable import Features
import Foundation
import Sync
import Testing

@MainActor
@Suite struct RemotePlayerBridgeTests {
    @Test func importedFileIDsStayLocalAndExpireWhenTheTrackDisappears() {
        var aliases = RemoteTrackAliases()
        let path = "import-/Users/example/Downloads/local.srt"
        let row = aliases.track(path, label: path)
        #expect(!row.id.contains("/"))
        #expect(!row.label.contains("/"))
        #expect(aliases.original(row.id) == path)
        #expect(aliases.original(path) == nil)
        let second = aliases.alias(path)
        #expect(second == row.id)
        aliases.retain([])
        #expect(aliases.original(row.id) == nil)
        let legacy = aliases.alias("a1")
        #expect(legacy == "a1")
    }

    @Test func theControllerMustBeAnOpenRecentPhoneRemoteTargetingThisPlayer() async throws {
        let clock = RemoteControlFlowTests()
        let hub = FakeRemoteHub()
        let host = RemoteControl(defaults: RemoteControlFlowTests.defaults(id: "tv"), now: { Date() },
                                 timing: RemoteControlFlowTests.fast)
        let phone = hub.link("phone")
        await phone.start()
        host.update(wanted: true, controllable: true, player: nil, makeChannel: hub.link("tv").make)
        defer { host.update(wanted: false, player: nil, makeChannel: hub.link("tv").make) }
        #expect(await clock.until { host.channelState == .joined })
        #expect(!host.acceptsPlayerTools(from: "phone"))
        var device = RemoteDevice(id: "phone", name: "Test", kind: .iPhone, controllable: false)
        device.playerTarget = "tv"
        _ = await phone.send(.device(device))
        #expect(await clock.until { host.acceptsPlayerTools(from: "phone") })
        device.playerTarget = "other"
        _ = await phone.send(.device(device))
        #expect(await clock.until { !host.acceptsPlayerTools(from: "phone") })
        device.playerTarget = "tv"
        _ = await phone.send(.device(device))
        #expect(await clock.until { host.acceptsPlayerTools(from: "phone") })
        device.playerTarget = nil
        _ = await phone.send(.device(device))
        #expect(await clock.until { !host.acceptsPlayerTools(from: "phone") })
    }

    @Test func labelsNeverForwardSignedLinksOrLocalPaths() throws {
        for bad in ["https://example.test/file?token=example", "/Users/me/file.srt", "Bearer example", "file:///captions",
                    "magnet:test", "test?key=example", String(repeating: "z", count: 42)] {
            #expect(RemotePlayerBridge.safeLabel(bad) == nil)
        }
        #expect(RemotePlayerBridge.safeLabel("  Example\nEnglish SDH  ") == "Example English SDH")
        let secret = "https://example.test/file?token=example"
        let release = AddonRelease(id: secret, title: secret, name: secret, infoHash: nil, fileIndex: nil,
                                   trackers: [secret], seeders: nil, sizeText: "2 GB", resolution: "1080p",
                                   container: "mp4", url: URL(string: secret), addonName: secret)
        let a = RemotePlayerBridge.releaseChoice(release)
        let b = RemotePlayerBridge.releaseChoice(release)
        #expect(a.id != b.id)
        let wire = String(decoding: try JSONEncoder().encode(a), as: UTF8.self)
        #expect(!wire.contains("example.test"))
        #expect(!wire.contains("token"))
        #expect(a.label.contains("1080p"))
    }

    @Test func aPreviousSessionOrOldHostNeverReceivesANewToolAction() async throws {
        let clock = RemoteControlFlowTests()
        let hub = FakeRemoteHub()
        let phone = RemoteControl(defaults: RemoteControlFlowTests.defaults(id: "phone"), now: { Date() },
                                  timing: RemoteControlFlowTests.fast)
        let host = hub.link("host")
        await host.start()
        phone.screenOpen = true
        phone.update(wanted: true, player: nil, makeChannel: hub.link("phone").make)
        defer { phone.update(wanted: false, player: nil, makeChannel: hub.link("phone").make) }
        #expect(await clock.until { phone.channelState == .joined })
        var device = RemoteDevice(id: "tv", name: "TV", kind: .appleTV, controllable: true, version: 5)
        _ = await host.send(.device(device))
        var state = RemoteNowPlaying(deviceID: "tv", deviceName: "TV", title: "Test", position: 0, duration: 60, paused: true)
        let current = RemotePlayerTools()
        state.tools = current
        _ = await host.send(.state(state))
        #expect(await clock.until { phone.nowPlaying?.tools == current && phone.controlled?.version == 5 })
        phone.send(.playerTool(.init(session: current.session, action: .search)))
        device.version = 6
        _ = await host.send(.device(device))
        #expect(await clock.until { phone.controlled?.version == 6 })
        phone.send(.playerTool(.init(session: UUID(), action: .search)))
        phone.send(.playerTool(.init(session: current.session, action: .panel(.speed))))
        #expect(await clock.until { hub.sent.contains { if case .command = $0 { true } else { false } } })
        for message in hub.sent {
            guard case .command(let command) = message else { continue }
            #expect(command.action == .playerTool(.init(session: current.session, action: .panel(.speed))))
        }
    }
}
