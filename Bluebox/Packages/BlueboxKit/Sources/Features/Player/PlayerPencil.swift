#if os(iOS)
import DesignSystem
import SwiftUI

/// Apple Pencil in the player (iPad, design/mockups-ipad-pencil-2026-12-09.html).
///
/// - Squeeze (Pencil Pro) opens a small arc of buttons around the tip: back,
///   play or pause, forward, Audio & Subtitles and Speed. Out of hover range
///   it opens above the bar instead. Squeeze again, tap elsewhere or wait 4 s
///   and it closes.
/// - Double tap (Pencil 2 and Pro) plays or pauses.
///
/// Both leave the Pencil alone when Settings › Apple Pencil sets that gesture
/// to Ignore, as Apple asks; a squeeze set to run a Shortcut is the system's.
struct PlayerPencil: ViewModifier {
    struct Actions {
        let skip: (_ forward: Bool) -> Void
        let playPause: () -> Void
        let open: (PlayerPanelKind) -> Void
    }

    var locked: Bool
    var isPlaying: Bool
    /// Settings › Playback's skip lengths, for the buttons' numbers.
    var skipSeconds: (back: Int, forward: Int)
    /// The top of the bar, in the stage: an out-of-range palette sits above it.
    var barTop: CGFloat
    let actions: Actions
    @Environment(\.preferredPencilDoubleTapAction) private var doubleTapAction
    @Environment(\.preferredPencilSqueezeAction) private var squeezeAction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the palette is open (the tip, or above the bar), in this view.
    @State private var palette: CGPoint?
    /// Bumped by each use, so the 4 s close starts again.
    @State private var touched = 0
    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .onPencilSqueeze { phase in
                guard !locked, case .ended(let value) = phase,
                      squeezeAction != .ignore, squeezeAction != .runSystemShortcut else { return }
                if palette != nil { close() } else { open(at: value.hoverPose?.location) }
            }
            .onPencilDoubleTap { _ in
                guard !locked, doubleTapAction != .ignore else { return }
                actions.playPause()
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .overlay {
                if let palette {
                    ZStack {
                        // A tap anywhere else closes it (and does nothing else).
                        Color.black.opacity(0.001)
                            .onTapGesture { close() }
                        PencilPalette(center: palette, isPlaying: isPlaying, skipSeconds: skipSeconds, items: PencilPalette.items) { item in
                            touched += 1
                            switch item {
                            case .back: actions.skip(false)
                            case .playPause: actions.playPause()
                            case .forward: actions.skip(true)
                            case .tracks: close(); actions.open(.tracks)
                            case .speed: close(); actions.open(.speed)
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.85, anchor: .init(
                        x: palette.x / max(size.width, 1), y: palette.y / max(size.height, 1)))))
                }
            }
            .animation(Motion.snappy(reduceMotion), value: palette != nil)
            .sensoryFeedback(.alignment, trigger: palette != nil)
            .task(id: touched) {
                guard palette != nil else { return }
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-pencil-palette") { return }  // stays up for screenshots
                #endif
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { close() }
            }
            .onChange(of: locked) { _, now in if now { close() } }
            #if DEBUG
            .task {
                // Screenshots (the Simulator has no Pencil): `-pencil-palette` opens it above the bar.
                guard ProcessInfo.processInfo.arguments.contains("-pencil-palette") else { return }
                try? await Task.sleep(for: .seconds(4))
                open(at: nil)
            }
            #endif
    }

    /// At the tip, kept clear of the edges; with no tip, centred above the bar.
    private func open(at tip: CGPoint?) {
        let r = PencilPalette.radius + PencilPalette.button / 2 + Spacing.s
        let barY = barTop > 0 ? barTop : size.height - 110
        let point = tip ?? CGPoint(x: size.width / 2, y: max(barY, r * 2) - Spacing.l)
        palette = CGPoint(x: min(max(point.x, r), max(size.width - r, r)),
                          y: min(max(point.y, r), max(size.height - Spacing.m, r)))
        touched += 1
    }

    private func close() { palette = nil }
}

/// A half ring of round buttons over `center`, each the same short move from
/// the tip: back on the left, play or pause on top, forward on the right. The
/// hand holding the Pencil rests below the tip, clear of it.
struct PencilPalette: View {
    enum Item { case back, playPause, forward, tracks, speed }

    static let items: [Item] = [.back, .tracks, .playPause, .speed, .forward]
    static let radius: CGFloat = 84
    static let button: CGFloat = 46
    /// From the left (180°) over the top to the right (360°).
    private static let startAngle = 180.0, endAngle = 360.0

    let center: CGPoint
    let isPlaying: Bool
    let skipSeconds: (back: Int, forward: Int)
    let items: [Item]
    let action: (Item) -> Void

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { i, item in
            let t = items.count > 1 ? Double(i) / Double(items.count - 1) : 0.5
            let angle = Angle.degrees(Self.startAngle + (Self.endAngle - Self.startAngle) * t)
            Button { action(item) } label: {
                Image(systemName: symbol(item))
                    .font(.system(size: item == .playPause ? 20 : 17, weight: .semibold))
                    .frame(width: Self.button, height: Self.button)
                    .background(item == .playPause ? AnyShapeStyle(Palette.brand) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.18)))
                    .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .hoverEffect(.highlight)
            .accessibilityLabel(Text(label(item)))
            .position(x: center.x + Self.radius * cos(angle.radians), y: center.y + Self.radius * sin(angle.radians))
        }
    }

    private func symbol(_ item: Item) -> String {
        switch item {
        case .back: "gobackward.\(skipSeconds.back)"
        case .playPause: isPlaying ? "pause.fill" : "play.fill"
        case .forward: "goforward.\(skipSeconds.forward)"
        case .tracks: "captions.bubble"
        case .speed: "gauge.with.dots.needle.67percent"
        }
    }

    private func label(_ item: Item) -> LocalizedStringKey {
        switch item {
        case .back: "Back \(skipSeconds.back) Seconds"
        case .playPause: isPlaying ? "Pause" : "Play"
        case .forward: "Forward \(skipSeconds.forward) Seconds"
        case .tracks: "Audio & Subtitles"
        case .speed: "Speed"
        }
    }
}
#endif
