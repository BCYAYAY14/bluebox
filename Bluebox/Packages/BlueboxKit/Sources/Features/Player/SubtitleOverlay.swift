import DesignSystem
import Subtitles
import SwiftUI

/// Places primary (and optional secondary) subtitles over the visible video.
///
/// The text can be moved anywhere on the picture, or into the black bars
/// above and below it, by dragging it (finger or mouse); it snaps to the centre line and to the usual distance from the top
/// or bottom. Pinching it resizes. Both are saved in the subtitle style when
/// the gesture ends, so the overlay doesn't write preferences every frame.
struct SubtitleOverlay: View {
    let primary: String?
    let secondary: String?
    @Binding var style: SubtitleStyle
    /// The visible picture, in the overlay's coordinates.
    let videoRect: CGRect
    /// The whole stage, picture and black bars, in the same coordinates: the
    /// text can be dragged anywhere up and down it. Nil for the picture alone.
    var stageRect: CGRect? = nil
    let controlsVisible: Bool
    /// How far up from the stage's bottom the controls reach while they show.
    var controlsInset: CGFloat = 100
    /// How far down from its top they reach (the title row).
    var controlsTopInset: CGFloat = 0
    /// False for previews: no gestures.
    var editable = true
    /// Drawn when there's no line on screen, so style changes show live.
    var placeholder: String?
    /// Called with true when a drag or pinch on the text starts, false when it ends.
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragging = false
    /// The line's frame when the drag began, in unit coordinates.
    @State private var dragOrigin: CGRect?
    @State private var pinch: Double = 1
    @State private var pinching = false
    /// True only while the system still runs the gesture. A gesture that's
    /// cancelled (the line it grabbed ends and the block goes, a system
    /// gesture or a sheet takes over) never calls `onEnded`, but these reset,
    /// so the guides and the dashed frame can't be left on screen.
    @GestureState private var dragLive = false
    @GestureState private var pinchLive = false
    /// The line being dragged, kept on screen if its time runs out mid-drag.
    @State private var heldLine: String?
    @State private var blockSize: CGSize = .zero
    @State private var candidate: SubtitlePlacement?
    @State private var showsReset = false
    @State private var resetTask: Task<Void, Never>?
    /// Dropped while the controls showed: the text stays where it was let go
    /// (not lifted clear of them) until they next hide.
    @State private var holdsDrop = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.subtitleHDRActive) private var subtitleHDRActive

    var body: some View {
        let w = Double(max(videoRect.width, 1)), h = Double(max(videoRect.height, 1))
        var shown = style.forDisplay(hdr: subtitleHDRActive)
        shown.relativeSize = SubtitleStyle.clampSize(style.relativeSize * pinch)
        let primaryLine = primary ?? (secondary == nil ? (placeholder ?? (dragging || pinching ? heldLine : nil)) : nil)
        let restMargin = restingMargin(h: h)
        let offset = blockOffset(w: w, h: h)

        let vertical: VerticalAlignment = switch style.anchor { case .bottom: .bottom; case .middle: .center; case .top: .top }
        let edgeSign: Double = switch style.anchor { case .bottom: -1; case .middle: 0; case .top: 1 }
        return ZStack(alignment: Alignment(horizontal: horizontal(style.alignment), vertical: vertical)) {
            Color.clear
            if dragging || pinching { guides(w: w, h: h) }
            if primaryLine != nil || secondary != nil {
                // The padded ZStack proposes the width between the side margins;
                // the block hugs its text, so it can be dragged sideways.
                block(primary: primaryLine, style: shown, h: h)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { blockSize = $0 }
                    .overlay {
                        if dragging || pinching {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                                .padding(-6)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: style.anchor == .top ? .bottom : .top) {
                        if showsReset, !dragging, !style.isDefaultPosition { resetButton(above: style.anchor != .top) }
                    }
                    .contentShape(Rectangle().inset(by: -8))
                    // A moved line: a tap brings Reset Position back after its flash has gone.
                    .gesture(TapGesture().onEnded { flashReset() }, isEnabled: editable && !style.isDefaultPosition)
                    #if !os(tvOS)
                    .gesture(dragGesture(w: w, h: h), including: editable ? .all : .subviews)
                    .simultaneousGesture(pinchGesture, including: editable ? .all : .subviews)
                    #endif
                    #if os(macOS)
                    .pointerStyle(editable ? (dragging ? .grabActive : .grabIdle) : nil)
                    #endif
                    .offset(x: offset.width, y: edgeSign * restMargin + offset.height)
                    .animation(dragging ? nil : Motion.appear, value: restMargin)
                    .accessibilityAction(named: "Reset Subtitle Position") { commitReset() }
            }
        }
        .padding(.horizontal, style.horizontalMargin * w)
        .frame(width: videoRect.width, height: videoRect.height)
        .position(x: videoRect.midX, y: videoRect.midY)
        .selectionHaptic(candidate?.snappedX == true)
        .selectionHaptic(candidate?.snappedY == true)
        .onChange(of: controlsVisible) { _, visible in if !visible { holdsDrop = false } }
        .onChange(of: dragLive) { _, live in if !live { endDrag() } }
        .onChange(of: pinchLive) { _, live in if !live { endPinch() } }
    }

    private func block(primary: String?, style: SubtitleStyle, h: Double) -> some View {
        VStack(alignment: horizontal(style.alignment), spacing: style.pointSize(forHeight: h) * 0.25) {
            // Secondary sits on the far side from the edge, so the main line stays where the eye expects it.
            if style.anchor != .top {
                if let secondary { SubtitleText(text: secondary, style: style, videoHeight: h, secondary: true) }
                if let primary { SubtitleText(text: primary, style: style, videoHeight: h) }
            } else {
                if let primary { SubtitleText(text: primary, style: style, videoHeight: h) }
                if let secondary { SubtitleText(text: secondary, style: style, videoHeight: h, secondary: true) }
            }
        }
    }

    // MARK: Geometry

    /// Distance from the anchored edge in points: the style's, or just clear of
    /// the controls while they cover it (`SubtitleStyle.restingMargin`). The
    /// controls are measured from the stage's edges, so the black bars they
    /// sit over don't count (they cover less of a letterboxed picture), and a
    /// line dropped in a bar under them stays there. A line saved in a bar
    /// deeper than this stage's (another film's, or before a phone turned)
    /// comes up to the window's edge. While dragging it's the saved distance:
    /// the controls fade then, and a drag measured from the lifted line would
    /// save it too high.
    private func restingMargin(h: Double) -> Double {
        let stage = stageRect ?? videoRect
        let below = Double(stage.maxY - videoRect.maxY), above = Double(videoRect.minY - stage.minY)
        guard controlsVisible, !holdsDrop, !dragging else {
            return style.restingMargin(coveredBottom: -.infinity, coveredTop: -.infinity, barBelow: below / h, barAbove: above / h) * h
        }
        return style.restingMargin(coveredBottom: (Double(controlsInset) - below) / h,
                                   coveredTop: (Double(controlsTopInset) - above) / h,
                                   barBelow: below / h, barAbove: above / h) * h
    }

    /// How far up and down the text can go, in unit coordinates of the picture.
    private func verticalBounds(h: Double) -> ClosedRange<Double> {
        let stage = stageRect ?? videoRect
        return Double(stage.minY - videoRect.minY) / h...Double(stage.maxY - videoRect.minY) / h
    }

    /// The block's offset from its aligned spot: the saved sideways shift
    /// (kept on the picture), plus the live drag, snapped.
    private func blockOffset(w: Double, h: Double) -> CGSize {
        let bw = Double(blockSize.width) / w
        let saved = SubtitlePlacement.clampedOffset(style.horizontalOffset, blockWidth: bw, alignment: style.alignment,
                                                    horizontalMargin: style.horizontalMargin) * w
        guard dragging, let candidate else { return CGSize(width: saved, height: 0) }
        // Where the snapped drop would put the block, relative to where it rests now.
        let rest = restingRect(w: w, h: h)
        let target = rect(for: candidate, w: w, h: h)
        return CGSize(width: saved + (target.minX - rest.minX) * w, height: (target.minY - rest.minY) * h)
    }

    /// The block's frame at rest, in unit coordinates.
    private func restingRect(w: Double, h: Double) -> CGRect {
        let bw = Double(blockSize.width) / w, bh = Double(blockSize.height) / h
        let offset = SubtitlePlacement.clampedOffset(style.horizontalOffset, blockWidth: bw, alignment: style.alignment,
                                                     horizontalMargin: style.horizontalMargin)
        let midX = SubtitlePlacement.restingMidX(blockWidth: bw, alignment: style.alignment, horizontalMargin: style.horizontalMargin) + offset
        let m = restingMargin(h: h) / h
        let minY = switch style.anchor { case .bottom: 1 - m - bh; case .middle: 0.5 - bh / 2; case .top: m }
        return CGRect(x: midX - bw / 2, y: minY, width: bw, height: bh)
    }

    /// The block's frame for a placement, in unit coordinates (controls ignored:
    /// a drop is where the user let go).
    private func rect(for p: SubtitlePlacement, w: Double, h: Double) -> CGRect {
        let bw = Double(blockSize.width) / w, bh = Double(blockSize.height) / h
        let midX = SubtitlePlacement.restingMidX(blockWidth: bw, alignment: p.alignment, horizontalMargin: style.horizontalMargin) + p.horizontalOffset
        let minY = switch p.anchor { case .bottom: 1 - p.verticalMargin - bh; case .middle: 0.5 - bh / 2; case .top: p.verticalMargin }
        return CGRect(x: midX - bw / 2, y: minY, width: bw, height: bh)
    }

    // MARK: Gestures

    #if !os(tvOS)
    private func dragGesture(w: Double, h: Double) -> some Gesture {
        // Global space: the block moves under the finger, so a local translation
        // would shrink as it moves and the text would trail at half speed.
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($dragLive) { _, live, _ in live = true }
            .onChanged { v in
                // Measured from where the line was when the finger landed (lifted
                // over the controls, if they were up): once dragging, the resting
                // spot drops to the saved one, and measuring from there made the
                // line jump away from the finger by the controls' height.
                if !dragging { begin(); dragOrigin = restingRect(w: w, h: h); dragging = true }
                let origin = dragOrigin ?? restingRect(w: w, h: h)
                let moved = origin.offsetBy(dx: v.translation.width / w, dy: v.translation.height / h)
                candidate = SubtitlePlacement.dropping(block: moved, alignment: style.alignment,
                                                       horizontalMargin: style.horizontalMargin,
                                                       verticalBounds: verticalBounds(h: h))
            }
            .onEnded { _ in endDrag() }
    }
    #endif

    /// Drops the text where the drag left it. Called by `onEnded`, and when
    /// the gesture is cancelled instead (`dragLive` resets); once either way.
    private func endDrag() {
        guard dragging else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            if let candidate { style.place(candidate) }
            candidate = nil
            dragOrigin = nil
            dragging = false
            holdsDrop = controlsVisible
        }
        end()
        flashReset()
    }

    #if !os(tvOS)
    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .updating($pinchLive) { _, live, _ in live = true }
            .onChanged { v in
                if !pinching { begin(); pinching = true }
                pinch = v.magnification
            }
            .onEnded { _ in endPinch() }
    }
    #endif

    private func endPinch() {
        guard pinching else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            style.relativeSize = SubtitleStyle.clampSize(style.relativeSize * pinch)
            pinch = 1
            pinching = false
        }
        end()
    }

    private func begin() {
        if !dragging && !pinching { heldLine = primary ?? placeholder }
        resetTask?.cancel()
        showsReset = false
        onEditingChanged(true)
    }

    private func end() {
        if !dragging && !pinching { onEditingChanged(false) }
    }

    private func flashReset() {
        resetTask?.cancel()
        guard !style.isDefaultPosition else { return }
        withAnimation(Motion.appear) { showsReset = true }
        resetTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.disappear) { showsReset = false }
        }
    }

    private func commitReset() {
        holdsDrop = false
        withAnimation(Motion.standard(reduceMotion)) { style.resetPosition() }
        showsReset = false
    }

    private func resetButton(above: Bool) -> some View {
        Button(action: commitReset) {
            Label("Reset Position", systemImage: "arrow.uturn.backward")
                .font(.caption.weight(.semibold))
                .labelStyle(NoticeLabelStyle())
                .padding(.horizontal, 12).padding(.vertical, 8)
                .playerNoticeSurface()
                .foregroundStyle(Palette.textPrimary)
        }
        .buttonStyle(PressableStyle())
        .fixedSize()
        .offset(y: above ? -36 : 36)
        .transition(.opacity)
    }

    /// Snap lines: the centre lines, the side margins and the usual distance from the edge.
    private func guides(w: Double, h: Double) -> some View {
        let snapX = candidate?.snappedX == true, snapY = candidate?.snappedY == true
        let side = candidate?.snapLine ?? .center
        let edgeY = candidate?.anchor == .top ? SubtitleStyle.defaultMargin * h : h - SubtitleStyle.defaultMargin * h
        let marginX = style.horizontalMargin * w
        return Canvas { ctx, size in
            var centre = Path(); centre.move(to: CGPoint(x: w / 2, y: 0)); centre.addLine(to: CGPoint(x: w / 2, y: h))
            var edge = Path(); edge.move(to: CGPoint(x: 0, y: edgeY)); edge.addLine(to: CGPoint(x: w, y: edgeY))
            let dash = StrokeStyle(lineWidth: 1, dash: [6, 6])
            ctx.stroke(centre, with: .color(snapX && side == .center ? Palette.brandBright : .white.opacity(0.25)), style: dash)
            for (x, a) in [(marginX, SubtitleStyle.Alignment.leading), (w - marginX, .trailing)] {
                var line = Path(); line.move(to: CGPoint(x: x, y: 0)); line.addLine(to: CGPoint(x: x, y: h))
                ctx.stroke(line, with: .color(snapX && side == a ? Palette.brandBright : .white.opacity(0.15)), style: dash)
            }
            ctx.stroke(edge, with: .color(snapY && candidate?.anchor != .middle ? Palette.brandBright : .white.opacity(0.25)), style: dash)
            var middle = Path(); middle.move(to: CGPoint(x: 0, y: h / 2)); middle.addLine(to: CGPoint(x: w, y: h / 2))
            ctx.stroke(middle, with: .color(candidate?.anchor == .middle ? Palette.brandBright : .white.opacity(0.18)), style: dash)
        }
        .frame(width: w, height: h)
        .padding(.horizontal, -style.horizontalMargin * w)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func horizontal(_ a: SubtitleStyle.Alignment) -> HorizontalAlignment {
        switch a { case .leading: .leading; case .center: .center; case .trailing: .trailing }
    }
}
