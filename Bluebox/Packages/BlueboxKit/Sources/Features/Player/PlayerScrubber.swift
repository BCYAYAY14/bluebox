import DesignSystem
import SwiftUI

/// Timeline with buffered range, A–B loop marks and drag-to-scrub.
///
/// Positions are never animated: the thumb and the time bubble follow the
/// finger or pointer 1:1, and playback ticks move them without easing. Only
/// the grab affordance (the track thickening, the thumb growing, the bubble
/// fading) animates, scoped so it can't drag the position along with it.
///
/// While dragging, `onScrub` gets every position (the engine throttles and
/// chases); on release `onCommit` seeks exactly. Until playback reports the
/// new time, the thumb stays where it was dropped instead of jumping back.
struct Scrubber: View {
    let fraction: Double
    let buffered: Double
    let duration: TimeInterval
    /// What's downloaded of a streamed torrent, as fractions of the file (gaps
    /// and all). Drawn lighter than played; empty for other sources.
    var available: [ClosedRange<Double>] = []
    /// Where generated subtitles have been written, as fractions, while they're
    /// being written: a thin line just above the track.
    var written: [ClosedRange<Double>] = []
    /// Loop start and end as fractions.
    var loop: (Double, Double?)?
    /// Where chapters begin, as fractions: drawn as gaps in the track.
    var chapterMarks: [Double] = []
    /// Waiting for data: the buffered end glows, so you see where it's filling.
    var stalled = false
    @Binding var scrubFraction: Double?
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void
    /// Preview frames above the bubble, when the video can provide them.
    var thumbnails: ScrubThumbnailer?
    /// The bubble (and its frame) is showing: dragging or hovering. Lets the
    /// player move other things out of the way (the Skip pill).
    var onPreviewing: ((Bool) -> Void)?

    #if os(iOS) || os(tvOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var hoverFraction: Double?
    #if os(iOS)
    /// Pencil Pro: barrel-roll notches since the Pencil came over the bar,
    /// each moving the preview `PencilRoll.secondsPerStep`; a tap goes there.
    @State private var roll = PencilRoll()
    #endif
    @State private var scrubTick = 0
    /// Where the thumb was released, held until playback catches up.
    @State private var committed: Double?
    @State private var dragAnchor: (x: CGFloat, fraction: Double, speed: Double)?
    @GestureState private var isDragging = false

    private static let thumbSize: CGFloat = 15
    private static let activeThumbSize: CGFloat = 22
    /// Wide enough for "0:20 / 0:52", or "1:02:20 / 2:10:52" for long films.
    private var bubbleWidth: CGFloat { duration >= 3600 ? 148 : duration >= 600 ? 116 : 104 }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let shown = clamp(scrubFraction ?? committed ?? fraction)
            let active = scrubFraction != nil
            let bubbleFraction = scrubFraction ?? previewFraction
            ZStack(alignment: .leading) {
                track(width: w, shown: shown, active: active)
                thumb(active: active)
                    .offset(x: w * shown)
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                ZStack(alignment: .leading) {
                    ForEach(Array(written.enumerated()), id: \.offset) { _, r in
                        Capsule().fill(Palette.brandBright.opacity(0.8))
                            .frame(width: max(1, w * (clamp(r.upperBound) - clamp(r.lowerBound))), height: 2)
                            .offset(x: w * clamp(r.lowerBound))
                    }
                }
                .offset(y: active ? -8 : -6)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .topLeading) {
                // "0:20 / 0:52": where you'd land and the length, both counted from the start.
                bubble(rollPrefix + Formatters.duration((bubbleFraction ?? shown) * duration) + " / " + Formatters.duration(duration))
                    .offset(x: min(max(w * (bubbleFraction ?? shown) - shownBubbleWidth / 2, 0), max(w - shownBubbleWidth, 0)), y: -28)
                    .animation(Motion.appear) { $0.opacity(bubbleFraction != nil && duration > 0 ? 1 : 0) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .topLeading) {
                // The frame sits over the bubble and follows it 1:1; it only
                // shows once a frame for that spot exists, never a placeholder.
                if let f = bubbleFraction, duration > 0, let image = thumbnails?.image(near: f) {
                    let tw = thumbnailWidth, th = thumbnailWidth * 9 / 16
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: tw, height: th)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.25)))
                        .shadow(color: .black.opacity(0.5), radius: 6)
                        .offset(x: min(max(w * f - tw / 2, 0), max(w - tw, 0)), y: -28 - th - 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            #if !os(tvOS)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($isDragging) { _, state, _ in state = true }
                .onChanged { v in
                    guard duration > 0 else { return }
                    let dy = abs(v.location.y - 14)
                    // Fine-scrubbing: dragging vertically away from the bar scales horizontal speed.
                    let speed: Double = dy > 140 ? 0.1 : dy > 85 ? 0.25 : dy > 40 ? 0.5 : 1.0
                    #if os(iOS)
                    if let rolled = roll.target, scrubFraction == nil || roll.tapping, abs(v.translation.width) < 6 {
                        // A tap after rolling the barrel goes to the rolled spot, not under the tip.
                        roll.tapping = true
                        committed = nil
                        scrubFraction = rolled
                        onScrub(rolled)
                        return
                    }
                    roll = PencilRoll()
                    #endif
                    // The touch lands the thumb under the finger; from then on it moves
                    // from wherever it is, re-anchored at each change of speed, so moving
                    // the finger away from the bar or back never makes it jump.
                    if dragAnchor == nil { dragAnchor = (v.location.x, clamp(v.location.x / w), speed) }
                    if let a = dragAnchor, a.speed != speed { dragAnchor = (v.location.x, scrubFraction ?? a.fraction, speed) }
                    let anchor = dragAnchor ?? (v.location.x, clamp(v.location.x / w), speed)
                    let f = clamp(anchor.fraction + Double(v.location.x - anchor.x) / Double(w) * speed)
                    // A tick every 2% of the film while dragging, like a detent.
                    let tick = Int(f * 50)
                    if tick != scrubTick { scrubTick = tick }
                    committed = nil
                    scrubFraction = f
                    thumbnails?.request(f)
                    onScrub(f)
                }
                .onEnded { _ in
                    dragAnchor = nil
                    guard duration > 0 else { scrubFraction = nil; return }
                    // Already committed (the drag's end seen first through `isDragging`):
                    // the finger's spot isn't the thumb's after fine-scrubbing, so a
                    // second commit from it would jump the film somewhere else.
                    guard let f = scrubFraction else { return }
                    committed = f
                    scrubFraction = nil
                    onCommit(f)
                })
            #endif
            .onChange(of: isDragging) { _, active in
                if !active, let f = scrubFraction {
                    dragAnchor = nil
                    committed = f
                    scrubFraction = nil
                    onCommit(f)
                }
            }
            .onContinuousHover { phase in
                if case .active(let p) = phase {
                    hoverFraction = clamp(p.x / w)
                    thumbnails?.request(previewFraction ?? clamp(p.x / w))
                    #if os(iOS)
                    if roll.steps != 0 { roll.target = previewFraction }
                    #endif
                } else {
                    hoverFraction = nil
                }
            }
            #if os(iOS)
            .gesture(PencilRollReader { angle in
                guard duration > 0 else { return }
                if roll.update(angle: angle) {
                    roll.target = roll.steps != 0 ? previewFraction : nil
                    if let f = previewFraction { thumbnails?.request(f) }
                }
            })
            .sensoryFeedback(.alignment, trigger: roll.steps)
            // The Pencil touching down can end the hover just before the tap
            // arrives, so the rolled spot outlives it for a moment.
            .task(id: hoverFraction == nil) {
                guard hoverFraction == nil, roll != PencilRoll() else { return }
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled, hoverFraction == nil, scrubFraction == nil, !roll.tapping { roll = PencilRoll() }
            }
            #endif
            .selectionHaptic(scrubTick)
            // Positions must never inherit an animation from whatever changed them.
            .transaction { $0.animation = nil }
        }
        .frame(height: 32)
        // Rebuilt mid-drag (the length arriving swaps the timeline's view): the
        // gesture goes with it and never ends, which left `scrubFraction` set,
        // hiding the play buttons and keeping the controls up for good.
        .onDisappear {
            guard let f = scrubFraction else { return }
            dragAnchor = nil
            scrubFraction = nil
            onCommit(f)
        }
        .onChange(of: scrubFraction != nil || hoverFraction != nil) { _, showing in onPreviewing?(showing) }
        #if os(iOS)
        .onChange(of: scrubFraction == nil) { _, released in if released { roll = PencilRoll() } }
        #endif
        #if DEBUG
        .task(id: thumbnails == nil) {
            guard let f = AppModel.debugPreviewFraction else { return }
            hoverFraction = f
            while !Task.isCancelled, thumbnails?.image(near: f) == nil {
                thumbnails?.request(f)
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        #endif
        .onChange(of: fraction) { _, now in
            // Release the held position once playback is there (within ~1 s).
            if let c = committed, abs(now - c) * max(duration, 1) < 1.5 { committed = nil }
        }
        .task(id: committed) {
            guard committed != nil else { return }
            try? await Task.sleep(for: .seconds(3))  // a seek that never lands mustn't pin the thumb
            committed = nil
        }
    }

    private func track(width w: CGFloat, shown: Double, active: Bool) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.25))
            Capsule().fill(.white.opacity(0.45)).frame(width: w * clamp(buffered))
            if stalled, buffered > 0.005 {
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.9)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 12)
                    .offset(x: max(w * clamp(buffered) - 12, 0))
            }
            // Downloaded pieces of a torrent stream: where you can jump without waiting.
            ForEach(Array(available.enumerated()), id: \.offset) { _, r in
                Rectangle().fill(.white.opacity(0.45))
                    .frame(width: max(1, w * (clamp(r.upperBound) - clamp(r.lowerBound))))
                    .offset(x: w * clamp(r.lowerBound))
            }
            Capsule().fill(Palette.brand).frame(width: w * shown)
            if let (a, b) = loop {
                Rectangle().fill(Palette.brandBright.opacity(0.55))
                    .frame(width: max(2, w * (clamp(b ?? a) - clamp(a))))
                    .offset(x: w * clamp(a))
                // A and B ticks, so the loop reads even when it's short.
                Capsule().fill(.white).frame(width: 2, height: 12).offset(x: w * clamp(a) - 1)
                if let b { Capsule().fill(.white).frame(width: 2, height: 12).offset(x: w * clamp(b) - 1) }
            }
        }
        // Chapters cut 2 pt gaps through the whole track.
        .mask {
            ZStack(alignment: .leading) {
                Rectangle()
                ForEach(chapterMarks.filter { $0 > 0.002 && $0 < 0.998 }, id: \.self) { m in
                    Rectangle().frame(width: 2).offset(x: w * m - 1).blendMode(.destinationOut)
                }
            }
            .compositingGroup()
        }
        .animation(Motion.press) { $0.frame(height: active ? 7 : 4) }
    }

    /// The thumb is centred on a zero-width anchor, so growing it never shifts it.
    private func thumb(active: Bool) -> some View {
        Color.clear.frame(width: 0, height: 0)
            .overlay {
                Circle().fill(Palette.brand)
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2))
                    .shadow(color: .black.opacity(0.4), radius: 4)
                    .animation(Motion.press) {
                        $0.frame(width: active ? Self.activeThumbSize : Self.thumbSize,
                                 height: active ? Self.activeThumbSize : Self.thumbSize)
                    }
            }
    }

    private func bubble(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold)).monospacedDigit()
            .lineLimit(1)
            .frame(width: bubbleWidth, height: 24)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.2)))
    }

    /// 160 pt on Mac and iPad, 120 on iPhone.
    private var thumbnailWidth: CGFloat {
        #if os(iOS) || os(tvOS)
        sizeClass == .compact ? 120 : 160
        #else
        160
        #endif
    }

    /// Where the hover preview points: under the pointer or Pencil, moved by any barrel roll.
    private var previewFraction: Double? {
        guard let hoverFraction else { return nil }
        #if os(iOS)
        if roll.steps != 0, duration > 0 {
            return clamp(hoverFraction + Double(roll.steps) * PencilRoll.secondsPerStep / duration)
        }
        #endif
        return hoverFraction
    }

    /// "+15 s · " while the barrel has moved the preview.
    private var rollPrefix: String {
        #if os(iOS)
        if roll.steps != 0, scrubFraction == nil {
            let s = Int(Double(roll.steps) * PencilRoll.secondsPerStep)
            return (s < 0 ? "−" : "+") + "\(abs(s)) s · "
        }
        #endif
        return ""
    }

    private var shownBubbleWidth: CGFloat { rollPrefix.isEmpty ? bubbleWidth : bubbleWidth + 52 }

    private func clamp(_ v: Double) -> Double { min(max(v.isFinite ? v : 0, 0), 1) }
}

#if os(iOS)
/// Barrel-roll notches from where the Pencil's roll was when it came over the bar.
struct PencilRoll: Equatable {
    static let secondsPerStep = 5.0
    /// One notch per 15° of roll.
    static let stepAngle = Double.pi / 12

    private var base: Double?
    private(set) var steps = 0
    /// Where a tap now would go (the rolled preview), while the barrel has moved it.
    var target: Double?
    /// A tap after rolling is under way (it holds the rolled spot until released).
    var tapping = false

    /// Takes the Pencil's roll; true when the notch count changed.
    mutating func update(angle: Double) -> Bool {
        guard let base else { self.base = angle; return false }
        // The shortest way round, so crossing ±180° doesn't jump a whole turn.
        var delta = angle - base
        while delta > .pi { delta -= 2 * .pi }
        while delta < -.pi { delta += 2 * .pi }
        let now = Int((delta / Self.stepAngle).rounded(.towardZero))
        guard now != steps else { return false }
        steps = now
        return true
    }
}

/// Reads a hovering Pencil Pro's barrel roll (UIKit only reports it while
/// hovering). A pointer, or a Pencil without roll, never reports a change.
struct PencilRollReader: UIGestureRecognizerRepresentable {
    let changed: (Double) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIHoverGestureRecognizer {
        let hover = UIHoverGestureRecognizer()
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        return hover
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIHoverGestureRecognizer, context: Context) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        changed(Double(recognizer.rollAngle))
    }
}
#endif
