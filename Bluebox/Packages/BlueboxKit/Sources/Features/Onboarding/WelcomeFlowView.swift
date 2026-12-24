import DesignSystem
import Domain
import SwiftUI

/// The welcome flow (design/mockups-onboarding-2026-12-11.html): over the
/// whole window on the same navy glow as Who's Watching, one step at a time,
/// every step skippable and Skip Setup in the corner. What's skipped stays on
/// Finish Setting Up (SetupChecklistViews.swift).
struct WelcomeFlowView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettingsPage) private var openSettingsPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onFinish: () -> Void

    @State private var returning: Bool
    @State private var index: Int
    /// - Parameter start: the step to open on (snapshots and `-welcome-step`).
    init(start: SetupFlow.Step = .welcome, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        let returning = start == .returning
        _returning = State(initialValue: returning)
        _index = State(initialValue: SetupFlow.steps(returning: returning).firstIndex(of: start) ?? 0)
    }
    @State private var forward = true
    @State private var appeared = false
    /// The profile step's answers, saved by its Continue.
    @State private var name = ""
    @State private var avatar = 0

    private var steps: [SetupFlow.Step] { SetupFlow.steps(returning: returning) }
    private var step: SetupFlow.Step { steps[min(index, steps.count - 1)] }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                fittedStep
                    .id(step)
                    .transition(reduceMotion ? .opacity : .push(from: forward ? .trailing : .leading))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .background {
            ZStack {
                Palette.background
                RadialGradient(colors: [Palette.brandDeep.opacity(0.55), .clear], center: .init(x: 0.5, y: 0.3),
                               startRadius: 0, endRadius: 560)
            }
            .ignoresSafeArea()
        }
        .foregroundStyle(.white)
        .opacity(appeared ? 1 : 0)
        .onAppear { withAnimation(Motion.standard(reduceMotion)) { appeared = true } }
        #if os(tvOS)
        .onChange(of: app.account.openRequest) { _, req in
            if req != nil { finish() }
        }
        #endif
        // A container, so the buttons keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("welcomeFlow")
    }

    @ViewBuilder private var fittedStep: some View {
        #if os(iOS)
        if step == .taste {
            content(step)
        } else {
            GeometryReader { bounds in
                ScrollView {
                    content(step)
                        .frame(maxWidth: .infinity, minHeight: bounds.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        #else
        content(step)
        #endif
    }

    private var topBar: some View {
        HStack {
            BlueboxWordmark(size: 22)
            Spacer()
            if step != .welcome && step != .done {
                Button("Skip Setup", action: finish)
                    .buttonStyle(TextActionStyle())
                    .accessibilityIdentifier("welcome.skip")
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.m)
        .frame(minHeight: 44)
    }

    @ViewBuilder private func content(_ step: SetupFlow.Step) -> some View {
        switch step {
        case .welcome: welcome
        case .returning: page(kicker: "Bring Your Library", title: "Already Use Bluebox?") { ReturningStep() }
        case .profile: page(kicker: "Step · You", title: "Who's Watching?") { ProfileStep(name: $name, choice: $avatar, submit: saveProfile) }
        case .sources: page(kicker: "Step · Where Video Comes From", title: "Ready to Play") {
            SourcesStep()
                #if os(tvOS)
                // Settings is a tab behind the welcome screen on Apple TV.
                .environment(\.openSettingsPage, OpenSettingsPageAction { route in
                    finish()
                    if let route { openSettingsPage(route: route) }
                })
                #endif
        }
        case .taste:
            VStack(spacing: Spacing.s) {
                TasteStep(next: next).padding(.top, Spacing.m)
                dots.padding(.bottom, Spacing.l)
            }
        case .notifications: notifications
        case .done: done
        }
    }

    /// A step: its kicker and title, what it asks, then Continue and the dots.
    private func page<C: View>(kicker: LocalizedStringKey, title: LocalizedStringKey, @ViewBuilder _ body: () -> C) -> some View {
        VStack(spacing: Spacing.l) {
            Spacer(minLength: Spacing.m)
            heading(kicker: kicker, title: title)
            body()
            Spacer(minLength: Spacing.m)
            Button("Continue") { if step == .profile { saveProfile() } else { next() } }
                .buttonStyle(PrimaryButtonStyle())
                .frame(maxWidth: 280)
                .accessibilityIdentifier("welcome.continue")
            dots
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, Spacing.l)
        .frame(maxWidth: 640)
    }

    private func heading(kicker: LocalizedStringKey, title: LocalizedStringKey) -> some View {
        VStack(spacing: Spacing.xs) {
            Text(kicker)
                .font(.caption.weight(.bold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(Palette.textTertiary)
            Text(title)
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var welcome: some View {
        VStack(spacing: Spacing.l) {
            Spacer()
            Text("Welcome to Bluebox")
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text("Films and shows from your add-ons, your own files and your media servers, in one place.")
                .font(.body)
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Spacer()
            VStack(spacing: Spacing.s) {
                #if os(tvOS)
                Button("Set Up from iPhone") { begin(returning: true) }
                    .buttonStyle(PrimaryButtonStyle(fullWidth: true))
                    .accessibilityIdentifier("welcome.returning")
                Button("Set Up on This TV") { begin(returning: false) }
                    .buttonStyle(SecondaryButtonStyle(fullWidth: true))
                    .accessibilityIdentifier("welcome.new")
                #else
                Button("I'm New to Bluebox") { begin(returning: false) }
                    .buttonStyle(PrimaryButtonStyle(fullWidth: true))
                    .accessibilityIdentifier("welcome.new")
                Button("I Already Use Bluebox") { begin(returning: true) }
                    .buttonStyle(SecondaryButtonStyle(fullWidth: true))
                    .accessibilityIdentifier("welcome.returning")
                #endif
                Button("Skip Setup", action: finish)
                    .buttonStyle(TextActionStyle())
                    .accessibilityIdentifier("welcome.skip")
            }
            .frame(maxWidth: 300)
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, Spacing.xl)
    }

    private var notifications: some View {
        VStack(spacing: Spacing.l) {
            Spacer()
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Palette.brandBright)
                .frame(width: 72, height: 72)
                .background(Palette.wash, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityHidden(true)
            heading(kicker: "Step · Alerts", title: "New Episodes, When They Land")
            Text("A notification when a show on My List has a new episode, a download finishes or a film you're waiting for comes out. Nothing else.")
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Spacer()
            Button("Turn On Notifications") {
                // The system asks only now, after the why: a Not Now here can be asked again.
                Task { _ = await EpisodeNotifications.requestPermission(); next() }
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(maxWidth: 280)
            .accessibilityIdentifier("welcome.notifications")
            Button("Not Now", action: next)
                .buttonStyle(TextActionStyle())
            dots
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, Spacing.l)
    }

    private var done: some View {
        VStack(spacing: Spacing.l) {
            Spacer()
            Text("You're Set")
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text("You can finish setup later in Settings.")
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Spacer()
            Button("Start Watching", action: finish)
                .buttonStyle(PrimaryButtonStyle())
                .frame(maxWidth: 280)
                .accessibilityIdentifier("welcome.finish")
            dots
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, Spacing.l)
    }

    /// Where you are among the steps after the welcome.
    private var dots: some View {
        let shown = Array(steps.dropFirst())
        let at = shown.firstIndex(of: step) ?? 0
        return HStack(spacing: 5) {
            ForEach(shown.indices, id: \.self) { i in
                Capsule()
                    .fill(i == at ? Color.white : Color.white.opacity(0.25))
                    .frame(width: i == at ? 18 : 6, height: 6)
            }
        }
        .animation(Motion.standard(reduceMotion), value: at)
        .accessibilityElement()
        .accessibilityLabel(Text("Step \(at + 1) of \(shown.count)"))
    }

    /// An empty name keeps "Me"; the avatar is saved either way.
    private func saveProfile() {
        var p = app.currentProfile
        let typed = name.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { p.name = typed }
        p.symbol = ProfileStep.avatars[avatar].symbol
        p.color = ProfileStep.avatars[avatar].color
        p.updatedAt = .now
        app.updateProfile(p)
        next()
    }

    private func begin(returning: Bool) {
        self.returning = returning
        next()
    }

    private func next() {
        guard index < steps.count - 1 else { return finish() }
        forward = true
        withAnimation(Motion.standard(reduceMotion)) { index += 1 }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: SetupFlow.doneKey)
        onFinish()
    }
}

// MARK: - Steps

/// I Already Use Bluebox: the account's server (the link from another
/// device's Account & Sync) or Trakt, both in Settings › Account & Sync. The
/// tiles tick once they're connected. Apple TV: the iPhone sends it all.
private struct ReturningStep: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettingsPage) private var openSettingsPage

    var body: some View {
        #if os(tvOS)
        KeyHandoffReceiveCard()
            .frame(maxWidth: 900)
        #else
        SetupTiles {
            SetupTile(symbol: "arrow.triangle.2.circlepath", title: "Connect to My Server",
                      detail: "Scan or paste the link from Settings › Account & Sync on your other device",
                      done: app.account.isSignedIn) { openSettingsPage(.account) }
            SetupTile(symbol: "checkmark.seal", title: "Sign In to Trakt",
                      detail: "Your history, ratings and watchlist", done: app.trakt.isConnected) { openSettingsPage(.account) }
        }
        #endif
    }
}

/// Your name and avatar, on the profile Bluebox starts with ("Me").
private struct ProfileStep: View {
    @Environment(AppModel.self) private var app
    @Binding var name: String
    @Binding var choice: Int
    let submit: () -> Void

    /// Six avatars from the gallery, each in its own colour.
    static let avatars: [(symbol: String, color: Int)] = [
        ("star.fill", 0), ("heart.fill", 12), ("leaf.fill", 9), ("sun.max.fill", 10), ("moon.fill", 14), ("flame.fill", 11),
    ]

    var body: some View {
        VStack(spacing: Spacing.l) {
            TextField("Your Name", text: $name)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(.horizontal, Spacing.m)
                .frame(height: 48)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge))
                .frame(maxWidth: 320)
                .submitLabel(.continue)
                .onSubmit(submit)
                .accessibilityIdentifier("welcome.name")
            HStack(spacing: Spacing.s) {
                ForEach(Self.avatars.indices, id: \.self) { i in
                    let a = Self.avatars[i]
                    Button { choice = i } label: {
                        ProfileBadge(symbol: a.symbol, color: a.color, size: 52)
                            .overlay(RoundedRectangle(cornerRadius: 52 * 0.2, style: .continuous)
                                .strokeBorder(.white, lineWidth: choice == i ? 3 : 0))
                            .padding(3)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(Text("Avatar \(i + 1)"))
                    .accessibilityAddTraits(choice == i ? .isSelected : [])
                }
            }
            Text("Add family later from Who's Watching.")
                .font(.footnote)
                .foregroundStyle(Palette.textTertiary)
        }
        .onAppear {
            let p = app.currentProfile
            if name.isEmpty, p.name != "Me" { name = p.name }
            choice = Self.avatars.firstIndex { $0.symbol == p.symbol } ?? choice
        }
    }
}

/// Where video comes from: torrents already on, the rest a tap each, opening
/// the same Settings page as always and ticked when they come back set up.
private struct SourcesStep: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettingsPage) private var openSettingsPage
    @State private var hasServer = false

    var body: some View {
        SetupTiles {
            SetupTile(symbol: "arrow.down.circle", title: "Torrents", detail: "Torrentio and StremThru, already on", done: true) { openSettingsPage(.torrents) }
            SetupTile(symbol: "film.stack", title: "Full Catalogue", detail: "A free TMDB token",
                      done: app.catalogMode == .live) { openSettingsPage(.catalog) }
            SetupTile(symbol: "bolt.fill", title: "Debrid", detail: "Faster, cached streams",
                      done: !app.debridKey.isEmpty) { openSettingsPage(.torrents) }
            SetupTile(symbol: "server.rack", title: "Media Server", detail: "Plex, Jellyfin, Emby",
                      done: hasServer) { openSettingsPage(.sources) }
            #if os(macOS)
            SetupTile(symbol: "folder", title: "A Folder", detail: "Videos on this Mac", done: false) { openSettingsPage(.sources) }
            #endif
        }
        .task(id: app.sourcesRevision) { hasServer = !(await app.mediaServers()).isEmpty }
    }
}

/// A few titles you like, from the catalogue's popular lists; chips narrow
/// it to films, shows or a genre. Saved as likes for Top Picks.
struct TasteStep: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let next: () -> Void
    @State private var filter: Filter = .all
    @State private var genres: [Genre] = []
    @State private var titles: [Title] = []
    @State private var picked: [MediaKey] = []

    enum Filter: Hashable { case all, movies, shows, genre(Genre) }

    /// The genres offered as chips, when the catalogue has them.
    private static let wanted = ["Action", "Comedy", "Drama", "Science Fiction", "Animation", "Thriller", "Documentary"]

    var body: some View {
        VStack(spacing: Spacing.m) {
            VStack(spacing: Spacing.xs) {
                Text("Step · Your Taste")
                    .font(.caption.weight(.bold)).textCase(.uppercase).tracking(1.2)
                    .foregroundStyle(Palette.textTertiary)
                Text("Pick a Few You Like")
                    .font(.title.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.s) {
                    CategoryChip("All", selected: filter == .all) { filter = .all }
                    CategoryChip("Films", selected: filter == .movies) { filter = .movies }
                    CategoryChip("Shows", selected: filter == .shows) { filter = .shows }
                    ForEach(genres) { g in
                        CategoryChip(g.name == "Science Fiction" ? "Sci-Fi" : g.name, selected: filter == .genre(g)) { filter = .genre(g) }
                    }
                }
                .padding(.horizontal, Spacing.xl)
            }
            .scrollClipDisabled()
            GeometryReader { geo in
                let columns = max(3, Int(geo.size.width / 132))
                let width = (geo.size.width - CGFloat(columns - 1) * Spacing.s - Spacing.xl * 2) / CGFloat(columns)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: Spacing.s), count: columns),
                              spacing: Spacing.s) {
                        ForEach(titles, id: \.key) { t in poster(t, width: width) }
                    }
                    .padding(.horizontal, Spacing.xl)
                    .padding(.vertical, Spacing.xs)
                }
            }
            Button {
                app.saveTastePicks(picked)
                next()
            } label: {
                if picked.isEmpty { Text("Continue") } else { Text("Continue · \(picked.count) Picked") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(maxWidth: 280)
            .accessibilityIdentifier("welcome.continue")
        }
        .frame(maxWidth: 900)
        .padding(.bottom, Spacing.l)
        .task { await loadGenres() }
        .task(id: filter) { await load() }
    }

    private func poster(_ t: Title, width: CGFloat) -> some View {
        let on = picked.contains(t.key)
        return Button {
            withAnimation(Motion.standard(reduceMotion)) {
                if on { picked.removeAll { $0 == t.key } } else { picked.append(t.key) }
            }
        } label: {
            PosterCard(title: t.name, url: app.imageURL(t.poster, width: width), width: width)
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Palette.brand, lineWidth: on ? 3 : 0))
                .overlay(alignment: .topTrailing) {
                    if on {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Palette.brand)
                            .padding(6)
                            .transition(.opacity)
                    }
                }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(Text(verbatim: t.name))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("taste.poster")
    }

    private func loadGenres() async {
        let all = (try? await app.metadata.genres()) ?? []
        genres = Self.wanted.compactMap { name in all.first { $0.name == name } }
    }

    private func load() async {
        let m = app.metadata
        var out: [Title] = []
        switch filter {
        case .all:
            // Both asked at once, not one after the other.
            async let moviesPage = try? m.list(.popularMovies, page: 1)
            async let showsPage = try? m.list(.popularSeries, page: 1)
            let movies = await moviesPage?.items ?? []
            let shows = await showsPage?.items ?? []
            // Alternate, so both kinds are on the first screen.
            for i in 0..<max(movies.count, shows.count) {
                if i < movies.count { out.append(movies[i]) }
                if i < shows.count { out.append(shows[i]) }
            }
        case .movies: out = (try? await m.list(.popularMovies, page: 1).items) ?? []
        case .shows: out = (try? await m.list(.popularSeries, page: 1).items) ?? []
        case .genre(let g):
            async let films = try? m.discover(genre: g, kind: .movie, page: 1)
            async let series = try? m.discover(genre: g, kind: .series, page: 1)
            out = (await films?.items ?? []) + (await series?.items ?? [])
        }
        var seen = Set<MediaKey>()
        // The catalogue is already limited to what this profile may see (CachedMetadataProvider).
        // Titles without a poster stay: the card draws the name instead.
        let unique = out.filter { seen.insert($0.key).inserted }
        // A chip's titles fade in over the last ones rather than cutting.
        withAnimation(Motion.standard(reduceMotion)) { titles = unique }
    }
}

// MARK: - Tiles

/// Two columns of setup tiles (one on iPhone).
private struct SetupTiles<Content: View>: View {
    @ViewBuilder let content: Content
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        let columns: Int = {
            #if os(iOS)
            return sizeClass == .compact ? 1 : 2
            #else
            return 2
            #endif
        }()
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.s), count: columns), spacing: Spacing.s) {
            content
        }
        .frame(maxWidth: 560)
    }
}

/// One thing to set up: tapping it opens its page; done, it has a blue edge and a tick.
struct SetupTile: View {
    let symbol: String
    let title: String
    let detail: String
    let done: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Spacing.m) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Palette.brandBright)
                    .frame(width: 34, height: 34)
                    .background(Palette.wash, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(ui: title).font(.subheadline.weight(.semibold))
                        if done { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Palette.brandBright) }
                    }
                    Text(ui: detail).font(.caption).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(done ? Palette.brand : Palette.edge, lineWidth: done ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? Text("Set up") : Text(""))
    }
}
