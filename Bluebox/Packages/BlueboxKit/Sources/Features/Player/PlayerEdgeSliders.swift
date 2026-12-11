#if os(iOS)
import DesignSystem
import SwiftUI

/// iPhone on its side: brightness up the left edge and volume up the right,
/// while the controls show (DECISIONS.md, player tools, question 1 A).
/// Swiping up and down on each half of the video still works with the
/// controls hidden (`PlayerSwipe`).
///
/// A drag moves the level from where it was, so touching the track doesn't
/// make it jump to the finger.
struct EdgeLevelSlider: View {
    let symbol: String
    let label: String
    /// 0…1.
    let level: Double
    let onChange: (Double) -> Void
    /// A drag started (true) or ended: the player keeps its controls up meanwhile.
    var onEditing: (Bool) -> Void = { _ in }
    @State private var start: Double?
    /// True only while the system runs the drag; a cancelled one resets it,
    /// and with it `start` (see `SubtitleOverlay`).
    @GestureState private var live = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.footnote.weight(.semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(height: 18)
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    Capsule().fill(.white.opacity(0.28))
                    Capsule().fill(.white).frame(height: geo.size.height * min(max(level, 0), 1))
                }
                .frame(width: live ? 8 : 5)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($live) { _, state, _ in state = true }
                    .onChanged { v in
                        if start == nil { start = level; onEditing(true) }
                        let base = start ?? level
                        let next = min(max(base - Double(v.translation.height / max(geo.size.height, 1)), 0), 1)
                        // A touch that hasn't moved changes nothing: on the muted
                        // volume (shown at 0) it would set 0 and lose the old level.
                        if next != level { onChange(next) }
                    }
                    .onEnded { _ in end() })
                .onChange(of: live) { _, isLive in if !isLive { end() } }
            }
        }
        // Hidden mid-drag (the controls or the player went): the drag's end is
        // never seen, and the controls would stay up for good.
        .onDisappear { end() }
        .frame(width: 44)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 6)
        .animation(reduceMotion ? nil : Motion.press, value: live)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((level * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            onChange(min(max(level + (direction == .increment ? 0.1 : -0.1), 0), 1))
        }
    }

    /// Lifted or cancelled, whichever is seen first.
    private func end() {
        guard start != nil else { return }
        start = nil
        onEditing(false)
    }
}
#endif
