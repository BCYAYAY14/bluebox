import DesignSystem
import Domain
import SwiftUI

/// Retain the title, not the episode or its old position. Finishing an
/// episode can change both while the player covers the shelf.
enum TVWatchSelection {
    static func entry(in entries: [WatchEntry], keeping title: MediaKey?) -> WatchEntry? {
        if let title, let match = entries.first(where: { $0.title.key == title }) { return match }
        // New airings can precede the most recently played title in this row.
        return entries.max { $0.progress.updatedAt < $1.progress.updatedAt }
    }
}

#if os(tvOS)
/// The TV keeps the title in live type. Its picture can therefore use the
/// whole canvas, even when the catalogue has no still or the server is offline.
struct TVBackdrop: View {
    let title: Title
    let width: CGFloat
    var still: Artwork? = nil
    @Environment(AppModel.self) private var app
    @State private var loaded: (url: URL, image: CGImage)?

    var body: some View {
        let url = app.imageURL(still ?? title.backdrop ?? title.poster, width: width)
        let pixels = max(1, Int(width * 2))
        let cached = url.flatMap { ImagePipeline.shared.cachedNow($0, maxPixelWidth: pixels) }
        let picture = cached ?? (loaded?.url == url ? loaded?.image : nil)
        Color.clear.overlay {
            if let picture {
                Image(decorative: picture, scale: 1)
                    .resizable().scaledToFill()
                    .transition(.opacity)
            } else {
                TVLandscape(key: title.key)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(Motion.appear.delay(0.2))))
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else { loaded = nil; return }
            if let cached { loaded = (url, cached); return }
            guard let image = try? await ImagePipeline.shared.image(for: url, maxPixelWidth: pixels),
                  !Task.isCancelled else { return }
            withAnimation(Motion.appear) { loaded = (url, image) }
        }
    }
}

/// Stable across devices and sizes, so the landscape on a card is also the
/// one behind its title. Only drawn for missing art and during a cold load.
private struct TVLandscape: View {
    let key: MediaKey

    var body: some View {
        let seed = key.rawValue.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        let sky = seed % 3
        let light = Palette.brandBright
        let deep = Palette.brandDeep
        return Canvas { context, size in
            let w = size.width, h = size.height
            guard w > 0, h > 0 else { return }
            let bounds = CGRect(origin: .zero, size: size)
            let center = CGPoint(x: w * (0.67 + CGFloat(seed % 15) / 100), y: h * 0.43)
            let radius = h * (sky == 2 ? 0.30 : 0.12 + CGFloat(seed % 6) / 100)
            context.fill(Path(bounds), with: .radialGradient(
                Gradient(colors: [.white.opacity(0.97), light, deep.opacity(0.5), Palette.chrome]),
                center: center, startRadius: radius * 0.75, endRadius: h * 0.92))
            if sky == 2 {
                // A moment of daylight on the edge of an otherwise dark planet.
                var stars = Path()
                var n = seed
                for _ in 0..<190 {
                    n = n &* 6364136223846793005 &+ 1
                    let x = CGFloat(n % 1019) / 1019, y = CGFloat((n >> 16) % 1021) / 1021
                    let d = h * (n % 9 == 0 ? 0.004 : 0.002)
                    stars.addEllipse(in: CGRect(x: w * x, y: h * y, width: d, height: d))
                }
                context.fill(stars, with: .color(.white.opacity(0.7)))
            }
            let disc = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
            let surface: [Color] = sky == 2 ? [.white, light, deep, Palette.chrome, .black] : [.white.opacity(0.94), .white.opacity(0.06)]
            context.fill(Path(ellipseIn: disc), with: .linearGradient(
                Gradient(colors: surface), startPoint: CGPoint(x: center.x - radius * 0.4, y: disc.minY),
                endPoint: CGPoint(x: center.x + radius * 0.45, y: disc.maxY)))
            if sky == 2 {
                context.stroke(Path(ellipseIn: disc), with: .color(.white.opacity(0.65)), lineWidth: h * 0.002)
            }
            for layer in 0..<5 {
                let phase = Double((seed >> (layer * 3)) % 153) * 0.38
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: h))
                for i in 0...180 {
                    let x = Double(i) / 180
                    let wave = sin(x * 13 + phase) * 0.085 + cos(x * 27 - phase) * 0.034
                    let edge = sin(x * 69 + phase) * 0.012 + cos(x * 162 + phase) * 0.006
                    let horizon = sky == 2 ? 0.68 : 0.50
                    let y = horizon + Double(layer) * 0.085 + wave + edge
                    if sky == 0 {
                        // A stepped city silhouette rather than a mountain ridge.
                        let roof = y + sin(x * 329 + phase) * 0.06
                        ridge.addLine(to: CGPoint(x: w * x, y: h * roof))
                        ridge.addLine(to: CGPoint(x: w * (x + 1.0 / 180), y: h * roof))
                    } else {
                        ridge.addLine(to: CGPoint(x: w * x, y: h * y))
                    }
                }
                ridge.addLine(to: CGPoint(x: w, y: h))
                ridge.closeSubpath()
                context.fill(ridge, with: .color(.black.opacity(0.23 + Double(layer) * 0.12)))
            }
        }
        .background(Palette.surface)
    }
}

struct TVTitleHeading: View {
    let title: Title
    var body: some View {
        Text(title.name)
            .font(.system(size: 84, weight: .bold))
            .tracking(-1.8)
            .lineLimit(2).minimumScaleFactor(0.62)
            .shadow(color: .black.opacity(0.4), radius: 14, y: 4)
            .accessibilityAddTraits(.isHeader)
    }
}

struct TVResumeShelf: View {
    let entries: [WatchEntry]
    let listed: [Title]
    let width: CGFloat
    let inset: CGFloat
    let sides: (leading: CGFloat, trailing: CGFloat)
    let play: (WatchEntry) -> Void
    let remove: (WatchEntry) -> (@MainActor () -> Void)?

    @Environment(AppModel.self) private var app
    @Environment(\.pushRoute) private var pushRoute
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: MediaKey?
    @State private var last: MediaKey?
    @State private var settled: MediaKey?
    @State private var launched: MediaKey?

    var body: some View {
        if let entry = TVWatchSelection.entry(in: entries, keeping: settled) {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                hero(entry)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    SectionHeader(HomeRowTitles.continueWatching(app.currentProfile, profiles: app.profiles.count)) {
                        pushRoute(.continueWatching)
                    }
                    .padding(.horizontal, inset)
                    cards
                }
            }
            .defaultFocus($focused, TVWatchSelection.entry(in: entries, keeping: last)?.title.key, priority: .userInitiated)
            .onChange(of: focused) { old, key in
                if let key { last = key }
                else if let old { settled = old } // Up to the buttons before the delay elapsed.
            }
            .task(id: focused) {
                guard let key = focused else { return }
                // Passing over several cards mustn't start a full-screen image load for each.
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                settled = key
            }
        }
    }

    private var cards: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Spacing.xxxl) {
                    ForEach(entries, id: \.title.key) { item in
                        ResumeCardButton(item, play: { start(item) }, details: { pushRoute(.title(item.title)) },
                                         remove: remove(item)) {
                            card(item)
                        }
                        .focused($focused, equals: item.title.key)
                        .remoteFocusable("resume:\(item.title.key)", label: item.title.name, kind: .poster,
                                         image: app.imageURL(item.title.poster, width: 185)) { start(item) }
                        .accessibilityIdentifier("resume:\(item.title.key)")
                        .accessibilityLabel(Text(item.title.name))
                        .accessibilityValue(Text(item.label))
                        .accessibilityHint(item.next == nil ? "Resumes playback" : "Plays the next episode")
                        .id(item.title.key)
                    }
                }
                .padding(.horizontal, inset)
                .padding(.vertical, Spacing.xl)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .focusSection()
            .onAppear {
                if let key = TVWatchSelection.entry(in: entries, keeping: last)?.title.key {
                    scroll.scrollTo(key)
                }
            }
            .onChange(of: app.activePlayer != nil) { _, playing in
                guard !playing, let launched else { return }
                self.launched = nil
                let key = TVWatchSelection.entry(in: entries, keeping: launched)?.title.key
                if let key {
                    scroll.scrollTo(key)
                    focused = key
                    settled = key
                }
            }
        }
    }

    private func start(_ entry: WatchEntry) {
        launched = entry.title.key
        play(entry)
    }

    private func card(_ item: WatchEntry) -> some View {
        let count: CGFloat = entries.count <= 3 ? 3 : 4
        let w = max(1, (width - 2 * inset - (count - 1) * Spacing.xxxl) / count)
        let ring = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let active = focused == item.title.key
        return TVBackdrop(title: item.title, width: w)
            .frame(width: w, height: w * 0.56)
            .overlay(LinearGradient(colors: [.clear, .black.opacity(0.94)], startPoint: UnitPoint(x: 0.5, y: 0.24), endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text(item.title.name).font(.headline.bold()).lineLimit(1).minimumScaleFactor(0.75)
                    Text(item.label).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.84)).lineLimit(1)
                    ProgressStrip(fraction: item.progress.fraction ?? 0)
                        .clipShape(Capsule()).scaleEffect(x: 1, y: 2).padding(.top, Spacing.m)
                        .opacity(item.next == nil && item.progress.fraction != nil ? 1 : 0)
                }
                .padding(Spacing.xl)
            }
            .clipShape(ring)
            .overlay(ring.strokeBorder(.white.opacity(active ? 1 : 0.14), lineWidth: active ? 5 : 1))
            .animation(Motion.focus(reduceMotion), value: active)
            .accessibilityElement(children: .combine)
    }

    private func hero(_ entry: WatchEntry) -> some View {
        let title = entry.title
        let full = width + sides.leading + sides.trailing
        let height = min(620, width * 0.36)
        let onList = listed.contains { $0.key == title.key }
        return ZStack(alignment: .bottomLeading) {
            TVBackdrop(title: title, width: full)
                .id(title.key)
                .transition(.opacity)
                .animation(Motion.appear, value: title.key)
                .frame(width: full, height: height)
                .overlay(LinearGradient(colors: [Palette.background.opacity(0.9), .clear],
                                        startPoint: .leading, endPoint: UnitPoint(x: 0.8, y: 0.5)))
                .overlay(LinearGradient(colors: [.clear, Palette.background],
                                        startPoint: UnitPoint(x: 0.5, y: 0.63), endPoint: .bottom))
                .clipped()
                .offset(x: -sides.leading)
                .frame(width: width, alignment: .leading)
            VStack(alignment: .leading, spacing: Spacing.xl) {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    Text([title.year.map(String.init), entry.label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "   ·   "))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.84))
                    TVTitleHeading(title: title)
                    if !title.overview.isEmpty {
                        Text(title.overview).font(.callout).lineLimit(2).foregroundStyle(.white.opacity(0.84))
                    }
                }
                .frame(maxWidth: width * 0.55, alignment: .leading)
                .id(title.key)
                .transition(.opacity)
                .animation(Motion.appear, value: title.key)
                HStack(spacing: Spacing.xl) {
                    Button { start(entry) } label: {
                        Label(entry.next == nil ? "Resume" : "Play Next Episode", systemImage: "play.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(fullWidth: false))
                    .accessibilityIdentifier("heroPlay")
                    Button { pushRoute(.title(title)) } label: { Label("More Info", systemImage: "info.circle") }
                        .buttonStyle(SecondaryButtonStyle(fullWidth: false))
                        .accessibilityIdentifier("heroInfo")
                    Button {
                        Task {
                            do { try await app.setOnMyList(title, !onList) }
                            catch { app.report(error, title: "Couldn't update My List", context: .general) }
                        }
                    } label: {
                        Label("My List", systemImage: onList ? "checkmark" : "plus")
                    }
                    .accessibilityValue(onList ? "On My List" : "Not on My List")
                    .buttonStyle(SecondaryButtonStyle(fullWidth: false))
                }
                .padding(.top, Spacing.s)
            }
            .padding(.horizontal, inset)
            .padding(.bottom, Spacing.l)
        }
        .focusSection()
    }
}
#endif
