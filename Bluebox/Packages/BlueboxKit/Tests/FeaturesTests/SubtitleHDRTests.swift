@testable import Features
import Foundation
import Playback
import Subtitles
import Testing

@Suite struct SubtitleHDRTests {
    @Test func requiresBothAnHDRStreamAndACapableActiveDisplay() {
        func use(_ range: PlaybackDiagnostics.DynamicRange?, eligible: Bool = true, headroom: CGFloat? = 2,
                 adjustments: VideoAdjustments = .init(), composed: Bool = false) -> Bool {
            SubtitleHDR.active(range: range, eligible: eligible, headroom: headroom, adjustments: adjustments, composed: composed)
        }
        #expect(use(.hdr10))
        #expect(use(.hlg))
        #expect(use(.dolbyVision))
        #expect(!use(nil))
        #expect(!use(.sdr))
        #expect(!use(.hdr10, eligible: false))
        #expect(!use(.hdr10, headroom: nil))
        #expect(!use(.hdr10, headroom: 1))
        #expect(!use(.hlg, headroom: .infinity))
        var adjusted = VideoAdjustments()
        adjusted.brightness = 0.1
        #expect(!use(.dolbyVision, adjustments: adjusted))
        #expect(!use(.hdr10, composed: true))
    }

    @Test func oldProfilesStayOffAndTheChoiceSurvivesAStyleChange() throws {
        var style = try JSONDecoder().decode(SubtitleStyle.self, from: Data("{}".utf8))
        #expect(!style.softerHDRWhite)
        #expect(style.forDisplay(hdr: true) == style)
        style.softerHDRWhite = true
        style = style.applying(.cinema)
        let restored = try JSONDecoder().decode(SubtitleStyle.self, from: JSONEncoder().encode(style))
        #expect(restored.softerHDRWhite)
        #expect(restored == style)
    }

    @Test func displayCopyOnlySoftensWhiteAndNeverChangesTheSavedLook() {
        var style = SubtitleStyle()
        style.softerHDRWhite = true
        style.textColor = RGBA(1, 1, 1, 0.9)
        style.outlineColor = .white
        style.saveCurrentLook()
        var expected = style
        expected.textColor = RGBA(0.82, 0.82, 0.82, 0.9)
        #expect(style.forDisplay(hdr: true) == expected)
        #expect(style.forDisplay(hdr: false) == style)
        style.textColor = .yellow
        style.secondaryColor = .white
        expected = style
        expected.secondaryColor = RGBA(0.82, 0.82, 0.82)
        #expect(style.forDisplay(hdr: true) == expected)
    }
}
