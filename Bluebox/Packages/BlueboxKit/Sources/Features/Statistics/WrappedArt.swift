#if !os(tvOS)
import DesignSystem
import Domain
import CoreImage
import SwiftUI
#if os(iOS)
import AudioToolbox
import UIKit
#endif

// The pieces Wrapped's slides are drawn from (decision page
// mockups-wrapped-redesign-2026-12-11): each poster's own colours, the
// watch bloom that travels through the story, confetti for the big
// moments, the compressed leaning type, and on iPhone the taps and soft
// sounds that go with them.

// MARK: - Poster colours

/// Two colours read from a poster: its most vivid well-lit colour and a deep
/// shade of its darkest third. Worked out on the device from the picture
/// already loaded for the story.
struct PosterPalette: Equatable {
    var vivid: Color.Resolved
    var deep: Color.Resolved

    var vividColor: Color { Color(vivid) }
    var deepColor: Color { Color(deep) }

    /// The theme colour's, for slides with no picture of their own.
    @MainActor static var theme: PosterPalette {
        let env = EnvironmentValues()
        return PosterPalette(vivid: Palette.brand.resolve(in: env), deep: Palette.brandDeep.resolve(in: env))
    }

    /// Both colours as one value a view can animate between posters.
    var animatableData: AnimatablePair<Color.Resolved.AnimatableData, Color.Resolved.AnimatableData> {
        get { AnimatablePair(vivid.animatableData, deep.animatableData) }
        set { vivid.animatableData = newValue.first; deep.animatableData = newValue.second }
    }

    /// Shrinks the picture to a few hundred pixels and reads them. Nil if it
    /// can't be drawn or has nothing bright enough (a black poster keeps the theme's).
    static func of(_ image: CGImage) -> PosterPalette? {
        let w = 24, h = 36
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        struct Pixel { let r, g, b, saturation, value: Double }
        var all = [Pixel]()
        all.reserveCapacity(w * h)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let most = max(r, g, b), least = min(r, g, b)
            all.append(Pixel(r: r, g: g, b: b, saturation: most > 0 ? (most - least) / most : 0, value: most))
        }
        let vivid = all.filter { $0.value > 0.35 }.sorted { $0.saturation * $0.value > $1.saturation * $1.value }.prefix(40)
        guard !vivid.isEmpty else { return nil }
        let dark = all.sorted { $0.value < $1.value }.prefix(all.count / 3)
        func mean(_ list: some Collection<Pixel>, scale: Double = 1) -> Color.Resolved {
            let n = Double(max(list.count, 1))
            return Color.Resolved(colorSpace: .sRGB, red: Float(list.reduce(0) { $0 + $1.r } / n * scale),
                                  green: Float(list.reduce(0) { $0 + $1.g } / n * scale),
                                  blue: Float(list.reduce(0) { $0 + $1.b } / n * scale))
        }
        return PosterPalette(vivid: mean(vivid), deep: mean(dark, scale: 0.55))
    }
}

// MARK: - Type

extension Font {
    /// Wrapped's figures and names: black, compressed and leaning forward.
    static func wrapped(_ size: CGFloat) -> Font {
        .system(size: size, weight: .black).width(.compressed)
    }
}

extension View {
    /// Leans the compressed type forward: a shear rather than italics, which
    /// the compressed width doesn't have. The bottom edge stays put, so it
    /// doesn't move out of line with the words below.
    func wrappedLean(_ amount: CGFloat = 0.16) -> some View {
        visualEffect { content, proxy in
            content.transformEffect(CGAffineTransform(a: 1, b: 0, c: -amount, d: 1, tx: amount * proxy.size.height, ty: 0))
        }
    }
}

// MARK: - Soft backdrops

/// A picture shrunk and blurred once with Core Image, for behind a slide:
/// soft however it's drawn, and cheaper than blurring the full picture live
/// on every frame.
enum SoftImage {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func of(_ image: CGImage, width: CGFloat = 160, radius: Double = 9) -> CGImage? {
        let input = CIImage(cgImage: image)
        let scale = width / max(input.extent.width, 1)
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: small.extent)
        return context.createCGImage(blurred, from: small.extent)
    }
}

// MARK: - Moving while held

/// Whether the story is held (paused) or Reduce Motion is on: everything
/// that keeps moving on a slide stands still.
private struct WrappedStillKey: EnvironmentKey { static let defaultValue = false }
/// How far a finger has dragged the story, for layers that shift at different speeds.
private struct WrappedDragKey: EnvironmentKey { static let defaultValue = CGSize.zero }

extension EnvironmentValues {
    var wrappedStill: Bool {
        get { self[WrappedStillKey.self] }
        set { self[WrappedStillKey.self] = newValue }
    }
    var wrappedDrag: CGSize {
        get { self[WrappedDragKey.self] }
        set { self[WrappedDragKey.self] = newValue }
    }
}

/// A picture that drifts and slowly zooms (a Ken Burns move) while the slide
/// is on screen, and shifts a little under a dragging finger.
struct DriftingImage: View {
    let image: CGImage
    var depth: CGFloat = 0.12
    @Environment(\.wrappedStill) private var still
    @Environment(\.wrappedDrag) private var drag

    var body: some View {
        TimelineView(.animation(paused: still)) { timeline in
            let t = still ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Color.clear.overlay {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .scaleEffect(1.08 + 0.05 * sin(t * 2 * .pi / 18))
                    .offset(x: 10 * sin(t * 2 * .pi / 23) + drag.width * depth, y: 6 * cos(t * 2 * .pi / 29) + drag.height * depth)
            }
            .clipped()
        }
    }
}

// MARK: - The watch bloom

/// The year drawn as a flower: a petal for each hour of the day, as long as
/// the watching at that hour (midnight at the top, noon at the bottom), and
/// a ray round the edge for each month, the busiest one bright. Nobody
/// else's looks the same.
struct WatchBloom: View, Animatable {
    let byHour: [TimeInterval]
    let byMonth: [TimeInterval]
    /// Blends from one poster's colours to the next as the bloom travels.
    var palette: PosterPalette
    /// "Midnight" and "Noon" at the top and bottom, and a hand at the
    /// busiest hour, when the bloom is the clock.
    var clockLabels = false
    var hand: Int?
    @Environment(\.wrappedStill) private var still

    nonisolated var animatableData: AnimatablePair<Color.Resolved.AnimatableData, Color.Resolved.AnimatableData> {
        get { palette.animatableData }
        set { palette.animatableData = newValue }
    }

    var body: some View {
        TimelineView(.animation(paused: still)) { timeline in
            let t = still ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                draw(in: &context, size: size, breath: 1 + 0.04 * sin(t * 2 * .pi / 6), turn: sin(t * 2 * .pi / 12) * 4)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, breath: Double, turn: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let r = min(size.width, size.height) / 2
        let hours = byHour.count == 24 ? byHour : Array(repeating: 1, count: 24)
        let most = max(hours.max() ?? 1, 1)
        var petals = context
        petals.translateBy(x: c.x, y: c.y)
        petals.rotate(by: .degrees(turn))
        for (h, v) in hours.enumerated() {
            // A square root, so quiet hours still make a petal and the flower stays full.
            let share = (v / most).squareRoot()
            let length = r * (0.3 + 0.52 * share) * breath
            let width = r * (0.1 + 0.12 * share)
            var petal = petals
            petal.rotate(by: .degrees(Double(h) * 15))
            petal.opacity = 0.5 + 0.5 * share
            petal.fill(Path(ellipseIn: CGRect(x: -width / 2, y: -length, width: width, height: length)),
                       with: .radialGradient(Gradient(colors: [palette.deepColor, palette.vividColor, .white]),
                                             center: .zero, startRadius: 0, endRadius: r * 0.8))
        }
        // A ray for each month, the busiest one bright and thicker.
        let months = byMonth.count == 12 ? byMonth : Array(repeating: 0, count: 12)
        let busiest = max(months.max() ?? 0, 1)
        let peak = months.firstIndex(of: months.max() ?? 0) ?? -1
        for (m, v) in months.enumerated() {
            // Half a step round on the clock, clear of Midnight and Noon.
            let a = (Double(m) * 30 - 90 + (clockLabels ? 15 : 0)) * .pi / 180
            let r0 = r * 0.86, r1 = r0 + r * 0.04 + r * 0.12 * (v / busiest)
            var ray = Path()
            ray.move(to: CGPoint(x: c.x + r0 * cos(a), y: c.y + r0 * sin(a)))
            ray.addLine(to: CGPoint(x: c.x + max(r1, r0 + 1) * cos(a), y: c.y + max(r1, r0 + 1) * sin(a)))
            context.stroke(ray, with: .color(m == peak ? .white : Palette.brandBright.opacity(0.7)),
                           style: StrokeStyle(lineWidth: m == peak ? 5 : 3, lineCap: .round))
        }
        context.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.07, y: c.y - r * 0.07, width: r * 0.14, height: r * 0.14)),
                     with: .color(Palette.brandBright))
        if let hand {
            let a = (Double(hand) * 15 - 90 + turn) * .pi / 180
            var line = Path()
            line.move(to: c)
            line.addLine(to: CGPoint(x: c.x + r * 0.7 * cos(a), y: c.y + r * 0.7 * sin(a)))
            context.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            context.fill(Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)), with: .color(.white))
        }
        if clockLabels {
            let style = Font.caption2.weight(.heavy)
            context.opacity = 0.7
            context.draw(Text("Midnight").font(style).kerning(1.2), at: CGPoint(x: c.x, y: c.y - r * 0.86), anchor: .bottom)
            context.draw(Text("Noon").font(style).kerning(1.2), at: CGPoint(x: c.x, y: c.y + r * 0.86), anchor: .top)
        }
    }
}

// MARK: - Confetti

/// A burst of confetti falling from the top in the slide's colours and the
/// theme colour, each time `trigger` goes up. Nothing under Reduce Motion.
struct ConfettiBurst: View {
    let trigger: Int
    var palette: PosterPalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?

    private static let life: TimeInterval = 2.8

    var body: some View {
        Group {
            if let start, !reduceMotion {
                TimelineView(.animation) { timeline in
                    let t = timeline.date.timeIntervalSince(start)
                    Canvas { context, size in draw(in: &context, size: size, t: t) }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) { _, new in
            guard new > 0, !reduceMotion else { return }
            let began = Date()
            start = began
            WrappedFeel.confetti()
            Task {
                try? await Task.sleep(for: .seconds(Self.life))
                if start == began { start = nil }
            }
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, t: TimeInterval) {
        let colours = [palette.vividColor, Palette.brandBright, .white, Palette.brand, palette.vividColor.opacity(0.8)]
        for i in 0..<70 {
            let seed = Double(i) * 12.9898
            let rand = { (k: Double) in (sin(seed * k) * 43758.5453).truncatingRemainder(dividingBy: 1).magnitude }
            let x0 = rand(1) * size.width
            let fall = 260 + rand(2) * 380
            let delay = rand(3) * 0.35
            let tt = max(0, t - delay)
            let y = -20 + tt * fall + 40 * tt * tt
            guard y < size.height + 20 else { continue }
            let x = x0 + sin(tt * (2 + rand(4) * 3) + seed) * 18
            var piece = context
            piece.translateBy(x: x, y: y)
            piece.rotate(by: .radians(tt * (3 + rand(5) * 6)))
            piece.opacity = min(1, (Self.life - t) / 0.6)
            let rect = i % 3 == 0 ? CGRect(x: -3, y: -3, width: 6, height: 6) : CGRect(x: -2.5, y: -5, width: 5, height: 10)
            piece.fill(i % 3 == 0 ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: 1), with: .color(colours[i % colours.count]))
        }
    }
}

// MARK: - Feel and sound (iPhone)

/// Taps and soft sounds on iPhone: a light tap and a whoosh as a slide
/// arrives, a firmer tap and a pop as a number lands or a guess is revealed,
/// ticks while the hours count, three quick taps with confetti. Haptics
/// follow the system setting; the sounds are system sounds, so they're
/// silent when the phone is. Made here, not shipped as files. Nothing on the Mac.
@MainActor enum WrappedFeel {
    static func arrive() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7)
        Sounds.shared.play(.whoosh)
        #endif
    }

    static func land() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Sounds.shared.play(.pop)
        #endif
    }

    static func tick() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        Sounds.shared.play(.tick)
        #endif
    }

    static func confetti() {
        #if os(iOS)
        let tap = UIImpactFeedbackGenerator(style: .rigid)
        Task { @MainActor in
            for _ in 0..<3 {
                tap.impactOccurred(intensity: 0.8)
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
        #endif
    }

    #if os(iOS)
    /// The three sounds, synthesised once into short WAVs in Caches and
    /// registered as system sounds.
    @MainActor final class Sounds {
        enum Kind: String, CaseIterable { case whoosh, tick, pop }
        static let shared = Sounds()
        private var ids: [Kind: SystemSoundID] = [:]

        func play(_ kind: Kind) {
            if ids[kind] == nil { ids[kind] = Self.register(kind) }
            if let id = ids[kind], id != 0 { AudioServicesPlaySystemSound(id) }
        }

        private static func register(_ kind: Kind) -> SystemSoundID {
            let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appending(path: "Bluebox/WrappedSound-\(kind.rawValue)-1.wav")
            if !FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? WrappedSynth.wav(WrappedSynth.samples(kind.rawValue)).write(to: url, options: .atomic)
            }
            var id: SystemSoundID = 0
            AudioServicesCreateSystemSoundID(url as CFURL, &id)
            return id
        }
    }
    #endif
}

/// The soft sounds, worked out as samples: a breathy whoosh of filtered
/// noise, a short tick, a rising pop. Quiet on purpose.
enum WrappedSynth {
    static let rate = 44_100.0

    static func samples(_ name: String) -> [Float] {
        switch name {
        case "whoosh":
            let n = Int(rate * 0.38)
            var out = [Float](repeating: 0, count: n)
            var low: Float = 0, seed: UInt32 = 12345
            for i in 0..<n {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Float(seed >> 9) / Float(1 << 23) * 2 - 1
                let p = Float(i) / Float(n)
                low += (0.02 + 0.25 * p * (1 - p) * 4) * (noise - low)  // the filter opens and closes
                out[i] = low * sin(.pi * p) * 0.5
            }
            return out
        case "tick":
            let n = Int(rate * 0.03)
            return (0..<n).map { i in
                let t = Double(i) / rate
                return Float(sin(2 * .pi * 2200 * t) * exp(-t * 180) * 0.25)
            }
        default:  // pop
            let n = Int(rate * 0.14)
            var phase = 0.0
            return (0..<n).map { i in
                let t = Double(i) / rate
                phase += 2 * .pi * (520 + 900 * t / 0.14) / rate
                return Float(sin(phase) * exp(-t * 26) * 0.32)
            }
        }
    }

    /// 16-bit mono PCM in a WAV wrapper.
    static func wav(_ samples: [Float]) -> Data {
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(bytes))
        for s in samples { put(Int16(max(-1, min(1, s)) * Float(Int16.max))) }
        return data
    }
}
#endif
