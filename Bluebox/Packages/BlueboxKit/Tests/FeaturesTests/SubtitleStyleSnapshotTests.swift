#if os(macOS)
import AppKit
import DesignSystem
@testable import Features
import Foundation
import Playback
import Subtitles
import SwiftUI
import Testing

/// The player's Subtitle Style page in its card, as PNGs for design review.
/// Runs only when /tmp/bluebox-subtitle-shots exists.
@MainActor
@Suite struct SubtitleStyleSnapshotTests {
    nonisolated static let folder = "/tmp/bluebox-subtitle-shots"

    @Test(.enabled(if: FileManager.default.fileExists(atPath: SubtitleStyleSnapshotTests.folder)))
    func snapshotStylePage() async throws {
        let app = AppModel.demo()
        await app.bootstrap()
        let session = PlayerSession(engine: AVPlayerEngine(), progress: app.store, deviceID: "snapshot")
        let inspector = StyleHost(session: session)
            .frame(height: 900)
            .background(Color(white: 0.1))
            .environment(app)
        try write(inspector, size: NSSize(width: SubtitleStyleInspector.width, height: 900), name: "style-inspector")
        // Under the picture on an upright iPhone: the screen's width, the space below a 16:9 picture.
        let under = StyleHost(session: session, wide: true)
            .frame(height: 624)
            .background(Color(white: 0.1))
            .environment(app)
        try write(under, size: NSSize(width: 393, height: 624), name: "style-inspector-wide")
        UserDefaults.standard.set(SettingsPage.subtitles.rawValue, forKey: "bluebox.settingsPage")
        for (name, look) in [("settings-subtitles-dark", NSAppearance.Name.darkAqua), ("settings-subtitles-light", .aqua)] {
            try write(SettingsView().environment(app), size: NSSize(width: 900, height: 1100), name: name, appearance: look)
        }
        let skip = SkipController()
        for page in [nil] + ToolsPage.allCases.map(Optional.some) {
            let card = ScrollView {
                ToolsPanel(session: session, skip: skip, columns: 1, statsShown: false, initialPage: page,
                           onToggleStats: {}, onLoop: {}, onSnapshot: {}, onJump: {})
                    .padding(PlayerCardMetrics.padding)
            }
            .frame(width: 320, height: 640).playerCardSurface().padding(30).background(Color(white: 0.1)).environment(app)
            try write(card, size: NSSize(width: 380, height: 700), name: "tools-\(page?.rawValue ?? "grid")")
        }
        for page in [nil, TracksPage.timing, .lines, .secondLine, .generate] {
            let card = ScrollView {
                TracksPanel(session: session, width: 340, canSearch: true, initialPage: page, onAddFile: {}, onSearch: {}, onStyle: {})
                    .padding(PlayerCardMetrics.padding)
            }
            .frame(width: 360, height: 640).playerCardSurface().padding(30).background(Color(white: 0.1)).environment(app)
            try write(card, size: NSSize(width: 420, height: 700), name: "tracks-\(page?.rawValue ?? "main")")
        }
        // The one slider, away from its default both ways: fills from the start,
        // and from the middle (with the tick) for values centred on a default.
        let sliders = VStack(spacing: 16) {
            PanelSlider(title: "Zoom", value: .constant(1.6), range: 1...4, defaultValue: 1, format: { "\(Int($0 * 100))%" })
            PanelSlider(title: "Brightness", value: .constant(0.3), range: -1...1, defaultValue: 0, format: { String(format: "%+.0f", $0 * 100) })
            PanelSlider(title: "Hue", value: .constant(-40), range: -180...180, defaultValue: 0, format: { String(format: "%+.0f°", $0) })
            PanelSlider(title: "Contrast", value: .constant(1), range: 0...2, defaultValue: 1, format: { "\(Int($0 * 100))%" })
            BlueboxSlider(value: .constant(0.6), in: 0...1, compact: true).frame(width: 80)
        }
        .padding(PlayerCardMetrics.padding)
        .frame(width: 320).playerCardSurface().padding(30).background(Color(white: 0.1)).environment(app)
        try write(sliders, size: NSSize(width: 380, height: 420), name: "sliders")
        let speed = ScrollView { SpeedPanel(rate: 1, remaining: 3000) { _ in }.padding(PlayerCardMetrics.padding) }
            .frame(width: 300, height: 400).playerCardSurface().padding(30).background(Color(white: 0.1)).environment(app)
        try write(speed, size: NSSize(width: 360, height: 460), name: "speed")
        let notices = VStack(spacing: 18) {
            PlayerNoticeView(notice: .init(message: "Volume 60%", symbol: "speaker.wave.2.fill", level: 0.6, kind: "volume"), action: nil)
            PlayerNoticeView(notice: .init(message: "Speed 1.5×", symbol: "gauge.with.needle", kind: "speed"), action: nil)
            PlayerNoticeView(notice: .init(message: "Skipped intro · always for this show", symbol: "forward.end.fill",
                                           actionTitle: "Stop", kind: "skip"), action: {})
            PlayerNoticeView(notice: .init(message: "Synced to the audio · +1.2 s", symbol: "waveform",
                                           actionTitle: "Undo", kind: "sync"), action: {})
            PlayerNoticeView(notice: .init(message: "Couldn't capture this frame", symbol: "camera", style: .warning, kind: "x"), action: nil)
            Label("2×", systemImage: "forward.fill").font(.callout.weight(.bold)).labelStyle(NoticeLabelStyle())
                .padding(.horizontal, 14).padding(.vertical, 9).playerNoticeSurface()
        }
        .frame(width: 520, height: 520)
        .background(LinearGradient(colors: [Color(red: 0.25, green: 0.3, blue: 0.4), Color(red: 0.6, green: 0.5, blue: 0.35)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        try write(notices, size: NSSize(width: 520, height: 520), name: "notices")
    }

    private struct StyleHost: View {
        @Environment(AppModel.self) private var app
        let session: PlayerSession
        var wide = false
        var body: some View {
            @Bindable var app = app
            SubtitleStyleInspector(style: $app.subtitleStyle, session: session, onClose: {}, wide: wide)
        }
    }

    private func write(_ view: some View, size: NSSize, name: String, appearance: NSAppearance.Name = .darkAqua) throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(Self.folder)/\(name).png"))
        window.orderOut(nil)
    }
}
#endif
