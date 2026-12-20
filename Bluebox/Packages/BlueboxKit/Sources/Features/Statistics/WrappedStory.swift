#if !os(tvOS)  // a tap-through story; the TV has no taps, and no share sheet
import DesignSystem
import Domain
import SwiftUI

// My Bluebox Wrapped (decision pages mockups-wrapped-2026-12-11, all A, and
// mockups-wrapped-redesign-2026-12-11): a story that plays itself, tap to
// skip, a progress bar on top. Black, a glow in the theme colour and the
// poster blurred behind; the year's own watch bloom travelling from slide to
// slide in each poster's colours; compressed leaning type; real posters
// full-bleed where a slide is about one title; two guesses along the way;
// a watcher type; confetti for the big moments; and the last slide a card to
// share as a picture, in three styles. Every slide arrives its own way and
// keeps moving slowly until it's held. Under Reduce Motion nothing plays by
// itself, nothing keeps moving, and every slide simply crossfades.

/// Loads a year's story and its pictures, then plays it.
struct WrappedStoryHost: View {
    @Environment(AppModel.self) private var app
    let year: Int
    var onClose: () -> Void
    @State private var data: WrappedStoryData?
    @State private var images: [String: CGImage] = [:]
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let data {
                WrappedStoryView(data: data, images: images, onClose: onClose)
            } else if failed {
                VStack(spacing: Spacing.m) {
                    Text("Not enough watching for a story yet").font(.title3.weight(.bold))
                    Text("Wrapped needs at least an hour of watching, or something finished, in the year.")
                        .font(.subheadline).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center)
                    Button("Close", action: onClose).buttonStyle(SettingsActionStyle())
                }
                .padding(Spacing.xxl)
            } else {
                ProgressView().tint(Palette.textSecondary)
            }
        }
        .foregroundStyle(Palette.textPrimary)
        .preferredColorScheme(.dark)
        .task(id: "\(year)|\(app.currentProfileID)") {
            guard let loaded = await app.wrappedStory(year: year) else { failed = true; return }
            images = await loadImages(loaded)
            data = loaded
        }
    }

    /// Every picture the slides show, loaded before the first one plays so
    /// nothing pops in mid-animation and the share card can be drawn at once.
    private func loadImages(_ data: WrappedStoryData) async -> [String: CGImage] {
        var urls: [(String, URL, Int)] = data.posters.compactMap { id, art in
            app.imageURL(art, width: 500).map { (id, $0, 780) }
        }
        if let photo = data.wrapped.topActor?.profile, let url = app.imageURL(photo, width: 500) { urls.append(("actor", url, 780)) }
        return await withTaskGroup(of: (String, CGImage?).self) { group in
            for (id, url, width) in urls {
                group.addTask { (id, try? await ImagePipeline.shared.image(for: url, maxPixelWidth: width)) }
            }
            var out = [String: CGImage]()
            for await (id, image) in group { if let image { out[id] = image } }
            return out
        }
    }
}

/// One slide of the story.
enum WrappedSlide: Hashable, CaseIterable {
    case intro, guessHours, hours, guessShow, topShow, topShows, topFilm, actor, genre, months, clock, binge, type, finale

    /// The slides a year has material for, in order.
    static func slides(for w: Wrapped) -> [WrappedSlide] {
        let f = w.figures
        return allCases.filter { slide in
            switch slide {
            case .intro, .guessHours, .hours, .finale: true
            case .guessShow: WrappedRules.guessChoices(f) != nil
            case .topShow: f.topShow != nil
            case .topShows: f.topShows.count >= 3
            case .topFilm: f.topFilm != nil
            case .actor: w.topActor != nil
            case .genre: f.topGenre != nil
            case .months: f.busiestMonth != nil
            case .clock: WrappedRules.clock(byHour: f.byHour) != nil
            case .binge: f.longestBinge != nil
            case .type: WrappedRules.watcherType(f) != nil
            }
        }
    }

    /// How long it shows before moving on by itself. The guesses wait for an
    /// answer, and the last one waits.
    var duration: Double? {
        switch self {
        case .finale, .guessHours, .guessShow: nil
        case .topShows, .months: 7.5
        default: 6
        }
    }

    /// The big moments, with confetti: how long after arriving it falls.
    var confettiDelay: Double? {
        switch self {
        case .hours: 1.9
        case .topShow, .type, .finale: 0.6
        default: nil
        }
    }

    /// Where the watch bloom sits on this slide: its centre (a share of the
    /// story's width and height), its width (a share of the story's), how
    /// far it has turned and how strongly it shows. It travels between them.
    var bloom: (x: CGFloat, y: CGFloat, size: CGFloat, turn: Double, opacity: Double) {
        switch self {
        case .intro: (0.7, 0.26, 0.95, 0, 0.75)
        case .guessHours: (0.86, 0.16, 0.5, 30, 0.45)
        case .hours: (0.8, 0.24, 0.7, 55, 0.75)
        case .guessShow: (0.12, 0.16, 0.45, 80, 0.4)
        case .topShow: (0.86, 0.6, 0.42, 110, 0.6)
        case .topShows: (0.92, 0.1, 0.42, 140, 0.45)
        case .topFilm: (0.14, 0.58, 0.42, 170, 0.6)
        case .actor: (0.88, 0.14, 0.36, 200, 0.45)
        case .genre: (0.5, 0.4, 1.15, 230, 0.35)
        case .months: (0.5, 0.48, 0.55, 360, 0.75)  // upright, so the bright ray points at the month
        case .clock: (0.5, 0.46, 0.84, 360, 1)
        case .binge: (0.86, 0.56, 0.4, 390, 0.55)
        case .type: (0.5, 0.4, 0.72, 420, 0.95)
        case .finale: (0.5, 0.45, 1.3, 450, 0.22)
        }
    }

    /// Slides about one title: its poster or still fills the top of the screen.
    var isFullBleed: Bool { [.topShow, .topFilm, .actor, .binge].contains(self) }

    /// How this slide arrives: each its own, so the story never repeats a move.
    func insertion(_ reduceMotion: Bool, forward: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        switch self {
        case .intro: return .modifier(active: BlurZoom(blur: 24, scale: 0.6, opacity: 0), identity: BlurZoom(blur: 0, scale: 1, opacity: 1))
        case .guessHours: return .modifier(active: Rise(offset: -200, scale: 0.95, opacity: 0), identity: Rise(offset: 0, scale: 1, opacity: 1))
        case .hours: return .modifier(active: Rise(offset: 220, scale: 0.9, opacity: 0), identity: Rise(offset: 0, scale: 1, opacity: 1))
        case .guessShow: return .modifier(active: Tilt(angle: forward ? 70 : -70), identity: Tilt(angle: 0))
        case .topShow: return .modifier(active: Flip(angle: forward ? -95 : 95), identity: Flip(angle: 0))
        case .topShows: return .modifier(active: Skew(x: forward ? 340 : -340, angle: forward ? 10 : -10), identity: Skew(x: 0, angle: 0))
        case .topFilm: return .modifier(active: Iris(scale: 0.001), identity: Iris(scale: 3))
        case .actor: return .modifier(active: Shutter(open: 0), identity: Shutter(open: 1))
        case .genre: return .modifier(active: BlurZoom(blur: 30, scale: 1.6, opacity: 0), identity: BlurZoom(blur: 0, scale: 1, opacity: 1))
        case .months: return .modifier(active: Wipe(amount: 0, forward: forward), identity: Wipe(amount: 1, forward: forward))
        case .clock: return .modifier(active: Spin(angle: -120, scale: 0.4, opacity: 0), identity: Spin(angle: 0, scale: 1, opacity: 1))
        case .binge: return .modifier(active: Drop(offset: -500, angle: -6), identity: Drop(offset: 0, angle: 0))
        case .type: return .modifier(active: BlurZoom(blur: 18, scale: 0.3, opacity: 0), identity: BlurZoom(blur: 0, scale: 1, opacity: 1))
        case .finale: return .modifier(active: Rise(offset: 0, scale: 1.25, opacity: 0), identity: Rise(offset: 0, scale: 1, opacity: 1))
        }
    }

    /// Whatever was showing steps back and dims as the next one arrives.
    static func removal(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .modifier(active: BlurZoom(blur: 12, scale: 0.92, opacity: 0), identity: BlurZoom(blur: 0, scale: 1, opacity: 1))
    }
}

/// Slides use portrait compositions. Fit the artwork and type together, but
/// leave navigation, progress and Close in the window's own points.
struct WrappedStoryLayout {
    let viewport: CGSize
    let canvas: CGSize
    let scale: CGFloat
    let sideButtons: Bool
    let hintHeight: CGFloat
    let radius: CGFloat
    var contentTop: CGFloat { max(96, 74 / scale) }

    static func sheet(in window: CGSize) -> CGSize {
        CGSize(width: min(660, max(1, window.width - 24)),
               height: min(870, max(1, window.height - 36)))
    }

    init(in size: CGSize, desktop: Bool) {
        let width = max(1, size.width)
        let height = max(1, size.height)
        sideButtons = width >= 560 || width >= height * 0.60 + 152
        hintHeight = desktop && height >= 620 && width >= 350 ? 28 : 0
        let inset: CGFloat = sideButtons && height >= 620 ? 16 : 0
        let availableWidth = width - (sideButtons ? 152 : 0)
        let availableHeight = height - hintHeight - inset * 2
        let h = min(availableHeight, availableWidth * 2.35, 1080)
        let w = min(availableWidth, h * 0.60, 560)
        viewport = CGSize(width: w, height: h)
        radius = w < width - 1 ? 22 : 0
        // Leave phone type at its native size. The ladder and guesses need
        // at least this much layout space even on short laptop screens.
        scale = min(w / 372, h / 680, max(1, w / 420))
        canvas = CGSize(width: w / scale, height: h / scale)
    }
}

struct WrappedStoryView: View {
    let data: WrappedStoryData
    let images: [String: CGImage]
    /// Each picture's two colours, read once.
    let palettes: [String: PosterPalette]
    var onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    @State private var progress: Double = 0
    @State private var paused = false
    @State private var forward = true
    @State private var showsHow = false
    @FocusState private var focused: Bool
    @State private var pressStart: Date?
    @State private var holdTask: Task<Void, Never>?
    /// How far a finger is dragging, for the layers that shift with it.
    @State private var drag = CGSize.zero
    @State private var confetti = 0
    /// The answers to the two guesses, once given.
    @State private var hourGuess: Double?
    @State private var showGuess: String?

    init(data: WrappedStoryData, images: [String: CGImage], startAt: Int = 0, hourGuess: Double? = nil, showGuess: String? = nil,
         onClose: @escaping () -> Void) {
        self.data = data; self.images = images; self.onClose = onClose
        palettes = images.compactMapValues(PosterPalette.of)
        _index = State(initialValue: startAt)
        _hourGuess = State(initialValue: hourGuess)
        _showGuess = State(initialValue: showGuess)
    }

    private var slides: [WrappedSlide] { WrappedSlide.slides(for: data.wrapped) }
    private var slide: WrappedSlide { slides[min(index, slides.count - 1)] }

    var body: some View {
        GeometryReader { geo in
            #if os(macOS)
            let layout = WrappedStoryLayout(in: geo.size, desktop: true)
            #else
            let layout = WrappedStoryLayout(in: geo.size, desktop: false)
            #endif
            // Keep the same story alive through rotation and Split View resizing.
            ZStack {
                story(layout)
                    .frame(width: layout.viewport.width, height: layout.viewport.height)
                    .clipShape(RoundedRectangle(cornerRadius: layout.radius, style: .continuous))
                if layout.sideButtons {
                    HStack {
                        arrow("chevron.left", enabled: index > 0) { go(-1) }
                            .accessibilityLabel("Previous")
                        Spacer()
                        arrow("chevron.right", enabled: index < slides.count - 1) { go(1) }
                            .accessibilityLabel("Next")
                    }
                    .frame(width: layout.viewport.width + 152)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, layout.hintHeight)
            #if os(macOS)
            .overlay(alignment: .bottom) {
                if layout.hintHeight > 0 {
                    Text("← → to move · Space to pause · Esc to close")
                        .font(.caption).foregroundStyle(Palette.textSecondary).padding(.bottom, Spacing.s)
                }
            }
            #endif
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func story(_ layout: WrappedStoryLayout) -> some View {
        Color.black.overlay {
            ZStack {
                WrappedBackdrop(image: imageKey(slide).flatMap { images[$0] }, seed: index, reduceMotion: reduceMotion)
                bloom(size: layout.canvas)
                content(slide, size: layout.canvas, top: layout.contentTop)
                    .id(slide)
                    .transition(.asymmetric(insertion: slide.insertion(reduceMotion, forward: forward),
                                            removal: WrappedSlide.removal(reduceMotion)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ConfettiBurst(trigger: confetti, palette: palette(slide))
            }
            .frame(width: layout.canvas.width, height: layout.canvas.height)
            .scaleEffect(layout.scale)
            .frame(width: layout.viewport.width, height: layout.viewport.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(storyGesture(width: layout.viewport.width))
        }
        .overlay(alignment: .top) { controls }
        .environment(\.wrappedStill, paused || reduceMotion)
        .environment(\.wrappedDrag, reduceMotion ? .zero : drag)
        .background(Color.black)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.rightArrow) { go(1); return .handled }
        .onKeyPress(.space) { paused.toggle(); return .handled }
        .onKeyPress(.escape) { onClose(); return .handled }
        .task(id: "\(index)|\(paused)|\(reduceMotion)") { await play() }
        .task(id: "\(index)|\(reduceMotion)") { await celebrate() }
        .sheet(isPresented: $showsHow) { WrappedHowSheet() }
        .onChange(of: showsHow) { _, open in paused = open }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text("Next")) { go(1) }
        .accessibilityAction(named: Text("Previous")) { go(-1) }
    }

    // MARK: Moving through

    private var controls: some View {
        VStack(spacing: Spacing.s) {
            progressBar
            HStack {
                Text(verbatim: "Bluebox · \(data.wrapped.year)")
                    .font(.caption.weight(.heavy)).kerning(1).foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                if paused && !reduceMotion {
                    Image(systemName: "pause.fill").font(.caption).foregroundStyle(.white.opacity(0.7))
                        .transition(Motion.pop(reduceMotion))
                }
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.body.weight(.bold)).frame(width: 36, height: 36)
                        .background(.white.opacity(0.12), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.top, Spacing.m)
    }

    /// Fills the current slide's bar and moves on, unless paused, the slide
    /// waits (a guess, the last), or Reduce Motion is on (nothing moves by itself).
    private func play() async {
        guard let duration = slide.duration, !reduceMotion, !paused else { return }
        let step = 0.05
        while progress < 1 {
            try? await Task.sleep(for: .seconds(step))
            if Task.isCancelled { return }
            progress = min(1, progress + step / duration)
        }
        go(1)
    }

    /// Confetti for the big moments, once the slide has landed.
    private func celebrate() async {
        guard !reduceMotion, let delay = slide.confettiDelay else { return }
        try? await Task.sleep(for: .seconds(delay))
        if !Task.isCancelled { confetti += 1 }
    }

    private func go(_ delta: Int) {
        let next = index + delta
        guard slides.indices.contains(next) else {
            if delta < 0 { progress = 0 }  // back on the first slide: start it again
            return
        }
        forward = delta > 0
        withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(response: 0.62, dampingFraction: 0.84)) {
            index = next
        }
        progress = 0
        WrappedFeel.arrive()
    }

    /// Like any story: tap the left third to go back and the rest to go on,
    /// swipe either way, and hold to pause until you let go. The layers
    /// shift a little with the finger as it drags.
    private func storyGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !reduceMotion { drag = value.translation }
                guard pressStart == nil else { return }
                pressStart = Date()
                holdTask = Task {
                    try? await Task.sleep(for: .seconds(0.25))
                    if !Task.isCancelled, pressStart != nil, !reduceMotion { paused = true }
                }
            }
            .onEnded { value in
                holdTask?.cancel()
                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { drag = .zero }
                let held = pressStart.map { Date().timeIntervalSince($0) } ?? 0
                pressStart = nil
                let wasHolding = paused && held >= 0.25
                if wasHolding { paused = false }
                if value.translation.width < -60 { go(1) }
                else if value.translation.width > 60 { go(-1) }
                else if !wasHolding, abs(value.translation.height) < 40 { go(value.location.x < width / 3 ? -1 : 1) }
            }
    }

    private var progressBar: some View {
        HStack(spacing: 4) {
            ForEach(slides.indices, id: \.self) { i in
                GeometryReader { g in
                    Capsule().fill(.white.opacity(0.25))
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white)
                                .frame(width: g.size.width * fill(i))
                        }
                }
                .frame(height: 3)
            }
        }
        .accessibilityHidden(true)
    }

    private func fill(_ i: Int) -> Double {
        if i < index { return 1 }
        if i > index { return 0 }
        return reduceMotion || slide.duration == nil ? 1 : progress
    }

    private func arrow(_ symbol: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title2.weight(.bold)).frame(width: 52, height: 52)
                .background(.white.opacity(enabled ? 0.12 : 0.04), in: Circle())
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.3))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: Pictures and colours

    /// The picture each slide is lit by: the thing it's about, or one of the
    /// year's other shows so the colours change as the story goes. None on
    /// the top show guess, which would give the answer away.
    private func imageKey(_ s: WrappedSlide) -> String? {
        let f = data.wrapped.figures
        let shows = f.topShows.map(\.id)
        func show(_ i: Int) -> String? { shows.indices.contains(i) ? shows[i] : shows.first ?? f.topFilm?.id }
        switch s {
        case .guessShow: return nil
        case .topFilm: return f.topFilm?.id
        case .actor: return images["actor"] != nil ? "actor" : show(0)
        case .binge, .type: return f.longestBinge?.show.rawValue ?? show(0)
        case .topShows: return show(1)
        case .genre: return show(2)
        case .months: return show(3)
        case .clock: return show(4)
        default: return show(0)
        }
    }

    private func palette(_ s: WrappedSlide) -> PosterPalette {
        imageKey(s).flatMap { palettes[$0] } ?? .theme
    }

    // MARK: The bloom

    /// The year's watch bloom, travelling to its place on each slide and
    /// taking on that slide's colours. Under Reduce Motion it fades across.
    private func bloom(size: CGSize) -> some View {
        let spot = slide.bloom
        let f = data.wrapped.figures
        let side = size.width * spot.size
        return WatchBloom(byHour: f.byHour, byMonth: f.byMonth, palette: palette(slide),
                          clockLabels: slide == .clock, hand: slide == .clock ? WrappedRules.peakHour(byHour: f.byHour) : nil)
            .frame(width: side, height: side)
            .rotationEffect(.degrees(slide == .clock ? 0 : spot.turn))
            .opacity(spot.opacity)
            .position(x: size.width * spot.x, y: size.height * spot.y)
            .offset(x: drag.width * 0.05, y: drag.height * 0.05)
            .id(reduceMotion ? AnyHashable(slide) : AnyHashable(0))
            .transition(.opacity)
            .allowsHitTesting(false)
    }

    // MARK: Slides

    @ViewBuilder private func content(_ slide: WrappedSlide, size: CGSize, top: CGFloat) -> some View {
        let w = data.wrapped
        let f = w.figures
        let next = { go(1) }
        if slide.isFullBleed {
            switch slide {
            case .topShow:
                if let show = f.topShow {
                    TopTitleSlide(kicker: "Your top show", item: show, image: images[show.id], palette: palette(slide), isShow: true, size: size)
                }
            case .topFilm:
                if let film = f.topFilm {
                    TopTitleSlide(kicker: "Your top film", item: film, image: images[film.id], palette: palette(slide), isShow: false, size: size)
                }
            case .actor:
                if let actor = w.topActor { ActorSlide(actor: actor, image: images["actor"], palette: palette(slide), size: size) }
            default:
                if let binge = f.longestBinge {
                    BingeSlide(binge: binge, image: images[binge.show.rawValue], palette: palette(slide), size: size)
                }
            }
        } else {
            Group {
                switch slide {
                case .intro: IntroSlide(year: w.year, showsHow: $showsHow)
                case .guessHours: GuessHoursSlide(seconds: f.seconds, guess: $hourGuess, next: next)
                case .hours: HoursSlide(seconds: f.seconds, guess: hourGuess)
                case .guessShow:
                    if let choices = WrappedRules.guessChoices(f), let answer = f.topShow {
                        GuessShowSlide(choices: choices, answer: answer.id, images: images, picked: $showGuess,
                                       celebrate: { confetti += 1 }, next: next)
                    }
                case .topShows: TopFiveSlide(items: Array(f.topShows.prefix(5)), images: images)
                case .genre:
                    if let genre = f.topGenre { GenreSlide(genre: genre, others: Array(f.topGenres.dropFirst().prefix(3))) }
                case .months: MonthsSlide(byMonth: f.byMonth)
                case .clock: ClockSlide(byHour: f.byHour)
                case .type:
                    if let type = WrappedRules.watcherType(f) { TypeSlide(type: type, figures: f) }
                case .finale: FinaleSlide(data: data, images: images, showsHow: $showsHow)
                default: EmptyView()
                }
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.top, top)
            .padding(.bottom, Spacing.xxl)
            .frame(width: size.width, height: size.height)
        }
    }
}

// MARK: - The backdrop

/// Black, the slide's poster blurred far behind, and a glow in the theme
/// colour that drifts to a new place on every slide.
private struct WrappedBackdrop: View {
    let image: CGImage?
    let seed: Int
    let reduceMotion: Bool

    private static let spots: [UnitPoint] = [.topLeading, .bottomTrailing, .top, .bottomLeading, .trailing, .leading, .bottom, .topTrailing]

    var body: some View {
        ZStack {
            Color.black
            // In an overlay so a wide poster fills the story without widening
            // it: sized to fill, it pushed the slides and close button off the edge.
            if let image, let soft = SoftImage.of(image) {
                Color.clear.overlay {
                    Image(decorative: soft, scale: 1)
                        .resizable().interpolation(.high).scaledToFill()
                        .opacity(0.55)
                        .scaleEffect(1.3)
                }
                .clipped()
                .id(ObjectIdentifier(image))
                .transition(.opacity)
            }
            RadialGradient(colors: [Palette.brand.opacity(0.75), Palette.brandDeep.opacity(0.25), .clear],
                           center: Self.spots[seed % Self.spots.count], startRadius: 10, endRadius: 520)
                .blendMode(.screen)
            LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.3) : .easeInOut(duration: 1.1), value: seed)
        .accessibilityHidden(true)
    }
}

// MARK: - Slide pieces

/// Plays a slide's own entrance once it's on screen; at once under Reduce Motion.
private struct Entrance: ViewModifier {
    @Binding var shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.onAppear {
            if reduceMotion {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { shown = true }
            } else {
                withAnimation(.spring(response: 0.7, dampingFraction: 0.78).delay(0.15)) { shown = true }
            }
        }
    }
}

private struct Kicker: View {
    let text: String
    var body: some View {
        Text(ui: text).font(.footnote.weight(.heavy)).kerning(1.6).textCase(.uppercase).foregroundStyle(Palette.brandBright)
            .shadow(color: .black.opacity(0.7), radius: 6)
    }
}

/// A number that counts up to its value as it animates.
private struct CountingText: View, Animatable {
    var value: Double
    var decimals = 0
    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }
    var body: some View {
        Text(verbatim: decimals == 0 ? Int(value.rounded()).formatted() : value.formatted(.number.precision(.fractionLength(decimals))))
            .monospacedDigit()
    }
}

/// A word far bigger than the screen drifting slowly across behind a slide.
private struct Marquee: View {
    let text: String
    @Environment(\.wrappedStill) private var still
    @State private var width: CGFloat = 1

    var body: some View {
        TimelineView(.animation(paused: still)) { timeline in
            let t = still ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let word = Text(verbatim: text.uppercased() + "  ·  ").font(.wrapped(200)).wrappedLean().lineLimit(1)
            HStack(spacing: 0) {
                word.fixedSize().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
                word.fixedSize()
                word.fixedSize()
            }
            .offset(x: -CGFloat((t * 36).truncatingRemainder(dividingBy: Double(width))))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white.opacity(0.07))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct IntroSlide: View {
    let year: Int
    @Binding var showsHow: Bool
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Spacer()
            Kicker(text: "My Bluebox Wrapped")
            // The year, one digit at a time, rising in.
            HStack(spacing: 0) {
                ForEach(Array(String(year).enumerated()), id: \.offset) { i, ch in
                    Text(String(ch))
                        .font(.wrapped(170)).wrappedLean()
                        .offset(y: shown ? 0 : 90)
                        .opacity(shown ? 1 : 0)
                        .animation(.spring(response: 0.6, dampingFraction: 0.7).delay(0.12 * Double(i) + 0.1), value: shown)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: String(year)))
            Text("Your year of watching, in a few slides.")
                .font(.title2.weight(.bold))
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.5).delay(0.7), value: shown)
            Spacer()
            HowLink(showsHow: $showsHow)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Entrance(shown: $shown))
    }
}

private struct HowLink: View {
    @Binding var showsHow: Bool
    var body: some View {
        Button { showsHow = true } label: {
            Label("How this is worked out", systemImage: "info.circle")
                .font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
        }
        .buttonStyle(.plain)
    }
}

/// "Just show me", under each guess.
private struct SkipLink: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text("Just show me ›").font(.footnote.weight(.bold)).foregroundStyle(.white.opacity(0.7))
                .padding(.vertical, Spacing.s).padding(.horizontal, Spacing.m)
        }
        .buttonStyle(.plain)
    }
}

/// Before the count: a guess at the year's hours, on a slider.
private struct GuessHoursSlide: View {
    let seconds: TimeInterval
    @Binding var guess: Double?
    let next: () -> Void
    @State private var value: Double = 100
    @State private var shown = false

    /// Wide enough that where the real figure falls isn't obvious.
    private var top: Double { seconds / 3600 > 900 ? 3000 : 1000 }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Kicker(text: "Before we tell you")
            Text("How many hours do you think you watched?")
                .font(.wrapped(46)).wrappedLean().lineLimit(3).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            CountingText(value: guess ?? value)
                .font(.wrapped(130)).wrappedLean().foregroundStyle(Palette.brandBright)
                .lineLimit(1).minimumScaleFactor(0.5)
                .contentTransition(.numericText())
                .accessibilityHidden(true)
            BlueboxSlider(value: $value, in: 0...top, step: 10)
                .disabled(guess != nil)
                .accessibilityLabel(Text("Your guess, in hours"))
                .accessibilityValue(Text(verbatim: Int(value).formatted()))
            Spacer(minLength: 0)
            HStack {
                Button {
                    guard guess == nil else { return }
                    guess = value
                    WrappedFeel.land()
                    Task {
                        try? await Task.sleep(for: .seconds(0.5))
                        next()
                    }
                } label: {
                    Text("Lock it in").font(.headline.weight(.bold)).foregroundStyle(.black)
                        .padding(.horizontal, Spacing.xl).padding(.vertical, 14)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(guess != nil)
                Spacer()
                SkipLink(action: next)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(shown ? 1 : 0)
        .modifier(Entrance(shown: $shown))
        .onAppear { if let guess { value = guess } }
    }
}

private struct HoursSlide: View {
    let seconds: TimeInterval
    let guess: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        let hours = seconds / 3600
        VStack(alignment: .leading, spacing: Spacing.s) {
            Spacer()
            Kicker(text: "You watched")
            CountingText(value: shown ? hours : 0, decimals: hours < 10 ? 1 : 0)
                .font(.wrapped(160)).wrappedLean()
                .foregroundStyle(Palette.brandBright)
                .animation(.easeOut(duration: 1.8), value: shown)
                .minimumScaleFactor(0.4).lineLimit(1)
            Text("Hours").font(.wrapped(60)).wrappedLean().textCase(.uppercase).padding(.top, -Spacing.l)
            comparison
                .font(.title2.weight(.bold))
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 20)
                .animation(.spring(response: 0.6, dampingFraction: 0.8).delay(1.5), value: shown)
            if let guess {
                verdict(guess)
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
                    .background(.white.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.brandBright.opacity(0.6)))
                    .padding(.top, Spacing.s)
                    .opacity(shown ? 1 : 0)
                    .scaleEffect(shown ? 1 : 0.6, anchor: .leading)
                    .animation(.spring(response: 0.5, dampingFraction: 0.6).delay(2.0), value: shown)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Entrance(shown: $shown))
        .task { await feel() }
    }

    /// Ticks while the number counts, and a firmer tap as it lands.
    private func feel() async {
        if !reduceMotion {
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(140))
                if Task.isCancelled { return }
                WrappedFeel.tick()
            }
        }
        WrappedFeel.land()
    }

    private func verdict(_ guess: Double) -> Text {
        let n = Int(guess.rounded())
        switch WrappedRules.verdict(guess: guess, actual: seconds / 3600) {
        case .spotOn: return Text("You guessed \(n). Spot on.")
        case .close: return Text("You guessed \(n). Close.")
        case .far: return Text("You guessed \(n). Not even close.")
        }
    }

    private var comparison: Text {
        switch WrappedRules.comparison(seconds: seconds) {
        case .films(let n): n == 1 ? Text("About as long as a feature film.") : Text("As long as \(n) feature films back to back.")
        case .flights(let n): n == 1 ? Text("That's a flight from London to Sydney.") : Text("That's \(n) flights from London to Sydney.")
        case .days(let n): Text("That's \(n) whole days, without a break.")
        case .moonTrips(let n): n == 1 ? Text("Long enough to fly to the Moon and back.") : Text("Long enough to fly to the Moon and back \(n) times.")
        }
    }
}

private struct PosterArt: View {
    let image: CGImage?
    let name: String
    var body: some View {
        // An unusually wide poster must not widen a guess or a top-five row.
        Palette.elevated
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Text(verbatim: name).font(.headline.weight(.heavy)).multilineTextAlignment(.center)
                        .lineLimit(4).minimumScaleFactor(0.65).padding(Spacing.s)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
    }
}

/// "Which was your top show?": three of the year's real posters to tap.
private struct GuessShowSlide: View {
    let choices: [WatchStatistics.Ranked]
    let answer: String
    let images: [String: CGImage]
    @Binding var picked: String?
    let celebrate: () -> Void
    let next: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Kicker(text: "Before we tell you")
            Text("Which was your top show?").font(.wrapped(50)).wrappedLean().lineLimit(2).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: Spacing.m) {
                ForEach(Array(choices.enumerated()), id: \.element.id) { i, choice in
                    Button { pick(choice.id) } label: {
                        VStack(spacing: Spacing.s) {
                            PosterArt(image: images[choice.id], name: choice.name)
                                .overlay {
                                    RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                                        .strokeBorder(Palette.brandBright, lineWidth: revealed && choice.id == answer ? 4 : 0)
                                }
                                .shadow(color: revealed && choice.id == answer ? Palette.brand : .clear, radius: 24)
                            Text(verbatim: choice.name).font(.caption.weight(.heavy)).lineLimit(2).multilineTextAlignment(.center)
                        }
                        .scaleEffect(revealed && !reduceMotion ? (choice.id == answer ? 1.08 : 0.92) : 1)
                        .offset(y: revealed && choice.id == answer && !reduceMotion ? -10 : 0)
                        .opacity(revealed && choice.id != answer ? 0.4 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(revealed)
                    .frame(maxWidth: .infinity)
                    .offset(y: shown ? 0 : 300)
                    .animation(.spring(response: 0.55, dampingFraction: 0.72).delay(0.12 * Double(i) + 0.2), value: shown)
                    .accessibilityLabel(Text(verbatim: choice.name))
                }
            }
            .animation(reduceMotion ? Motion.appear : .spring(response: 0.45, dampingFraction: 0.6), value: picked)
            Group {
                if let picked {
                    if picked == answer {
                        Text("You got it.")
                    } else if let right = choices.first(where: { $0.id == answer }) {
                        Text("It was \(right.name).")
                    }
                } else {
                    Text("Tap one. The story waits for you.")
                }
            }
            .font(.title3.weight(.bold))
            .frame(maxWidth: .infinity)
            .contentTransition(.opacity)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                SkipLink(action: next)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Entrance(shown: $shown))
    }

    private var revealed: Bool { picked != nil }

    private func pick(_ id: String) {
        guard picked == nil else { return }
        picked = id
        WrappedFeel.land()
        if id == answer { celebrate() }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            next()
        }
    }
}

/// A slide about one title: its picture fills the top of the screen,
/// drifting, and melts into black, with the words across the bottom.
private struct FullBleed<Content: View>: View {
    let image: CGImage?
    let palette: PosterPalette
    let size: CGSize
    @ViewBuilder var content: Content
    @State private var shown = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            VStack(spacing: 0) {
                ZStack {
                    LinearGradient(colors: [palette.vividColor.opacity(0.7), palette.deepColor], startPoint: .top, endPoint: .bottom)
                    if let image { DriftingImage(image: image) }
                }
                .frame(width: size.width, height: size.height * 0.64)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.32),
                                             .init(color: .black.opacity(0.35), location: 0.7), .init(color: .clear, location: 0.95)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom).frame(height: 130)
                }
                .scaleEffect(shown ? 1 : 1.12)
                .opacity(shown ? 1 : 0)
                Spacer(minLength: 0)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.m) { content }
                .padding(.horizontal, Spacing.xl)
                .padding(.bottom, Spacing.xxl + Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: size.width, height: size.height)
        .modifier(Entrance(shown: $shown))
    }
}

private struct TopTitleSlide: View {
    let kicker: String
    let item: WatchStatistics.Ranked
    let image: CGImage?
    let palette: PosterPalette
    let isShow: Bool
    let size: CGSize
    @State private var shown = false

    var body: some View {
        FullBleed(image: image, palette: palette, size: size) {
            Kicker(text: kicker)
            Text(verbatim: item.name)
                .font(.wrapped(84)).wrappedLean().textCase(.uppercase).lineLimit(2).minimumScaleFactor(0.4)
                .shadow(color: .black.opacity(0.5), radius: 20)
                .opacity(shown ? 1 : 0).offset(x: shown ? 0 : -40)
                .animation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.35), value: shown)
            Text(detail).font(.title3.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.5).delay(0.6), value: shown)
        }
        .modifier(Entrance(shown: $shown))
    }

    private var detail: String {
        let hours = StatFormat.hours(item.seconds)
        guard isShow else { return hours }
        return item.count == 1 ? String(localized: "\(hours) · 1 episode") : String(localized: "\(hours) · \(item.count) episodes")
    }
}

/// The top five as a ladder: the leader big, the rest falling away.
private struct TopFiveSlide: View {
    let items: [WatchStatistics.Ranked]
    let images: [String: CGImage]
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Kicker(text: "Your top shows")
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                let lead = i == 0
                HStack(spacing: Spacing.m) {
                    Text("\(i + 1)").font(.wrapped(lead ? 76 : 40)).monospacedDigit().wrappedLean()
                        .foregroundStyle(lead ? Palette.brandBright : .white.opacity(0.5)).frame(width: lead ? 50 : 34)
                    PosterArt(image: images[item.id], name: "").frame(width: lead ? 100 : 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.name)
                            .font(lead ? .wrapped(38) : .headline.weight(.heavy))
                            .textCase(lead ? .uppercase : nil)
                            .lineLimit(lead ? 2 : 1).minimumScaleFactor(0.6)
                        Text(StatFormat.hours(item.seconds)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .opacity(1 - 0.12 * Double(i))
                // In from alternate sides, one after another.
                .offset(x: shown ? 0 : (i.isMultiple(of: 2) ? -420 : 420))
                .rotationEffect(.degrees(shown ? 0 : (i.isMultiple(of: 2) ? -8 : 8)))
                .animation(.spring(response: 0.55, dampingFraction: 0.75).delay(0.18 * Double(i) + 0.2), value: shown)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Entrance(shown: $shown))
    }
}

private struct ActorSlide: View {
    let actor: Wrapped.Actor
    let image: CGImage?
    let palette: PosterPalette
    let size: CGSize
    @State private var shown = false

    var body: some View {
        FullBleed(image: image, palette: palette, size: size) {
            Kicker(text: "The face of your year")
            // The name, letter by letter.
            HStack(spacing: 0) {
                ForEach(Array(actor.name.uppercased().enumerated()), id: \.offset) { i, ch in
                    Text(String(ch))
                        .opacity(shown ? 1 : 0)
                        .blur(radius: shown ? 0 : 8)
                        .animation(.easeOut(duration: 0.35).delay(0.5 + 0.035 * Double(i)), value: shown)
                }
            }
            .font(.wrapped(64)).wrappedLean().lineLimit(1).minimumScaleFactor(0.4)
            .shadow(color: .black.opacity(0.5), radius: 20)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: actor.name))
            Text("On screen in \(actor.titles.count) of your titles, for \(StatFormat.hours(actor.seconds)).")
                .font(.headline).foregroundStyle(Palette.textSecondary)
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.5).delay(1.1), value: shown)
            Text(verbatim: actor.titles.prefix(3).joined(separator: " · "))
                .font(.subheadline.weight(.semibold)).lineLimit(2)
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.5).delay(1.3), value: shown)
        }
        .modifier(Entrance(shown: $shown))
    }
}

private struct GenreSlide: View {
    let genre: WatchStatistics.Ranked
    let others: [WatchStatistics.Ranked]
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Spacer()
            Kicker(text: "Your vibe")
            Text(verbatim: genre.name)
                .font(.wrapped(100)).wrappedLean().textCase(.uppercase).lineLimit(2).minimumScaleFactor(0.4)
                .foregroundStyle(LinearGradient(colors: [.white, Palette.brandBright], startPoint: .top, endPoint: .bottom))
                .shadow(color: Palette.brand.opacity(shown ? 0.9 : 0), radius: 30)
                .scaleEffect(shown ? 1 : 1.3, anchor: .leading)
            (genre.count == 1 ? Text("1 title, \(StatFormat.hours(genre.seconds))")
                              : Text("\(genre.count) titles, \(StatFormat.hours(genre.seconds))"))
                .font(.title3.weight(.semibold)).foregroundStyle(Palette.textSecondary)
            // The runners-up drop in like tags.
            HStack(spacing: Spacing.s) {
                ForEach(Array(others.enumerated()), id: \.element.id) { i, g in
                    Text(verbatim: g.name).font(.subheadline.weight(.bold))
                        .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                        .offset(y: shown ? 0 : -260)
                        .rotationEffect(.degrees(shown ? 0 : Double(i * 14 - 14)))
                        .animation(.spring(response: 0.6, dampingFraction: 0.55).delay(0.6 + 0.15 * Double(i)), value: shown)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) { Marquee(text: genre.name).padding(.horizontal, -Spacing.xl).padding(.top, 40) }
        .modifier(Entrance(shown: $shown))
    }
}

private struct MonthsSlide: View {
    let byMonth: [TimeInterval]
    @State private var shown = false

    var body: some View {
        let most = max(byMonth.max() ?? 1, 1)
        let peak = byMonth.firstIndex(of: most) ?? 0
        let names = Calendar.current.veryShortMonthSymbols
        VStack(alignment: .leading, spacing: Spacing.s) {
            Kicker(text: "Your busiest month")
            Text(verbatim: Calendar.current.monthSymbols[peak])
                .font(.wrapped(96)).wrappedLean().textCase(.uppercase).lineLimit(1).minimumScaleFactor(0.4)
            Text(StatFormat.hours(byMonth[peak])).font(.title3.weight(.semibold)).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: Spacing.l)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<12, id: \.self) { m in
                    VStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(m == peak ? Palette.brandBright : .white.opacity(0.28))
                            .shadow(color: m == peak ? Palette.brand : .clear, radius: 14)
                            .frame(height: max(4, 180 * byMonth[m] / most) * (shown ? 1 : 0.02), alignment: .bottom)
                            .animation(.spring(response: 0.7, dampingFraction: 0.7).delay(0.06 * Double(m) + 0.2), value: shown)
                        Text(verbatim: names[m]).font(.caption2.weight(.bold)).foregroundStyle(m == peak ? .white : Palette.textTertiary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 210, alignment: .bottom)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Entrance(shown: $shown))
    }
}

/// When You Watch: the bloom itself is the clock here, grown to the middle
/// of the screen with its hand at the busiest hour.
private struct ClockSlide: View {
    let byHour: [TimeInterval]
    @State private var shown = false

    var body: some View {
        let clock = WrappedRules.clock(byHour: byHour) ?? .primeTime
        let peak = WrappedRules.peakHour(byHour: byHour) ?? 20
        VStack(alignment: .leading, spacing: Spacing.s) {
            Kicker(text: "When you watch")
            Spacer(minLength: 0)
            Text(ui: clock.title).font(.wrapped(66)).wrappedLean().textCase(.uppercase).lineLimit(1).minimumScaleFactor(0.4)
                .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 30)
                .animation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.6), value: shown)
            Text("Mostly around \(StatFormat.hourLabel(peak)).").font(.title3.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.5).delay(1.0), value: shown)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Entrance(shown: $shown))
    }
}

extension WrappedRules.Clock {
    var title: String {
        switch self {
        case .earlyBird: "Early bird"
        case .afternoon: "Afternoon regular"
        case .primeTime: "Prime-time viewer"
        case .nightOwl: "Night owl"
        }
    }

    /// When, as the end of a sentence.
    var when: String {
        switch self {
        case .earlyBird: String(localized: "in the morning")
        case .afternoon: String(localized: "in the afternoon")
        case .primeTime: String(localized: "in the evening")
        case .nightOwl: String(localized: "late at night")
        }
    }
}

extension WrappedRules.WatcherType {
    /// Its name, one of twelve.
    var title: String {
        switch (clock, habit) {
        case (.earlyBird, .binger): "The Breakfast Binger"
        case (.earlyBird, .cinephile): "The Morning Matinee"
        case (.earlyBird, .steady): "The Early Riser"
        case (.afternoon, .binger): "The Afternoon Marathoner"
        case (.afternoon, .cinephile): "The Matinee Regular"
        case (.afternoon, .steady): "The Afternoon Regular"
        case (.primeTime, .binger): "The Prime-Time Binger"
        case (.primeTime, .cinephile): "The Film Night Host"
        case (.primeTime, .steady): "The Prime-Time Regular"
        case (.nightOwl, .binger): "The Midnight Binger"
        case (.nightOwl, .cinephile): "The Midnight Movie Buff"
        case (.nightOwl, .steady): "The Night Owl"
        }
    }

    /// Why, in a sentence.
    func reason(_ f: WatchStatistics.Year) -> String {
        switch habit {
        case .binger: String(localized: "Mostly \(clock.when), and once \(f.longestBinge?.episodes ?? 0) episodes in a day.")
        case .cinephile: String(localized: "Mostly \(clock.when), with \(f.filmsFinished) films finished.")
        case .steady: String(localized: "Mostly \(clock.when), a little and often.")
        }
    }
}

/// The year's title, from when and how you watched.
private struct TypeSlide: View {
    let type: WrappedRules.WatcherType
    let figures: WatchStatistics.Year
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Kicker(text: "Your watcher type")
            Spacer(minLength: 0)
            Text(ui: type.title)
                .font(.wrapped(70)).wrappedLean().textCase(.uppercase).lineLimit(3).minimumScaleFactor(0.5)
                .shadow(color: .black.opacity(0.6), radius: 20)
                .scaleEffect(shown ? 1 : 1.4, anchor: .bottomLeading)
                .opacity(shown ? 1 : 0)
            Text(verbatim: type.reason(figures))
                .font(.title3.weight(.bold)).foregroundStyle(Palette.textSecondary)
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.5).delay(0.8), value: shown)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Entrance(shown: $shown))
    }
}

private struct BingeSlide: View {
    let binge: WatchStatistics.Binge
    let image: CGImage?
    let palette: PosterPalette
    let size: CGSize
    @State private var shown = false

    var body: some View {
        let shownCards = min(binge.episodes, 12)
        FullBleed(image: image, palette: palette, size: size) {
            // One card per episode, dealt onto a pile.
            ZStack(alignment: .leading) {
                ForEach(0..<shownCards, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(i == shownCards - 1 ? Palette.brand : Palette.elevated)
                        .overlay(Text(verbatim: "E\(i + 1)").font(.caption.weight(.black)))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.white.opacity(0.2)))
                        .frame(width: 44, height: 60)
                        .rotationEffect(.degrees(shown ? Double(i - shownCards / 2) * 1.5 : 0))
                        .offset(x: shown ? CGFloat(i) * 18 : 0, y: shown ? 0 : -700)
                        .animation(.spring(response: 0.5, dampingFraction: 0.72).delay(0.08 * Double(i) + 0.2), value: shown)
                }
            }
            .frame(height: 66)
            .accessibilityHidden(true)
            Kicker(text: "Your longest binge")
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                CountingText(value: shown ? Double(binge.episodes) : 0)
                    .font(.wrapped(120)).wrappedLean().foregroundStyle(Palette.brandBright)
                    .animation(.easeOut(duration: 0.08 * Double(shownCards) + 0.4), value: shown)
                Text("Episodes").font(.wrapped(44)).wrappedLean().textCase(.uppercase)
            }
            Text(verbatim: binge.name).font(.wrapped(36)).wrappedLean().textCase(.uppercase).lineLimit(2)
            Text("in one day, \(binge.day.formatted(.dateTime.weekday(.wide).day().month(.wide)))")
                .font(.title3.weight(.semibold)).foregroundStyle(Palette.textSecondary)
        }
        .modifier(Entrance(shown: $shown))
    }
}

/// The share card's three looks.
enum WrappedShareStyle: String, CaseIterable, Identifiable {
    case poster, ticket, bloom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .poster: "Poster"
        case .ticket: "Ticket"
        case .bloom: "Bloom"
        }
    }
}

private struct FinaleSlide: View {
    let data: WrappedStoryData
    let images: [String: CGImage]
    @Binding var showsHow: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var shown = false
    @State private var style = WrappedShareStyle.poster
    @State private var picture: Image?

    var body: some View {
        VStack(spacing: Spacing.m) {
            // Drawn at the shared picture's size and scaled down to fit, so it
            // looks the same here as in the picture.
            WrappedShareCard(data: data, images: images, style: style)
                .frame(width: 360, height: 640)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .modifier(FitScale(size: CGSize(width: 360, height: 640)))
                .shadow(color: Palette.brand.opacity(0.6), radius: 40)
                .scaleEffect(shown ? 1 : 0.7)
                .rotationEffect(.degrees(shown ? 0 : -8))
                .frame(maxHeight: .infinity)
                .id(style)
                .transition(Motion.pop(reduceMotion, scale: 0.96))
            HStack(spacing: Spacing.s) {
                ForEach(WrappedShareStyle.allCases) { s in
                    CategoryChip(s.title, selected: style == s) {
                        withAnimation(Motion.snappy(reduceMotion)) { style = s }
                    }
                }
            }
            .selectionHaptic(style)
            if let picture {
                ShareLink(item: picture, preview: SharePreview(Text("My \(String(data.wrapped.year)) in Bluebox"), image: picture)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.headline.weight(.bold)).foregroundStyle(.black)
                        .frame(maxWidth: 260).padding(.vertical, 14)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .transition(Motion.pop(reduceMotion))
            }
            HowLink(showsHow: $showsHow)
        }
        .overlay { if !reduceMotion { Sparks().allowsHitTesting(false) } }
        .modifier(Entrance(shown: $shown))
        .task(id: style) { picture = renderPicture() }
    }

    /// The card as a picture, the shape of a phone story, drawn here: nothing
    /// is uploaded, and it only leaves when it's shared.
    @MainActor private func renderPicture() -> Image? {
        let renderer = ImageRenderer(content: WrappedShareCard(data: data, images: images, style: style)
            .frame(width: 360, height: 640).environment(\.wrappedStill, true))
        renderer.scale = 3
        return renderer.cgImage.map { Image(decorative: $0, scale: displayScale) }
    }
}

/// Scales a fixed-size view down to fit the space it's offered, keeping its shape.
private struct FitScale: ViewModifier {
    let size: CGSize
    func body(content: Content) -> some View {
        GeometryReader { geo in
            let scale = min(1, geo.size.width / size.width, geo.size.height / size.height)
            content.scaleEffect(scale).frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The share card: the year on one picture, as a poster, a ticket or a bloom.
struct WrappedShareCard: View {
    let data: WrappedStoryData
    let images: [String: CGImage]
    var style: WrappedShareStyle = .poster

    private var f: WatchStatistics.Year { data.wrapped.figures }
    private var topImage: CGImage? { f.topShow.flatMap { images[$0.id] } ?? f.topFilm.flatMap { images[$0.id] } }
    private var palette: PosterPalette { topImage.flatMap(PosterPalette.of) ?? .theme }

    var body: some View {
        Group {
            switch style {
            case .poster: posterCard
            case .ticket: ticketCard
            case .bloom: bloomCard
            }
        }
        .foregroundStyle(.white)
        .frame(width: 360, height: 640)
        .clipped()
        .environment(\.wrappedStill, true)
    }

    /// The top show full-bleed, the figure huge, the top five in a row.
    private var posterCard: some View {
        ZStack(alignment: .bottomLeading) {
            palette.deepColor
            if let topImage {
                VStack(spacing: 0) {
                    Color.clear.overlay { Image(decorative: topImage, scale: 1).resizable().scaledToFill() }.clipped()
                        .frame(height: 400)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.4), .init(color: .clear, location: 1)],
                                             startPoint: .top, endPoint: .bottom))
                    Spacer(minLength: 0)
                }
            }
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 10) {
                kicker
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(StatFormat.hoursNumber(f.seconds)).font(.wrapped(110)).wrappedLean().monospacedDigit()
                    unit.font(.wrapped(36)).wrappedLean().textCase(.uppercase).foregroundStyle(.white.opacity(0.8))
                }
                HStack(spacing: 6) {
                    ForEach(f.topShows.prefix(5)) { show in
                        if let image = images[show.id] {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                                .frame(width: 50, height: 75).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
                lines(dark: false)
                footer
            }
            .padding(24)
        }
    }

    /// An admit-one stub with a tear line and a barcode.
    private var ticketCard: some View {
        ZStack {
            Color.black
            if let topImage, let soft = SoftImage.of(topImage) {
                Color.clear.overlay { Image(decorative: soft, scale: 1).resizable().interpolation(.high).scaledToFill().opacity(0.7) }.clipped()
            }
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Admit one").font(.caption.weight(.heavy)).kerning(2).textCase(.uppercase).foregroundStyle(Palette.brand)
                        Spacer()
                        Text(verbatim: "BLUEBOX · \(data.wrapped.year)").font(.caption.weight(.heavy)).kerning(1.5)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(StatFormat.hoursNumber(f.seconds)).font(.wrapped(100)).wrappedLean().monospacedDigit()
                        unit.font(.wrapped(34)).wrappedLean().textCase(.uppercase).opacity(0.6)
                    }
                    lines(dark: true)
                }
                .padding(22)
                tearLine
                HStack(spacing: 14) {
                    if let topImage {
                        Image(decorative: topImage, scale: 1).resizable().scaledToFill()
                            .frame(width: 58, height: 87).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Top show").font(.caption2.weight(.heavy)).textCase(.uppercase).opacity(0.55)
                        Text(verbatim: f.topShow?.name ?? f.topFilm?.name ?? "").font(.wrapped(26)).wrappedLean().textCase(.uppercase).lineLimit(2)
                        Barcode(seed: data.wrapped.year &* 31 &+ Int(f.seconds)).frame(height: 26)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
            }
            .foregroundStyle(.black)
            .background(Color(white: 0.97), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .rotationEffect(.degrees(-2))
            .padding(.horizontal, 20)
        }
    }

    private var tearLine: some View {
        ZStack {
            Line().stroke(.black.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])).frame(height: 1).padding(.horizontal, 18)
            HStack {
                Circle().fill(.black).frame(width: 22, height: 22).offset(x: -11)
                Spacer()
                Circle().fill(.black).frame(width: 22, height: 22).offset(x: 11)
            }
        }
    }

    /// The watch bloom with the figures.
    private var bloomCard: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Palette.brand.opacity(0.6), .clear], center: .top, startRadius: 5, endRadius: 420)
            VStack(alignment: .leading, spacing: 10) {
                kicker
                WatchBloom(byHour: f.byHour, byMonth: f.byMonth, palette: palette)
                    .frame(width: 270, height: 270)
                    .frame(maxWidth: .infinity)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(StatFormat.hoursNumber(f.seconds)).font(.wrapped(84)).wrappedLean().monospacedDigit()
                    unit.font(.wrapped(30)).wrappedLean().textCase(.uppercase).foregroundStyle(.white.opacity(0.8))
                }
                lines(dark: false)
                Spacer(minLength: 0)
                footer
            }
            .padding(24)
        }
    }

    /// "Hours", or "Minutes" for a year of less than one.
    private var unit: Text { f.seconds >= 3600 ? Text("Hours") : Text("Minutes") }

    private var kicker: some View {
        Text(verbatim: "MY \(data.wrapped.year) IN BLUEBOX").font(.caption.weight(.heavy)).kerning(1.6).foregroundStyle(Palette.brandBright)
            .shadow(color: .black.opacity(0.7), radius: 6)
    }

    private var footer: some View {
        Text(verbatim: "Bluebox").font(.headline.weight(.black)).foregroundStyle(.white.opacity(0.8))
    }

    private func lines(dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let show = f.topShow, style != .ticket { line("Top show", show.name, dark: dark) }
            if let film = f.topFilm { line("Top film", film.name, dark: dark) }
            if let actor = data.wrapped.topActor { line("Most seen", actor.name, dark: dark) }
            if let genre = f.topGenre { line("Top genre", genre.name, dark: dark) }
            if let type = WrappedRules.watcherType(f) { line("Type", String(localized: String.LocalizationValue(type.title)), dark: dark) }
            line("Finished", StatFormat.split(films: f.filmsFinished, episodes: f.episodesFinished), dark: dark)
        }
    }

    private func line(_ label: String, _ value: String, dark: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(ui: label).font(.footnote.weight(.semibold)).opacity(0.6).frame(width: 82, alignment: .leading)
            Text(verbatim: value).font(.subheadline.weight(.bold)).lineLimit(1)
        }
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

/// A made-up barcode, the same for the same year.
private struct Barcode: View {
    let seed: Int
    var body: some View {
        Canvas { context, size in
            var state = UInt64(truncatingIfNeeded: seed) &+ 0x9E37_79B9
            var x: CGFloat = 0
            while x < size.width {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let w = CGFloat(1 + (state >> 60) % 3)
                if (state >> 58) & 1 == 0 {
                    context.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(.black))
                }
                x += w + 1
            }
        }
        .accessibilityHidden(true)
    }
}

/// Sparks in the theme colour drifting up behind the last slide.
private struct Sparks: View {
    @State private var start = Date()
    @Environment(\.wrappedStill) private var still
    var body: some View {
        TimelineView(.animation(paused: still)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSince(start)
                for i in 0..<36 {
                    let seed = Double(i) * 12.9898
                    let x = (sin(seed) * 0.5 + 0.5) * size.width
                    let speed = 40 + (cos(seed * 1.7) * 0.5 + 0.5) * 70
                    let y = size.height - ((t * speed + Double(i) * 37).truncatingRemainder(dividingBy: size.height + 40))
                    let r = 1.5 + (sin(seed * 3.1) * 0.5 + 0.5) * 2.5
                    let fade = min(1, t / 1.2)
                    ctx.opacity = 0.7 * fade
                    ctx.fill(Path(ellipseIn: CGRect(x: x + sin(t + seed) * 12, y: y, width: r * 2, height: r * 2)),
                             with: .color(i.isMultiple(of: 3) ? .white : Palette.brandBright))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// "How this is worked out", in plain words.
struct WrappedHowSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    Text("How this is worked out").font(.title2.weight(.heavy))
                    point("Worked out on this device", "From the watch progress Bluebox already keeps for this profile. If you're signed in, that progress comes from all your devices.")
                    point("Counted on the day you last watched", "Bluebox keeps one record per film or episode, not a log of every sitting. Each counts in the year and month you last watched it, so a title you rewatch moves to the newer date.")
                    point("Finished ones count in full", "A finished film or episode counts its whole length; anything else counts as far as you got. Less than 30 seconds doesn't count.")
                    point("The face of your year", "The actor billed near the top of the most titles you watched, weighted by how long you spent on them. They have to be in at least two.")
                    point("Your watch bloom", "A petal for each hour of the day, as long as you watched then, midnight at the top; a ray round the edge for each month. Its colours come from your posters, read on this device.")
                    point("Your watcher type", "When you watch most, and how: five or more episodes of one show in a day makes a binger; at least three films, and one for every three episodes, a film lover. Nothing new is recorded for it.")
                    point("The guesses", "Your answers stay in the story and are forgotten when it closes.")
                    point("Approximations, not a log", "So the figures are close, not exact.")
                    point("Nothing is uploaded", "The share picture is drawn here and only leaves your device if you share it. Last year's Wrapped is kept on this device as it was.")
                    point("Turning it off", "Settings › Features › Wrapped, for this profile.")
                }
                .padding(Spacing.xl)
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(minWidth: 280, idealWidth: 460, minHeight: 260, idealHeight: 500)
        #endif
    }

    private func point(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Transitions

private struct BlurZoom: ViewModifier {
    let blur: CGFloat, scale: CGFloat, opacity: Double
    func body(content: Content) -> some View { content.blur(radius: blur).scaleEffect(scale).opacity(opacity) }
}

private struct Rise: ViewModifier {
    let offset: CGFloat, scale: CGFloat, opacity: Double
    func body(content: Content) -> some View { content.offset(y: offset).scaleEffect(scale).opacity(opacity) }
}

private struct Flip: ViewModifier {
    let angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
            .opacity(1 - min(1, abs(angle) / 95))
    }
}

/// Tipping up from flat, like a card turned over towards you.
private struct Tilt: ViewModifier {
    let angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
            .opacity(1 - min(1, abs(angle) / 70))
    }
}

private struct Skew: ViewModifier {
    let x: CGFloat, angle: Double
    func body(content: Content) -> some View { content.offset(x: x).rotationEffect(.degrees(angle)).opacity(x == 0 ? 1 : 0) }
}

/// A circle opening from the middle.
private struct Iris: ViewModifier {
    let scale: CGFloat
    func body(content: Content) -> some View { content.mask(Circle().scaleEffect(scale)) }
}

/// Two halves sliding apart like a shutter.
private struct Shutter: ViewModifier {
    let open: CGFloat
    func body(content: Content) -> some View {
        content.mask(Rectangle().scaleEffect(x: 1, y: max(open, 0.001), anchor: .center))
    }
}

/// A sweep across from the side the story is moving towards.
private struct Wipe: ViewModifier {
    let amount: CGFloat, forward: Bool
    func body(content: Content) -> some View {
        content.mask(Rectangle().scaleEffect(x: max(amount, 0.001), y: 1, anchor: forward ? .leading : .trailing))
    }
}

private struct Spin: ViewModifier {
    let angle: Double, scale: CGFloat, opacity: Double
    func body(content: Content) -> some View { content.rotationEffect(.degrees(angle)).scaleEffect(scale).opacity(opacity) }
}

private struct Drop: ViewModifier {
    let offset: CGFloat, angle: Double
    func body(content: Content) -> some View { content.offset(y: offset).rotationEffect(.degrees(angle)).opacity(offset == 0 ? 1 : 0) }
}
#endif
