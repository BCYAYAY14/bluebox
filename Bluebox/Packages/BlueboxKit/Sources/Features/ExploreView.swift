import DesignSystem
import Domain
import Metadata
import SwiftUI

// Explore (design/mockups-explore-2026-12-11.html): what Search shows before
// you type (question 1 A). Discover's chips over moods and an endless feed of
// mixed rows; any filter swaps the rows for a grid of matches. Picks carry an
// ⓘ saying why they're there (question 6 B). The rules are in ExploreFeed,
// Moods and Recommendations; this loads and draws them.

/// One loaded row of the feed.
struct ExploreRow: Identifiable, Equatable {
    let spec: ExploreRowSpec
    var titles: [Title]
    var id: String { spec.id }
    static func == (a: ExploreRow, b: ExploreRow) -> Bool { a.spec == b.spec && a.titles == b.titles }
}

@Observable
@MainActor
final class ExploreModel {
    private(set) var rows: [ExploreRow] = []
    private(set) var isLoadingMore = false
    private(set) var reachedEnd = false
    private(set) var failed = false
    private(set) var profile: TasteProfile?
    private(set) var genres: [Genre] = []
    /// Stored, not computed: every pick's ⓘ asks for it, and rebuilding the
    /// dictionary per card added up on a long feed.
    private(set) var genreNames: [Int: String] = [:]
    /// Discover's grid when a filter is on.
    let discover = PagedTitles()

    private var plan: [ExploreRowSpec] = []
    private var next = 0
    private var shown = Set<MediaKey>()
    private var genresUsed: [Int: Int] = [:]
    private var excluded = Set<MediaKey>()
    private var minimumRating: Double?
    private var loadedKey: String?
    private var generation = 0
    /// The last taste worked out, with the history it came from, so a scope
    /// or filter change doesn't read 40 title pages again.
    private var taste: (key: String, profile: TasteProfile)?

    /// What the view's task follows. It includes the library revision so a
    /// change is noticed, but `load` only starts the feed again when the
    /// history itself changed (`contentKey`), so a download or a sync that
    /// touches nothing you watched leaves the feed alone.
    static func key(_ app: AppModel, scope: TitleKind?) -> String {
        "\(baseKey(app, scope: scope))|\(app.libraryRevision)"
    }

    private static func baseKey(_ app: AppModel, scope: TitleKind?) -> String {
        "\(app.currentProfileID)|\(app.featureSwitches.tasteRows)|\(app.featureSwitches.minimumPickRating)|\(String(describing: scope))|\(app.contentFilterRevision)"
    }

    /// Where the feed is while it's built: the plan, how far along it is, and
    /// what it has already shown. Built aside and swapped in whole, so the
    /// feed on screen never blanks while the next one loads.
    private struct Progress {
        var plan: [ExploreRowSpec]
        var next = 0
        var shown = Set<MediaKey>()
        var genresUsed: [Int: Int] = [:]
        let excluded: Set<MediaKey>
        let minimumRating: Double?
        let profile: TasteProfile?
    }

    func load(_ app: AppModel, scope: TitleKind?, force: Bool = false) async {
        let now = Date()
        let store = app.store
        let personal = app.featureSwitches.tasteRows
        let history = HomeHistory(records: (try? await store.recent(limit: 400)) ?? [], ratings: app.ratingEntries(),
                                  tasteRows: personal, now: now)
        let hidden = app.hiddenKeys()
        // Home's history fingerprint, plus what's hidden: what the rows really depend on.
        var h = HomeHistory.FNV()
        for k in hidden.map(\.rawValue).sorted() { h.add(k) }
        let fingerprint = history.fingerprint(.all) + ":\(String(h.value, radix: 16))"
        let contentKey = Self.baseKey(app, scope: scope) + "|" + fingerprint
        if !force, contentKey == loadedKey, !rows.isEmpty { return }
        // A load the view has given up on mustn't cancel the one that replaced it.
        guard !Task.isCancelled else { return }
        generation += 1
        let gen = generation
        failed = false
        let listed = (try? await app.metadata.genres()) ?? GenreRowOrder.fallback
        var profile: TasteProfile?
        if history.allowsPersonalRows {
            // Taste is learnt a day at a time, so the day is part of what it came from.
            let tasteKey = fingerprint + "|\(Calendar.current.startOfDay(for: now).timeIntervalSince1970)"
            if let taste, taste.key == tasteKey {
                profile = taste.profile
            } else {
                let made = await Self.profile(app, history: history, hidden: hidden, now: now)
                taste = (tasteKey, made)
                profile = made
            }
        }
        guard gen == generation else { return }
        let names = Dictionary(listed.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var progress = Progress(
            plan: ExploreFeed.plan(profile: profile, genreNames: names, scope: scope,
                                   seed: DailySeed.make(profileID: app.currentProfileID, now: now)),
            excluded: history.discoveryExcluded.union(hidden),
            minimumRating: personal && app.featureSwitches.minimumPickRating > 0 ? app.featureSwitches.minimumPickRating : nil,
            profile: profile)
        let batch = await Self.nextRows(app, progress: &progress, hasRows: false)
        // Left half built: the feed on screen stays, and the next visit loads again.
        guard gen == generation, !Task.isCancelled else { return }
        // Swap the whole feed in at once.
        genres = listed
        genreNames = names
        self.profile = profile
        plan = progress.plan
        next = progress.next
        shown = progress.shown
        genresUsed = progress.genresUsed
        excluded = progress.excluded
        minimumRating = progress.minimumRating
        isLoadingMore = false
        rows = batch ?? []
        failed = batch == nil
        reachedEnd = progress.next >= progress.plan.count
        loadedKey = contentKey
    }

    /// Your taste: genres from every title in your history (one cache read),
    /// people and keywords from title pages already on this device.
    private static func profile(_ app: AppModel, history: HomeHistory, hidden: Set<MediaKey>, now: Date) async -> TasteProfile {
        var keys = history.watched.prefix(60).map(\.key)
        let watched = Set(keys)
        keys += history.ratings.keys.filter { !watched.contains($0) && ($0.isMovie || $0.isSeries) }.prefix(40)
        keys += hidden.filter { $0.isMovie || $0.isSeries }.prefix(40)
        let titles = (try? await app.store.titles(for: keys)) ?? [:]
        var traits: [MediaKey: TitleTraits] = titles.mapValues { TitleTraits(genres: $0.genreIDs) }
        if let cached = app.metadata as? CachedMetadataProvider {
            // Only titles that count for you, and only what's stored: nothing is asked for.
            // Read side by side: one at a time, 40 disk reads held up the first row.
            let counted = history.watched.prefix(40).filter { $0.base > 0 }.map(\.key)
            let read = await concurrentMap(counted, limit: 8) { key in
                await cached.storedDetail(for: key).map { TitleTraits($0) }
            }
            for (key, found) in zip(counted, read) {
                if let found { traits[key] = found }
            }
        }
        return TasteRules.profile(watched: history.watched, ratings: history.ratings, traits: traits,
                                  notInterested: hidden, now: now)
    }

    /// The next few rows, as the feed nears its end.
    func loadMore(_ app: AppModel) async {
        guard !isLoadingMore, !reachedEnd else { return }
        let gen = generation
        isLoadingMore = true
        defer { if gen == generation { isLoadingMore = false } }
        var progress = Progress(plan: plan, next: next, shown: shown, genresUsed: genresUsed,
                                excluded: excluded, minimumRating: minimumRating, profile: profile)
        let batch = await Self.nextRows(app, progress: &progress, hasRows: !rows.isEmpty)
        guard gen == generation else { return }
        next = progress.next
        shown = progress.shown
        genresUsed = progress.genresUsed
        guard let batch else { failed = true; return }
        rows += batch
        if next >= plan.count { reachedEnd = true }
    }

    /// Keeps going until a batch adds something (rows can all come back empty
    /// or repeated). Nil when every row of a feed with nothing yet failed.
    private static func nextRows(_ app: AppModel, progress p: inout Progress, hasRows: Bool) async -> [ExploreRow]? {
        while p.next < p.plan.count {
            let specs = Array(p.plan[p.next..<min(p.plan.count, p.next + ExploreFeed.batch)])
            p.next += specs.count
            let m = app.metadata, now = Date(), profile = p.profile
            let fetched: [[Title]?] = await concurrentMap(specs) { spec in
                try? await Self.titles(for: spec, metadata: m, profile: profile, now: now)
            }
            if fetched.allSatisfy({ $0 == nil }) && !hasRows { return nil }
            let excluded = p.excluded, minimumRating = p.minimumRating
            let candidate = zip(specs, fetched).compactMap { spec, titles -> ExploreRow? in
                guard let titles else { return nil }
                let personal = spec.reason != .none
                let kept = titles.filter { !excluded.contains($0.key) && (!personal || QualityBar.passes($0, minimum: minimumRating)) }
                return ExploreRow(spec: spec, titles: kept)
            }
            let added = RowVariety.unique(candidate, shown: &p.shown, genresUsed: &p.genresUsed, titles: \.titles, genre: { $0.spec.genre })
            if !added.isEmpty { return added }
        }
        return []
    }

    private static func titles(for spec: ExploreRowSpec, metadata m: any MetadataProvider, profile: TasteProfile?, now: Date) async throws -> [Title] {
        switch spec.source {
        case .list(let list):
            return try await m.list(list, page: 1).items
        case .trendingNearTaste:
            async let a = m.list(.trending, page: 1)
            async let b = m.list(.trending, page: 2)
            let all = try await a.items + ((try? await b.items) ?? [])
            return profile.map { ExploreFeed.nearTaste(all, profile: $0, now: now) } ?? all
        case .discover(let q):
            return try await m.discover(q, page: 1).items
        }
    }

    /// Discover's grid for the chips: films and shows asked side by side for All, taking turns.
    func discover(_ app: AppModel, filter: SearchFilter) async {
        let m = app.metadata
        let queries = filter.discoverKinds.map { filter.discoverQuery(kind: $0) }
        // Load, not reset: a filter change keeps the last grid, dimmed, until the new one arrives.
        await discover.load(String(describing: queries)) { page in
            let pages = await concurrentMap(queries) { q in try? await m.discover(q, page: page) }
            let got = pages.compactMap { $0 }
            if got.isEmpty, !queries.isEmpty { throw MetadataError.notFound }
            var items: [Title] = []
            for i in 0..<(got.map(\.items.count).max() ?? 0) {
                for p in got where i < p.items.count { items.append(p.items[i]) }
            }
            return Page(items: items, page: page, totalPages: got.map(\.totalPages).max() ?? page)
        }
    }

    func reason(for t: Title, in row: ExploreRow) -> String? {
        ExploreFeed.reason(for: t, in: row.spec, profile: profile, genreNames: genreNames)
    }
}

// MARK: - The page

/// Explore's content, for inside Search's scroll view: Discover's chips, then
/// moods and the feed, or the grid when a filter is on.
struct ExploreContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pushRoute) private var pushRoute
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isTabVisible) private var isTabVisible
    @Binding var filter: SearchFilter
    let width: CGFloat
    @State private var model = ExploreModel()
    @State private var showingRandomPicker = false

    private var scope: TitleKind? {
        switch filter.scope {
        case .films: .movie
        case .shows: .series
        case .all, .people: nil
        }
    }

    var body: some View {
        let inset = Spacing.pageInset(for: width)
        VStack(alignment: .leading, spacing: Spacing.l) {
            DiscoverChips(filter: $filter, genres: model.genres, inset: inset) {
                showingRandomPicker = true
            }
            if filter.discovers {
                discoverGrid(inset: inset)
            } else {
                MoodTiles(inset: inset) { pushRoute(.mood($0), zoomFrom: nil) }
                feed(inset: inset)
            }
        }
        .animation(Motion.standard(reduceMotion), value: model.failed)
        // A hidden tab (Mac and iPad keep them alive) waits, and catches up when shown.
        .task(id: isTabVisible ? ExploreModel.key(app, scope: scope) : "hidden") {
            guard isTabVisible else { return }
            await model.load(app, scope: scope)
        }
        .task(id: filter.discovers ? "\(filter.discoverQuery(kind: .movie).hashValue)|\(filter.scope)" : nil) {
            if filter.discovers { await model.discover(app, filter: filter) }
        }
        .sheet(isPresented: $showingRandomPicker) {
            RandomPickerView(initialSource: .explore) { title in
                pushRoute(.title(title), zoomFrom: nil)
            }
        }
    }

    @ViewBuilder private func discoverGrid(inset: CGFloat) -> some View {
        HStack {
            Text(ui: filter.discoverSummary(genreNames: model.genreNames))
                .font(.footnote).foregroundStyle(Palette.textSecondary).lineLimit(1)
            Spacer()
            Button("Clear") { clear() }.buttonStyle(.plain).font(.footnote.weight(.semibold)).foregroundStyle(Palette.brandBright)
        }
        .padding(.horizontal, inset)
        if let error = model.discover.error {
            StateMessage(.failed, title: "Couldn't load these titles",
                         message: UserFacingError.message(for: error, context: .catalog),
                         actionTitle: "Try Again") { Task { await model.discover(app, filter: filter) } }
        } else if model.discover.isEmptyResult {
            StateMessage(systemImage: "line.3.horizontal.decrease.circle", title: "Nothing matches these filters",
                         actionTitle: "Clear Filters") { clear() }
        } else {
            TitleGrid(results: model.discover, width: width)
        }
    }

    private func clear() {
        var f = filter
        f.genre = nil; f.minRating = nil; f.years = nil; f.length = nil; f.language = nil; f.sort = .bestMatch
        withAnimation(Motion.standard(reduceMotion)) { filter = f }
    }

    @ViewBuilder private func feed(inset: CGFloat) -> some View {
        let metrics = CardMetrics(containerWidth: width)
        if model.failed {
            StateMessage(.failed, title: "Couldn't load Explore", message: nil,
                         actionTitle: "Try Again") { Task { await model.load(app, scope: scope, force: true) } }
        }
        LazyVStack(alignment: .leading, spacing: Spacing.rowGap) {
            ForEach(model.rows) { row in
                ShelfRow(row.spec.title, items: row.titles, inset: inset, itemWidth: metrics.posterWidth,
                         seeAll: row.spec.mood.map { mood in { pushRoute(.mood(mood), zoomFrom: nil) } },
                         prefetch: { app.imageURL($0.poster, width: metrics.posterWidth) }) { t in
                    ExploreCard(title: t, width: metrics.posterWidth, reason: model.reason(for: t, in: row))
                }
                .onAppear {
                    if row.id == model.rows.last?.id { Task { await model.loadMore(app) } }
                }
            }
            // The first rows show their shape while they load, as Home's do;
            // the spinner is for the rows after them.
            if model.rows.isEmpty && !model.failed && !model.reachedEnd {
                ForEach(0..<3, id: \.self) { _ in
                    ShelfPlaceholder(inset: inset, width: metrics.posterWidth, height: metrics.posterHeight)
                }
            } else if model.isLoadingMore {
                ProgressView().frame(maxWidth: .infinity).padding()
            }
        }
        .animation(Motion.standard(reduceMotion), value: model.rows.map(\.id))
    }
}

/// A poster in Explore's feed, with its ⓘ when it's a pick.
struct ExploreCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.isDownloaded) private var isDownloaded
    let title: Title
    let width: CGFloat
    let reason: String?

    var body: some View {
        TitleCardLink(title) {
            PosterCard(title: title, app: app, width: width, isDownloaded: isDownloaded(title.key))
                .accessibilityLabel(title.name)
        }
        .overlay(alignment: .topLeading) {
            if let reason { ReasonBadge(reason: reason).padding(5) }
        }
    }
}

/// The ⓘ on a pick: hovering it (Mac, iPad pointer) or pressing it shows why
/// it's there; VoiceOver reads the reason with the poster.
struct ReasonBadge: View {
    let reason: String
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "info")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(.black.opacity(0.6), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                .padding(6)  // a bigger target than it looks
                .contentShape(Circle())
                .padding(-6)
        }
        .buttonStyle(.plain)
        .onHover { showing = $0 }
        #if !os(tvOS)
        .help(Text(ui: reason))
        #endif
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            Text(ui: reason)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityLabel(Text("Why this pick"))
        .accessibilityValue(Text(ui: reason))
    }
}

// MARK: - Discover's chips

/// Genre, ★, Years, Length, Language and Sort: the chips Search shows after
/// its scope chips (one search for everything adds From with words typed).
struct DiscoverChips: View {
    @Binding var filter: SearchFilter
    let genres: [Genre]
    let inset: CGFloat
    var onSurpriseMe: (() -> Void)? = nil

    var body: some View {
        ChipRow(inset: inset) {
            if let onSurpriseMe {
                CategoryChip("Surprise Me", systemImage: "sparkles", selected: false, action: onSurpriseMe)
                    .accessibilityIdentifier("explore.surpriseMe")
                ChipDivider()
            }
            DiscoverFilterChips(filter: $filter, genres: genres)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Discover Filters")
    }
}

/// The chips themselves, without a row, so Search can put them in its own.
struct DiscoverFilterChips: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var filter: SearchFilter
    let genres: [Genre]
    var showsLengthAndLanguage = true
    @State private var genreOpen = false
    @State private var ratingOpen = false
    @State private var yearsOpen = false
    @State private var lengthOpen = false
    @State private var languageOpen = false
    @State private var sortOpen = false
    @State private var customRating = false
    @State private var customYears = false

    var body: some View {
        FilterChip(genreTitle, selected: filter.genre != nil, opensMenu: true) { genreOpen = true }
            .blueboxMenu(isPresented: $genreOpen, title: "Genre") {
                BlueboxMenuButton("Any Genre", checked: filter.genre == nil) { set { $0.genre = nil } }
                BlueboxMenuDivider()
                for g in filmGenres {
                    BlueboxMenuButton(TopPicks.shortNames[g.id] ?? g.name, checked: filter.genre == g.id) { set { $0.genre = g.id } }
                }
            }
        FilterChip(SearchFilter.ratingTitle(filter.minRating), selected: filter.minRating != nil, opensMenu: true) { ratingOpen = true }
            .blueboxMenu(isPresented: $ratingOpen, title: "Rating") {
                BlueboxMenuButton("Any Rating", checked: filter.minRating == nil) { set { $0.minRating = nil } }
                for r in SearchFilter.ratingPresets {
                    BlueboxMenuButton(SearchFilter.ratingTitle(r), checked: filter.minRating == r) { set { $0.minRating = r } }
                }
                #if !os(tvOS)
                BlueboxMenuDivider()
                BlueboxMenuButton("Custom…", subtitle: customRatingSubtitle,
                                  checked: filter.minRating.map { !SearchFilter.ratingPresets.contains($0) } ?? false) { customRating = true }
                #endif
            }
            #if !os(tvOS)
            .sheet(isPresented: $customRating) { CustomRatingSheet(filter: $filter) }
            #endif
        FilterChip(SearchFilter.yearsTitle(filter.years), selected: filter.years != nil, opensMenu: true) { yearsOpen = true }
            .blueboxMenu(isPresented: $yearsOpen, title: "Years") {
                BlueboxMenuButton("Any Year", checked: filter.years == nil) { set { $0.years = nil } }
                BlueboxMenuDivider()
                for d in SearchFilter.decades {
                    let range = d...(d + 9)
                    BlueboxMenuButton("\(d)s", checked: filter.years == range) { set { $0.years = range } }
                }
                BlueboxMenuButton("Before 1980", checked: filter.years == SearchFilter.firstYear...1979) {
                    set { $0.years = SearchFilter.firstYear...1979 }
                }
                #if !os(tvOS)
                BlueboxMenuDivider()
                BlueboxMenuButton("From… To…") { customYears = true }
                #endif
            }
            #if !os(tvOS)
            .sheet(isPresented: $customYears) { CustomYearsSheet(filter: $filter) }
            #endif
        if showsLengthAndLanguage {
            FilterChip(filter.length?.title ?? "Length", selected: filter.length != nil, opensMenu: true) { lengthOpen = true }
                .blueboxMenu(isPresented: $lengthOpen, title: "Length") {
                    BlueboxMenuButton("Any Length", checked: filter.length == nil) { set { $0.length = nil } }
                    for l in SearchFilter.Length.allCases {
                        BlueboxMenuButton(l.title, checked: filter.length == l) { set { $0.length = l } }
                    }
                    BlueboxMenuNote("Films only: a show's length is per episode.")
                }
            FilterChip(filter.language.map(SearchFilter.languageName) ?? "Language", selected: filter.language != nil, opensMenu: true) {
                languageOpen = true
            }
            .blueboxMenu(isPresented: $languageOpen, title: "Language") {
                BlueboxMenuButton("Any Language", checked: filter.language == nil) { set { $0.language = nil } }
                BlueboxMenuDivider()
                for code in SearchFilter.languages {
                    BlueboxMenuButton(SearchFilter.languageName(code), checked: filter.language == code) { set { $0.language = code } }
                }
            }
        }
        FilterChip("Sort: \(filter.sort.title)", selected: filter.sort != .bestMatch, opensMenu: true) { sortOpen = true }
            .blueboxMenu(isPresented: $sortOpen, title: "Sort") {
                for s in SearchFilter.Sort.allCases {
                    BlueboxMenuButton(s.title, checked: filter.sort == s) { set { $0.sort = s } }
                }
            }
    }

    private var genreTitle: String {
        guard let g = filter.genre else { return "Genre" }
        return TopPicks.shortNames[g] ?? genres.first { $0.id == g }?.name ?? "Genre"
    }

    private var customRatingSubtitle: String? {
        guard let r = filter.minRating, !SearchFilter.ratingPresets.contains(r) else { return nil }
        return SearchFilter.ratingTitle(r)
    }

    /// Film genres (shows match their TV equivalents), alphabetically.
    private var filmGenres: [Genre] {
        genres.filter { GenreRowOrder.movieGenres.contains($0.id) && $0.id != 10770 }
            .sorted { (TopPicks.shortNames[$0.id] ?? $0.name) < (TopPicks.shortNames[$1.id] ?? $1.name) }
    }

    private func set(_ change: (inout SearchFilter) -> Void) {
        var f = filter
        change(&f)
        withAnimation(Motion.standard(reduceMotion)) { filter = f }
    }
}

#if !os(tvOS)
/// ★ Custom…: a minimum in steps of half a point (not on the Apple TV, which has no slider).
private struct CustomRatingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: SearchFilter
    @State private var value = 7.5

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Minimum Rating").font(.headline)
            Text(ui: SearchFilter.ratingTitle(value)).font(.largeTitle.weight(.bold)).monospacedDigit()
            Slider(value: $value, in: 5...9, step: 0.5)
                .tint(Palette.brand)
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Apply") { filter.minRating = value; dismiss() }.buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(Spacing.xl)
        .frame(minWidth: 320)
        .presentationDetents([.height(260)])
        .onAppear { value = filter.minRating ?? 7.5 }
    }
}

/// Years › From… To…: two years, both included.
private struct CustomYearsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: SearchFilter
    @State private var from = 2000
    @State private var to = Calendar.current.component(.year, from: Date())

    private var thisYear: Int { Calendar.current.component(.year, from: Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Years").font(.headline)
            Stepper(value: $from, in: SearchFilter.firstYear...thisYear) {
                HStack { Text("From"); Spacer(); Text(verbatim: "\(from)").monospacedDigit() }
            }
            Stepper(value: $to, in: SearchFilter.firstYear...thisYear) {
                HStack { Text("To"); Spacer(); Text(verbatim: "\(to)").monospacedDigit() }
            }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Apply") { filter.years = min(from, to)...max(from, to); dismiss() }.buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(Spacing.xl)
        .frame(minWidth: 320)
        .presentationDetents([.height(280)])
        .onAppear {
            if let y = filter.years { from = y.lowerBound; to = y.upperBound }
        }
    }
}

#endif

// MARK: - Moods

/// The twelve moods as tiles in a row (Explore, and Home after Top Picks).
struct MoodTiles: View {
    let inset: CGFloat
    var title: String = "Moods"
    let open: (Mood) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionHeader(title).padding(.horizontal, inset)
            ScrollView(.horizontal) {
                LazyHStack(spacing: Spacing.cardGap) {
                    ForEach(Mood.allCases) { mood in
                        Button { open(mood) } label: { MoodTile(mood: mood) }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel(Text(ui: mood.title))
                    }
                }
                .padding(.horizontal, inset)
                .padding(.vertical, Spacing.xs)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }
}

struct MoodTile: View {
    let mood: Mood
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading) {
            Image(systemName: mood.systemImage)
                .font(.title3)
                .foregroundStyle(Palette.brandBright)
            Spacer(minLength: 0)
            Text(ui: mood.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
        }
        .padding(Spacing.m)
        .frame(width: 140, height: 74, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .fill(Palette.surface)
                .overlay {
                    // The glow of an 80 pt circle blurred by 24 pt, centred just off
                    // the top-right corner, drawn as a gradient: a blur per tile cost
                    // an offscreen pass each while the row scrolled.
                    RadialGradient(stops: [.init(color: Palette.brand.opacity(0.26), location: 0),
                                           .init(color: Palette.brand.opacity(0.16), location: 0.5),
                                           .init(color: Palette.brand.opacity(0.05), location: 0.8),
                                           .init(color: Palette.brand.opacity(0), location: 1)],
                                   center: UnitPoint(x: 124.0 / 140, y: 16.0 / 74), startRadius: 0, endRadius: 80)
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .strokeBorder(.white.opacity(hovering ? 0.25 : 0.08), lineWidth: 1))
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}

/// A mood's page: what it means, Films or TV, ★, and a grid.
struct MoodView: View {
    @Environment(AppModel.self) private var app
    let mood: Mood
    @State private var kind: TitleKind = .movie
    @State private var minRating: Double?
    @State private var results = PagedTitles()

    var body: some View {
        GeometryReader { geo in
            let inset = Spacing.pageInset(for: geo.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    PageTitle(title: mood.title, inset: inset)
                    Text(ui: mood.summary).font(.subheadline).foregroundStyle(Palette.textSecondary)
                        .padding(.horizontal, inset)
                    ChipRow(inset: inset) {
                        if mood.query(kind: .series) != nil {
                            CategoryChip("Films", selected: kind == .movie) { kind = .movie }
                            CategoryChip("TV", selected: kind == .series) { kind = .series }
                            ChipDivider()
                        }
                        ForEach(SearchFilter.ratingPresets, id: \.self) { r in
                            FilterChip(SearchFilter.ratingTitle(r), selected: minRating == r) { minRating = minRating == r ? nil : r }
                        }
                    }
                    if let error = results.error {
                        if app.settings.isOffline || UserFacingError.isOffline(error) {
                            OfflineMessage(reason: "Moods need the internet.") { Task { await reload() } }
                        } else {
                            StateMessage(.failed, title: "Couldn't load \(mood.title)",
                                         message: UserFacingError.message(for: error, context: .catalog),
                                         actionTitle: "Try Again") { Task { await reload() } }
                        }
                    } else if results.isEmptyResult {
                        StateMessage(systemImage: mood.systemImage, title: "Nothing here yet")
                    } else {
                        TitleGrid(results: results, width: geo.size.width)
                    }
                }
                .padding(.vertical, Spacing.l)
            }
            .reportsHeaderScroll()
        }
        .blueboxScreen()
        .navigationTitle(Text(ui: mood.title))
        .task(id: "\(kind)|\(String(describing: minRating))") { await reload() }
        .reloadsWhenBackOnline(results.error != nil) { await reload() }
    }

    private func reload() async {
        let m = app.metadata
        guard var q = mood.query(kind: kind) ?? mood.query(kind: .movie) else { return }
        if let minRating { q.minRating = max(q.minRating ?? 0, minRating) }
        let query = q
        // Load, not reset: a chip keeps the last grid, dimmed, until the new one arrives.
        await results.load("\(kind)|\(String(describing: minRating))") { try await m.discover(query, page: $0) }
    }
}
