@testable import Features
import Foundation
import Sync
import Testing

@MainActor @Suite struct RemoteResponsivenessTests {
    private func message(_ action: RemoteCommand.Action, target: String = "tv") -> RemoteMessage {
        .command(RemoteCommand(target: target, action: action, from: "phone"))
    }

    @Test func slowSocketPreservesPointerTravelAndElapsedTime() throws {
        let move = RemoteCommand.Action.pointer(.init(dx: 1, dy: -2, dt: 0.02))
        let packet = RemotePacket(message(move))
        for _ in 1..<30 { #expect(packet.append(message(move))) }
        #expect(!packet.append(message(move, target: "mac")))
        #expect(!packet.append(message(.click)))
        guard case .command(let c) = packet.take(), case .pointer(let p) = c.action else {
            Issue.record("Lost pointer movement")
            return
        }
        #expect(p.dx == 30 && p.dy == -60)
        let time = try #require(p.dt)
        #expect(abs(time - 0.6) < 0.001)
        #expect(!packet.append(message(move)))
    }

    @Test func scrollKeepsTheFinalVelocityAndTheAcknowledgedCommand() {
        let packet = RemotePacket(message(.scroll(.init(dx: 2, dy: 9))))
        let lift = RemoteCommand(target: "tv", action: .scroll(.init(dx: 4, dy: -3, velocityY: 45)), from: "phone")
        #expect(packet.append(.command(lift)))
        #expect(!packet.append(message(.scroll(.init(dx: 1, dy: 1)))))
        var expected = lift
        expected.action = .scroll(.init(dx: 6, dy: 6, velocityY: 45))
        #expect(packet.take() == .command(expected))
    }

    @Test func scrubKeepsLatestPreviewAndAlwaysLetsTheSeekThrough() {
        let packet = RemotePacket(message(.scrub(4)))
        let last = message(.scrub(9))
        #expect(packet.append(last))
        #expect(!packet.append(message(.seek(12))))
        #expect(packet.take() == last)
        let volume = RemotePacket(message(.volume(0.1)))
        let latest = message(.volume(0.5))
        #expect(volume.append(latest))
        #expect(volume.take() == latest)
        #expect(!RemotePacket(message(.select)).append(message(.select)))
    }

    @Test func phoneStartsAtTheTVsActualCardAndALateBlurCannotUndoAMove() {
        let focus = RemoteFocus()
        focus.window = { nil }
        var picks: [Int] = []
        let cards = [UUID(), UUID(), UUID()]
        for (i, id) in cards.enumerated() {
            focus.register(id, .init(id: String(i), label: String(i),
                                     frame: CGRect(x: i * 200, y: 20, width: 170, height: 90), layer: 0,
                                     select: { picks.append(i) }))
        }
        focus.tvFocusChanged(cards[1], active: true)
        #expect(focus.screen().focusedID == "1")
        focus.move(.right, driver: "Phone")
        focus.tvFocusChanged(cards[1], active: false)
        #expect(focus.screen().focusedID == "2")
        focus.select(driver: "Phone")
        focus.tvFocusChanged(cards[0], active: true)
        focus.select(driver: "Phone")
        #expect(picks == [2, 0])
        focus.tvFocusChanged(cards[0], active: false)
        #expect(focus.screen().focusedID == nil)
    }
}
