import Foundation
import Sync
import Testing

@Suite struct RemotePlayerToolTests {
    @Test func commandsRoundTripAsClosedChoices() throws {
        let session = UUID(), id = UUID()
        let actions: [RemotePlayerCommand.Action] = [.panel(.tracks), .panel(.tools), .panel(.speed), .panel(.close),
            .timing(.earlier), .timing(.later), .timing(.reset), .search, .preview(id), .apply(id),
            .releases, .switchRelease(id), .clear(id)]
        for action in actions {
            let value = RemoteCommand.Action.playerTool(.init(session: session, action: action))
            let message = RemoteMessage.command(RemoteCommand(target: "tv", action: value, from: "phone"))
            #expect(try RemoteMessage.decode(jsonObject: message.jsonObject()) == message)
            #expect(value.isAppCommand)
            #expect(!value.isContinuous)
        }
    }

    @Test func oldStateStillDecodesAndNewStateRoundTrips() throws {
        var state = RemoteNowPlaying(deviceID: "tv", deviceName: "TV", title: "Test", position: 0, duration: 300, paused: false)
        let old = try JSONEncoder().encode(state)
        #expect(!String(decoding: old, as: UTF8.self).contains("tools"))
        #expect(try JSONDecoder().decode(RemoteNowPlaying.self, from: old).tools == nil)
        var tools = RemotePlayerTools()
        tools.results = .init(page: .subtitles)
        tools.results?.choices = [.init(label: "English", detail: "SDH")]
        state.tools = tools
        let message = RemoteMessage.state(state)
        #expect(try RemoteMessage.decode(jsonObject: message.jsonObject()) == message)
    }
}
