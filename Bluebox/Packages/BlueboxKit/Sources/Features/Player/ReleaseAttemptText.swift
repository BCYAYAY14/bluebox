import Addons
import Foundation
import Playback

extension ReleaseAttempt {
    /// The few words for why the player gave up on a stream that had opened.
    static func reason(forPlayback error: PlaybackError) -> String {
        switch error {
        case .unsupportedFormat: "This device can't play its format"
        case .unreachable: "It stopped answering"
        case .decodeFailed: "It couldn't be decoded"
        case .source(let e): e.localizedDescription
        }
    }

    /// One line per release tried: "Name: why", for an alert or a card.
    static func list(_ attempts: [ReleaseAttempt]) -> String {
        attempts.map { "\(Self.shortName($0.release)): \($0.reason)" }.joined(separator: "\n")
    }

    /// Release names run long ("Film.2024.2160p.WEB-DL.DDP5.1.Atmos.DV.HDR.H.265-GROUP.mkv"):
    /// the start is the part that tells them apart.
    static func shortName(_ name: String) -> String {
        name.count > 48 ? String(name.prefix(46)) + "…" : name
    }
}
