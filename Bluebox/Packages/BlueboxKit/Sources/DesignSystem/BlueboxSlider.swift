import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The app's one slider (Settings, the player's cards and dials, volume, the
/// remote's timeline): a firm track filled in the theme colour and a round
/// white knob that grows a little while it's dragged. Drawn here on every
/// platform, since AppKit's slider ignores `.tint` and the system ones differ.
///
/// With a `defaultValue` inside the range (Brightness +0, a delay of 0 s) the
/// fill runs from the default to the knob, either way, with a tick there, so
/// "changed or not" reads at a glance; and a drag catches on the default for
/// a moment with a tap of haptic feedback, so exactly normal is easy to find.
public struct BlueboxSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    var defaultValue: Double?
    /// Extra ticks along the track (the remote's chapter starts).
    var marks: [Double]
    /// Smaller, for the player bar's volume.
    var compact: Bool
    var onEditingChanged: (Bool) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var dragging = false
    /// True only while the system still runs the drag: one that's cancelled
    /// (a system gesture, a sheet) never calls `onEnded`, and left `dragging`
    /// set with editing never reported as over.
    @GestureState private var dragLive = false
    /// Bumped each time a drag catches on the default: the haptic's trigger.
    @State private var caught = 0
    @FocusState private var focused: Bool

    public init(value: Binding<Double>, in range: ClosedRange<Double>, step: Double? = nil, defaultValue: Double? = nil,
                marks: [Double] = [], compact: Bool = false, onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        _value = value; self.range = range; self.step = step; self.defaultValue = defaultValue
        self.marks = marks; self.compact = compact; self.onEditingChanged = onEditingChanged
    }

    private var knob: CGFloat { compact ? 16 : 22 }
    private var track: CGFloat { compact ? 4 : 6 }
    /// The space it takes: a finger's 44 pt on iOS, the knob and its ring on the Mac.
    private var height: CGFloat {
        #if os(iOS) || os(tvOS)
        compact ? 32 : 44
        #else
        compact ? 22 : 30
        #endif
    }

    public var body: some View {
        GeometryReader { geo in
            let usable = max(geo.size.width - knob, 1)
            let x = { (v: Double) in knob / 2 + CGFloat(fraction(v)) * usable }
            let fillFrom = centred ? x(defaultValue ?? range.lowerBound) : 0
            let fillTo = x(value)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.16)).frame(height: track)
                Capsule().fill(Palette.brand)
                    .frame(width: max(abs(fillTo - fillFrom), 0), height: track)
                    .offset(x: min(fillFrom, fillTo))
                ForEach(Array(ticks.enumerated()), id: \.offset) { _, t in
                    Capsule().fill(.primary.opacity(0.5))
                        .frame(width: 2, height: track + 6)
                        .offset(x: x(t) - 1)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.45), radius: dragging ? 4 : 2, y: 1)
                    .background(Circle().fill(Palette.brand.opacity(0.3)).padding(-4).opacity(dragging || showsFocus ? 1 : 0))
                    .scaleEffect(dragging ? 1.15 : 1)
                    .offset(x: x(value) - knob / 2)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            #if !os(tvOS)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragLive) { _, live, _ in live = true }
                .onChanged { g in
                    if !dragging { dragging = true; onEditingChanged(true) }
                    set(fraction: Double((g.location.x - knob / 2) / usable), catching: true)
                }
                .onEnded { _ in endDrag() })
            .onChange(of: dragLive) { _, live in if !live { endDrag() } }
            #endif
        }
        .frame(height: height)
        // Gone mid-drag (its card or the controls closed): editing still ends.
        .onDisappear { endDrag() }
        .opacity(isEnabled ? 1 : 0.45)
        .animation(Motion.press, value: dragging)
        .sensoryFeedback(.alignment, trigger: caught)
        #if os(macOS)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { nudge(-1); return .handled }
        .onKeyPress(.rightArrow) { nudge(1); return .handled }
        #elseif os(tvOS)
        // No touch on the Apple TV: focus it, then left and right on the remote move it.
        .focusable()
        .focused($focused)
        .onMoveCommand { direction in
            switch direction {
            case .left: nudge(-1)
            case .right: nudge(1)
            default: break
            }
        }
        #endif
        .accessibilityElement()
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(1)
            case .decrement: nudge(-1)
            @unknown default: break
            }
        }
    }

    /// The ring for keyboard focus, only when keyboard navigation is on: the
    /// Mac focuses a card's first slider as it opens, and a ring there at rest
    /// would read as "selected".
    private var showsFocus: Bool {
        #if os(macOS)
        focused && NSApplication.shared.isFullKeyboardAccessEnabled
        #else
        focused
        #endif
    }

    private var span: Double { range.upperBound - range.lowerBound }

    private func fraction(_ v: Double) -> Double { span > 0 ? min(max((v - range.lowerBound) / span, 0), 1) : 0 }

    /// The default sits inside the range, not at its start: fill from there.
    private var centred: Bool {
        guard let d = defaultValue else { return false }
        return d > range.lowerBound + span * 0.001 && d < range.upperBound - span * 0.001
    }

    private var ticks: [Double] {
        (centred ? [defaultValue ?? 0] : []) + marks.filter { $0 > range.lowerBound && $0 < range.upperBound }
    }

    /// Lifted or cancelled, whichever is seen first: editing ends once.
    private func endDrag() {
        guard dragging else { return }
        dragging = false
        onEditingChanged(false)
    }

    private func set(fraction f: Double, catching: Bool) {
        var v = range.lowerBound + min(max(f, 0), 1) * span
        if let step, step > 0 { v = range.lowerBound + ((v - range.lowerBound) / step).rounded() * step }
        // Within 2% of the default, a drag settles on it (and says so once).
        if catching, let d = defaultValue, abs(v - d) < span * 0.02 {
            if value != d { caught += 1 }
            v = d
        }
        value = min(max(v, range.lowerBound), range.upperBound)
    }

    private func nudge(_ direction: Double) {
        let amount = step ?? span / 20
        value = min(max(value + direction * amount, range.lowerBound), range.upperBound)
    }
}
