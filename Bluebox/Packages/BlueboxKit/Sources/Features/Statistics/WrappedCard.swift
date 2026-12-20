import DesignSystem
import Domain
import SwiftUI

/// A Wrapped story to show: which year.
struct WrappedRequest: Identifiable, Equatable {
    let year: Int
    var id: Int { year }
}

extension View {
    /// Plays the requested year's story: full screen on iPhone and iPad, a
    /// large sheet on the Mac. Nothing on Apple TV.
    func wrappedStory(_ request: Binding<WrappedRequest?>) -> some View {
        modifier(WrappedPresenter(request: request))
    }
}

private struct WrappedPresenter: ViewModifier {
    @Binding var request: WrappedRequest?
    #if os(macOS)
    @State private var available = CGSize(width: 620, height: 700)
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        content.fullScreenCover(item: $request) { r in
            WrappedStoryHost(year: r.year) { request = nil }
        }
        #elseif os(macOS)
        let sheet = WrappedStoryLayout.sheet(in: available)
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if size.width > 0, size.height > 0 { available = size }
            }
            .sheet(item: $request) { r in
                // Keep the same size while loading the posters, playing and sharing.
                WrappedStoryHost(year: r.year) { request = nil }
                    .frame(width: sheet.width, height: sheet.height)
                    .presentationSizing(.fitted)
            }
        #else
        content
        #endif
    }
}

#if !os(tvOS)
/// My Bluebox's lead card in December and January: the year's Wrapped,
/// ready to play, in place of the Year in Bluebox card. A tilted wall of
/// the year's real posters drifting slowly, fading into the top show's
/// colour, with the year across it in Wrapped's type.
struct WrappedCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isTabVisible) private var isTabVisible
    @Environment(\.scenePhase) private var scenePhase
    let data: WrappedStoryData
    /// The story is playing over it: the wall holds still underneath.
    var storyOpen = false
    var play: () -> Void
    @State private var showsHow = false
    @State private var palette: PosterPalette?
    @State private var onScreen = true

    var body: some View {
        let f = data.wrapped.figures
        let deep = palette?.deepColor ?? Palette.brandDeep
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .top) {
                Text("Ready now").font(.caption.weight(.heavy)).kerning(1.2).textCase(.uppercase)
                    .foregroundStyle(Palette.brandBright)
                Spacer()
                Menu {
                    Button("How This Is Worked Out", systemImage: "info.circle") { showsHow = true }
                    Button("Don't Show Wrapped", systemImage: "eye.slash") { app.featureSwitches.wrapped = false }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.bold)).frame(width: 32, height: 32)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .accessibilityLabel("More")
            }
            Spacer(minLength: Spacing.xxl)
            Text(verbatim: String(data.wrapped.year))
                .font(.wrapped(104)).wrappedLean().lineLimit(1)
                .shadow(color: .black.opacity(0.5), radius: 16)
                .accessibilityHidden(true)
            Text("Your \(String(data.wrapped.year)) Wrapped")
                .font(.title2.weight(.black)).lineLimit(2).minimumScaleFactor(0.7)
            Text("\(StatFormat.hours(f.seconds)), your top shows and more, in \(WrappedSlide.slides(for: data.wrapped).count) slides.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.75))
            Button(action: play) {
                Label("Play", systemImage: "play.fill").font(.headline.weight(.bold)).foregroundStyle(.black)
                    .padding(.horizontal, Spacing.xl).padding(.vertical, Spacing.m)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, Spacing.s)
        }
        .padding(Spacing.xl)
        .frame(maxWidth: .infinity, minHeight: 340, alignment: .leading)
        .background {
            ZStack {
                Palette.surface
                PosterWall(ids: wallIDs, posters: data.posters)
                LinearGradient(stops: [.init(color: deep.opacity(0.2), location: 0), .init(color: deep.opacity(0.75), location: 0.45),
                                       .init(color: .black.opacity(0.92), location: 1)],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        }
        // The wall drifts only while it can be seen: not in a hidden tab (Mac and
        // iPad keep them alive), in the background, under the story, or scrolled away.
        .environment(\.wrappedStill, reduceMotion || !isTabVisible || scenePhase != .active || storyOpen || !onScreen)
        .onScrollVisibilityChange(threshold: 0.05) { onScreen = $0 }
        .task(id: data.wrapped.year) { await readColours() }
        .sheet(isPresented: $showsHow) { WrappedHowSheet() }
        .accessibilityElement(children: .contain)
    }

    /// The year's shows and films, the top ones first.
    private var wallIDs: [String] {
        let f = data.wrapped.figures
        return (f.topShows + f.topFilms).map(\.id).filter { data.posters[$0] != nil }
    }

    /// The top show's colours, from its poster.
    private func readColours() async {
        let f = data.wrapped.figures
        guard let id = (f.topShow ?? f.topFilm)?.id, let url = app.imageURL(data.posters[id], width: 120),
              let image = try? await ImagePipeline.shared.image(for: url, maxPixelWidth: 120) else { return }
        let read = PosterPalette.of(image)
        withAnimation(Motion.appear) { palette = read }
    }
}

/// Rows of posters, tilted, drifting slowly sideways, the rows in turn.
/// Still under Reduce Motion.
private struct PosterWall: View {
    @Environment(AppModel.self) private var app
    @Environment(\.wrappedStill) private var still
    let ids: [String]
    let posters: [String: Artwork]

    private let width: CGFloat = 74

    var body: some View {
        if ids.isEmpty {
            EmptyView()
        } else {
            // The posters' links are worked out once here, not on every frame.
            let urls = ids.map { app.imageURL(posters[$0], width: width) }
            GeometryReader { geo in
                let step = (width + 8) * CGFloat(ids.count)
                // Enough posters to cover the tilted card wherever a row has drifted
                // to (a round more than the width), and never more than before.
                let across = geo.size.width + geo.size.height * 0.3
                let count = min(max(ids.count * 3, 18), ids.count + Int((across / (width + 8)).rounded(.up)) + 1)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { timeline in
                    let t = still ? 0 : timeline.date.timeIntervalSinceReferenceDate
                    VStack(spacing: 8) {
                        ForEach(0..<4, id: \.self) { row in
                            // Each frame only moves the rows; the posters in them aren't rebuilt.
                            PosterWallRow(urls: urls, start: row * 2, count: count, width: width)
                                .equatable()
                                // Moving by a whole round of posters looks the same, so it loops without a
                                // jump. Both directions stay within half a round of the middle, so the
                                // posters above cover the card wherever the row is.
                                .offset(x: drift(t, step: step, leftward: !row.isMultiple(of: 2)))
                        }
                    }
                    .rotationEffect(.degrees(-14))
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .opacity(0.9)
            .accessibilityHidden(true)
        }
    }

    /// 8 points a second, right or left, from half a round one side of the middle to half the other.
    private func drift(_ t: TimeInterval, step: CGFloat, leftward: Bool) -> CGFloat {
        let moved = CGFloat((t * 8).truncatingRemainder(dividingBy: Double(step)))
        return leftward ? step / 2 - moved : moved - step / 2
    }
}

/// One row of the wall, drawn once and then only moved.
private struct PosterWallRow: View, Equatable {
    let urls: [URL?]
    let start: Int
    let count: Int
    let width: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { i in
                ArtworkView(url: urls[(i + start) % urls.count], fallbackTitle: "", kind: .poster,
                            pixelWidth: Int(width * 2), showsFallbackTitle: false)
                    .frame(width: width, height: width * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            }
        }
    }
}

/// The rest of the year: last year's story, a button away under the card.
struct WrappedPastButton: View {
    let year: Int
    var play: () -> Void
    var body: some View {
        Button(action: play) {
            Label("Play Your \(String(year)) Wrapped", systemImage: "play.circle.fill")
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, Spacing.l).padding(.vertical, Spacing.s)
                .background(Palette.brand, in: Capsule())
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }
}

/// Home's banner, once per profile per year, until it's opened or closed.
struct WrappedHomeBanner: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var story: WrappedStoryData?
    @State private var palette: PosterPalette?

    var body: some View {
        let _ = app.wrappedRevision  // closing it hides it at once
        if app.featureSwitches.statistics, let year = app.wrappedBannerYear() {
            HStack(spacing: Spacing.m) {
                if let story, !story.wrapped.figures.topShows.isEmpty {
                    BannerFan(data: story)
                        .transition(Motion.pop(reduceMotion))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your \(String(year)) Wrapped is here").font(.headline.weight(.heavy))
                    Text("Your year of watching, in a few slides.").font(.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: Spacing.s)
                Button {
                    app.dismissWrappedBanner(year: year)
                    app.wrappedRequest = WrappedRequest(year: year)
                } label: {
                    Text("Play").font(.subheadline.weight(.bold)).foregroundStyle(.black)
                        .padding(.horizontal, Spacing.l).padding(.vertical, Spacing.s)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                Button {
                    withAnimation(Motion.standard(reduceMotion)) { app.dismissWrappedBanner(year: year) }
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Palette.textSecondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(Spacing.l)
            .background {
                RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                    .fill(LinearGradient(colors: [(palette?.deepColor ?? Palette.brandDeep).opacity(0.95), Palette.surface],
                                         startPoint: .leading, endPoint: .trailing))
            }
            .transition(Motion.pop(reduceMotion))
            // Low priority: the banner's posters can wait for Home's own rows at launch.
            .task(id: year, priority: .utility) { await load(year) }
        }
    }

    /// The year's posters for the fan, and the top show's colours.
    private func load(_ year: Int) async {
        guard story == nil, let loaded = await app.wrappedStory(year: year) else { return }
        let f = loaded.wrapped.figures
        if let id = (f.topShow ?? f.topFilm)?.id, let url = app.imageURL(loaded.posters[id], width: 120),
           let image = try? await ImagePipeline.shared.image(for: url, maxPixelWidth: 120) {
            palette = PosterPalette.of(image)
        }
        withAnimation(Motion.appear) { story = loaded }
    }
}

/// Three of the year's posters fanned out.
private struct BannerFan: View {
    @Environment(AppModel.self) private var app
    let data: WrappedStoryData

    var body: some View {
        let shows = Array(data.wrapped.figures.topShows.prefix(3))
        ZStack {
            ForEach(Array(shows.enumerated().reversed()), id: \.element.id) { i, show in
                ArtworkView(url: app.imageURL(data.posters[show.id], width: 80), fallbackTitle: show.name, kind: .poster, pixelWidth: 160,
                            showsFallbackTitle: false)
                    .frame(width: 38, height: 57)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .rotationEffect(.degrees(Double(i - 1) * 10), anchor: .bottom)
                    .offset(x: CGFloat(i - 1) * 16, y: i == 1 ? -4 : 0)
                    .shadow(color: .black.opacity(0.5), radius: 6)
            }
        }
        .frame(width: 76, height: 64)
        .accessibilityHidden(true)
    }
}
#endif
