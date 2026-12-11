import Addons
import Domain
@testable import Features
import Foundation
import Playback
import Testing
import TorrentStreaming

/// The player's stream badges and the new Stats lines (DECISIONS.md, stream
/// details, question 5 A), and the words for releases passed over (question 4 A).
@Suite struct StreamDetailsTests {
    private func diagnostics(width: CGFloat = 3840, height: CGFloat = 2160, range: PlaybackDiagnostics.DynamicRange? = nil,
                             audio: String? = nil, channels: Int? = nil) -> PlaybackDiagnostics {
        var d = PlaybackDiagnostics(engine: "VLC")
        d.videoSize = CGSize(width: width, height: height)
        d.dynamicRange = range
        d.audioCodec = audio
        d.audioChannels = channels
        return d
    }

    @Test func fourKDolbyVisionAndAtmosFromEngineAndName() {
        let badges = StreamBadges.make(diagnostics(range: .dolbyVision, audio: "E-AC-3", channels: 6),
                                       releaseName: "Film.2024.2160p.WEB-DL.DDP5.1.Atmos.DV.H.265-GRP.mkv")
        #expect(badges == ["4K", "Dolby Vision", "Atmos 5.1"])
    }

    @Test func sdrStereoHDGetsNoBadges() {
        let badges = StreamBadges.make(diagnostics(width: 1920, height: 1080, range: .sdr, audio: "AAC", channels: 2),
                                       releaseName: "Film.2024.1080p.WEB-DL.AAC2.0.H.264-GRP.mkv")
        #expect(badges.isEmpty)
    }

    @Test func atmosInANameIsIgnoredWhenTheAudioCantCarryIt() {
        // AAC can't carry Atmos: the name is wrong about this file (or about the track playing).
        let badges = StreamBadges.make(diagnostics(width: 1920, height: 1080, range: .sdr, audio: "AAC", channels: 6),
                                       releaseName: "Film.2024.1080p.Atmos.mkv")
        #expect(badges == ["5.1"])
    }

    @Test func nameFillsInWhatTheEngineDoesntSay() {
        var d = PlaybackDiagnostics(engine: "AVPlayer")
        d.videoSize = nil
        let badges = StreamBadges.make(d, releaseName: "Film.2024.2160p.HDR10.mkv")
        #expect(badges == ["4K", "HDR10"])
    }

    @Test func hdrOnThisScreen() {
        #expect(PlaybackStats.onScreen(.hdr10, eligible: true) == "HDR")
        #expect(PlaybackStats.onScreen(.dolbyVision, eligible: false) == "Shown as SDR")
        #expect(PlaybackStats.onScreen(.sdr, eligible: true) == nil)
        #expect(PlaybackStats.onScreen(nil, eligible: true) == nil)
    }

    @Test func fileBitrateIsSizeOverLength() {
        // 4.5 GB over two hours: 5 Mb/s.
        #expect(PlaybackStats.fileBitrate(size: 4_500_000_000, duration: 7200) == 5_000_000)
        #expect(PlaybackStats.fileBitrate(size: nil, duration: 7200) == nil)
        #expect(PlaybackStats.fileBitrate(size: 1000, duration: 0) == nil)
    }

    @Test func reasonsAreShort() {
        #expect(ReleaseAttempt.reason(for: TorrentStreamError.noPeers) == "No one is sharing it")
        #expect(ReleaseAttempt.reason(for: TorrentStreamError.stalled) == "The download stopped")
        #expect(ReleaseAttempt.reason(forPlayback: .decodeFailed("x")) == "It couldn't be decoded")
    }

    @Test func listShortensLongNames() {
        let long = String(repeating: "A", count: 80) + ".mkv"
        let text = ReleaseAttempt.list([ReleaseAttempt(release: long, reason: "No one is sharing it"),
                                        ReleaseAttempt(release: "Short.mkv", reason: "The download stopped")])
        let lines = text.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix("…: No one is sharing it"))
        #expect(lines[1] == "Short.mkv: The download stopped")
    }

    @Test func settingsSavedBeforeTheSwitchTryTheNextRelease() throws {
        let old = #"{"isEnabled":true,"raceWidth":2}"#
        let decoded = try JSONDecoder().decode(AddonSettings.self, from: Data(old.utf8))
        #expect(decoded.tryNextRelease)
        var off = AddonSettings()
        off.tryNextRelease = false
        let round = try JSONDecoder().decode(AddonSettings.self, from: JSONEncoder().encode(off))
        #expect(!round.tryNextRelease)
    }
}
