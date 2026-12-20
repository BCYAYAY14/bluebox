@testable import Features
import Foundation
import Network
import Sync
import Testing

@MainActor
@Suite struct RemoteLocalLinkTests {
    private func wait(until ready: () -> Bool) async throws {
        for _ in 0..<300 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(ready())
    }

    @Test func localCommandsStayInOrderAndStopWithTheSession() async throws {
        let tv = RemoteLocalLink(), phone = RemoteLocalLink()
        defer { tv.stop(); phone.stop() }
        var received: [RemoteCommand] = []
        tv.receive = { received.append($0) }
        tv.listen(advertise: false)
        try await wait { tv.offer != nil }
        let invitation = try #require(tv.offer)
        let port = try #require(tv.port)
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)
        let commands = (0..<60).map { RemoteCommand(target: "TV", action: .scrub(Double($0)), from: "iPhone") }
        #expect(!phone.send(commands[0]))
        phone.connect(to: "TV", offer: invitation, endpoint: endpoint)
        try await wait { phone.connected }
        #expect(!phone.send(.init(target: "Other TV", action: .select)))
        for command in commands { #expect(phone.send(command)) }
        try await wait { received.count == commands.count }
        #expect(received == commands)
        tv.stop()
        #expect(tv.offer == nil)
        tv.listen(advertise: false)
        try await wait { tv.offer != nil }
        #expect(tv.offer?.secret != invitation.secret)
        phone.stop()
        #expect(!phone.send(commands[0]))
    }

    @Test func theServiceNameAloneDoesNotAuthorizeCommands() async throws {
        let tv = RemoteLocalLink(), phone = RemoteLocalLink()
        defer { tv.stop(); phone.stop() }
        tv.listen(advertise: false)
        try await wait { tv.offer != nil }
        let invitation = try #require(tv.offer)
        let port = try #require(tv.port)
        let wrong = RemoteDevice.LocalOffer(service: invitation.service, secret: Data(repeating: 0, count: 32))
        phone.connect(to: "TV", offer: wrong, endpoint: .hostPort(host: "127.0.0.1", port: port))
        try await wait { !phone.connecting }
        #expect(!phone.connected)
        #expect(!phone.send(.init(target: "TV", action: .select)))
    }
}
