import DesignSystem
import Domain
import Metadata
import Observation
import SwiftUI

extension EnvironmentValues {
    /// Bumped when the Search tab or button is chosen again (or ⌘F): Search
    /// focuses its field. `RootView` pops the Search tab to its root first.
    @Entry var searchFocusRequest = 0
}

/// Paged title results with load-more and cancellation-safe updates.
///
/// Each query (or `reset`) starts a new generation. Loading is tracked per
/// generation: a request from an earlier query that is still answering (its
/// task was cancelled, but a shared request can outlive it) neither blocks the
/// new query nor writes into it.
@Observable
@MainActor
final class PagedTitles {
    private(set) var items: [Title] = []
    /// The first page failed: there's nothing to show.
    var error: Error?
    /// A later page failed: the results stay, with Retry under them.
    private(set) var moreError: Error?
    /// Whether the current query is loading a page. An earlier query's request doesn't count.
    var isLoading: Bool { loadingGeneration == generation }
    /// The items belong to the previous query: shown dimmed until the new
    /// answer replaces them. Set only when a fetch starts (not per keystroke:
    /// the field debounces before the query reaches here).
    private(set) var isStale = false
    var showsSkeleton: Bool { isLoading && items.isEmpty }
    /// The query these results are for (nil for `reset`).
    private(set) var query: String?
    private var page = 0
    private var totalPages = 1
    private var generation = 0
    private var loadingGeneration: Int?
    private var fetch: ((Int) async throws -> Page<Title>)?

    var hasMore: Bool { page < totalPages }
    var isEmptyResult: Bool { !isLoading && error == nil && page > 0 && items.isEmpty }
    /// Whether `query`'s first page is already showing.
    func answered(for query: String) -> Bool { self.query == query && page > 0 && error == nil }

    /// Starts over, clearing the grid (genre pages, an emptied search field).
    func reset(_ fetch: ((Int) async throws -> Page<Title>)?) async {
        generation += 1
        items = []; error = nil; moreError = nil; page = 0; totalPages = 1; isStale = false; query = nil
        self.fetch = fetch
        if fetch != nil { await loadMore() }
    }

    /// Shows `query`'s results, keeping the previous ones on screen (dimmed)
    /// until its first page arrives. A `cached` first page shows at once.
    func load(_ query: String, cached: Page<Title>? = nil, fetch: @escaping (Int) async throws -> Page<Title>) async {
        generation += 1
        self.query = query
        self.fetch = fetch
        error = nil
        moreError = nil
        if let cached {
            items = Self.unique(cached.items)
            page = cached.page; totalPages = cached.totalPages; isStale = false
            return
        }
        page = 0; totalPages = 1
        isStale = !items.isEmpty
        await loadMore()
    }

    /// The next page. Not again by itself after a failure: Retry (`retryMore`) asks.
    func loadMore() async {
        guard let fetch, hasMore, !isLoading, moreError == nil else { return }
        let gen = generation
        loadingGeneration = gen
        defer { if loadingGeneration == gen { loadingGeneration = nil } }
        do {
            let result = try await fetch(page + 1)
            guard gen == generation else { return }
            if isStale {
                items = Self.unique(result.items)
                isStale = false
            } else {
                let seen = Set(items.map(\.key))
                items += Self.unique(result.items).filter { !seen.contains($0.key) }
            }
            page = result.page
            totalPages = result.totalPages
        } catch is CancellationError {
        } catch {
            guard gen == generation else { return }
            if isStale || items.isEmpty {
                self.error = error
                items = []; isStale = false
            } else {
                moreError = error
            }
        }
    }

    /// Asks for the page that failed again.
    func retryMore() async {
        moreError = nil
        await loadMore()
    }

    private static func unique(_ titles: [Title]) -> [Title] {
        var seen = Set<MediaKey>()
        return titles.filter { seen.insert($0.key).inserted }
    }
}

/// Under results whose next page failed: they stay, and this asks again.
struct MoreResultsRetry: View {
    let results: PagedTitles

    var body: some View {
        HStack(spacing: Spacing.m) {
            Label("Couldn't load more results", systemImage: "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(Palette.textSecondary)
            Button { Task { await results.retryMore() } } label: { Text("Retry") }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("retryMoreResults")
        }
        .frame(maxWidth: .infinity)
        .padding()
    }
}

struct TitleGrid: View {
    @Environment(AppModel.self) private var app
    @Environment(\.isDownloaded) private var isDownloaded
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    let results: PagedTitles
    let width: CGFloat
    var onOpen: (Title) -> Void = { _ in }

    var body: some View {
        let inset = Spacing.pageInset(for: width)
        let metrics = CardMetrics(containerWidth: width)
        let (cols, cardWidth) = Self.columns(width: width, inset: inset, metrics: metrics)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: Spacing.cardGap), count: cols),
                  alignment: .leading, spacing: Spacing.l) {
            if results.showsSkeleton {
                ForEach(0..<(cols * 3), id: \.self) { _ in
                    SkeletonBlock(width: cardWidth, height: cardWidth * 1.5)
                }
            }
            ForEach(results.items) { t in
                TitleCardLink(t, onOpen: { onOpen(t) }) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        PosterCard(title: t, app: app, width: cardWidth, isDownloaded: isDownloaded(t.key))
                        Text(t.name).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(Self.meta(t)).font(.caption2).foregroundStyle(Palette.textSecondary)
                    }
                    .frame(width: cardWidth, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(t.name)
                    .accessibilityValue(Self.meta(t).replacingOccurrences(of: " · ", with: ", "))
                }
                .onAppear {
                    if t.key == results.items.last?.key { Task { await results.loadMore() } }
                }
            }
        }
        .padding(.horizontal, inset)
        // One sweep across every skeleton card, not one per card.
        .shimmering(active: results.showsSkeleton)
        // A chip's previous results stay, dimmed, until the new ones arrive;
        // then the skeleton or the old posters fade into the new ones.
        .opacity(results.isStale ? 0.4 : 1)
        .animation(Motion.appear, value: results.isStale)
        .animation(Motion.standard(reduceMotion), value: results.showsSkeleton)
        .animation(Motion.standard(reduceMotion), value: results.items.map(\.key))
        .task(id: results.items.prefix(Self.prefetchCount).map(\.key)) { await prefetchPosters(cardWidth: cardWidth) }
        // The next page; a new query's progress shows in the header instead.
        if results.isLoading && !results.isStale && !results.items.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding()
        } else if results.moreError != nil, !results.items.isEmpty {
            MoreResultsRetry(results: results)
        }
    }

    /// About four rows: the first screen plus the next.
    static let prefetchCount = 18

    /// Starts the top results' posters at the size the cards ask for, so they
    /// are in memory by the time the lazy grid gets to them.
    private func prefetchPosters(cardWidth: CGFloat) async {
        let urls = results.items.prefix(Self.prefetchCount).compactMap { app.imageURL($0.poster, width: cardWidth) }
        // The size PosterCard decodes at, so the prefetched image is the one it asks for.
        let pixels = Int(cardWidth * displayScale)
        await withTaskGroup(of: Void.self) { group in
            for url in urls {
                group.addTask { _ = try? await ImagePipeline.shared.image(for: url, maxPixelWidth: pixels) }
            }
        }
    }

    /// Three across on iPhone, as many as fit at poster width elsewhere.
    static func columns(width: CGFloat, inset: CGFloat, metrics: CardMetrics) -> (Int, CGFloat) {
        let usable = width - inset * 2
        let cols = width < 500 ? 3 : max(3, Int((usable + Spacing.cardGap) / (metrics.posterWidth + Spacing.cardGap)))
        return (cols, (usable - CGFloat(cols - 1) * Spacing.cardGap) / CGFloat(cols))
    }

    static func meta(_ t: Title) -> String {
        [t.kind == .movie ? "Movie" : "Series", t.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Search: a field, filter chips, then sectioned results; with nothing
/// typed, recent searches, Top Searches and genres.
///
/// The field keeps its own text (`SearchQueryField`, `DebouncedSearchable`)
/// and hands this view a query only once typing pauses, so a keystroke
/// redraws the field and nothing else.
struct SearchView: View {
    /// A genre tile's narrowest width: wide enough for "Documentary" whole
    /// (the TV's text is about twice the size).
    #if os(tvOS)
    static let genreTileWidth: CGFloat = 300
    /// Between Top Searches and Browse by Genre, and a section's title and its
    /// tiles: wider on the TV, where focused tiles lift into the gaps.
    static let sectionGap: CGFloat = Spacing.rowGap, headerGap: CGFloat = Spacing.xl, tileGap: CGFloat = Spacing.xxl
    static let resultsGap: CGFloat = 40
    #else
    static let resultsGap: CGFloat = Spacing.l
    static let genreTileWidth: CGFloat = 150
    static let sectionGap: CGFloat = Spacing.xl, headerGap: CGFloat = Spacing.s, tileGap: CGFloat = Spacing.s
    #endif
    @Environment(AppModel.self) private var app
    @Environment(\.isDownloaded) private var isDownloaded
    @Environment(\.usesTopNav) private var usesTopNav
    @Environment(\.pushRoute) private var pushRoute
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The debounced, trimmed query.
    @State private var query = ""
    @State private var results = PagedTitles()
    /// The results drawn: rebuilt when results, people or chips change, not on every body.
    @State private var sections = SearchSections(top: nil, people: [], films: [], shows: [])
    @State private var filter = SearchFilter()
    /// Loaded when "Playable now" or "4K" is on.
    @State private var availability: SearchAvailability?
    /// The debrid cloud's answer is still on its way after the quick one.
    @State private var cloudPending = false
    @State private var genres: [Genre] = []
    @State private var topSearches: [Title] = []
    /// Top Searches and genres couldn't load (and there were none from before).
    @State private var browseFailed = false
    @State private var browseLoading = true
    /// People matching the query, and the query they're for.
    @State private var people: [Person] = []
    @State private var peopleQuery = ""
    /// My List and Continue Watching, matched as you type with no network.
    @State private var library: [Title] = []
    @State private var recents = RecentSearches()
    /// The servers' and add-on catalogues' answers, for `sourceQuery` (one search for everything).
    @State private var sourceHits: [[SearchHit]] = []
    @State private var sourceQuery = ""
    /// Where From ▾ can search: TMDB, servers and add-ons with a search.
    @State private var searchSources: [SearchSource] = []
    @State private var fromOpen = false
    /// Where each result plays or is listed.
    @State private var tags: [MediaKey: [SearchTag]] = [:]

    var body: some View {
        GeometryReader { geo in
            let inset = Spacing.pageInset(for: geo.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: Self.resultsGap) {
                    #if os(tvOS)
                    SearchQueryField(query: $query, results: results, onSubmit: remember, maxWidth: .infinity)
                        .padding(.horizontal, inset)
                        .focusSection()
                    if !query.isEmpty { filterChips(inset: inset).focusSection() }
                    #else
                    if usesTopNav || !query.isEmpty {
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            if usesTopNav {
                                // Under 900 pt of page the results' columns are wider than 640: the field matches them.
                                SearchQueryField(query: $query, results: results, onSubmit: remember,
                                                 maxWidth: geo.size.width - inset * 2 < 900 ? .infinity : 640)
                                    .padding(.horizontal, inset)
                            }
                            if !query.isEmpty { filterChips(inset: inset) }
                        }
                    }
                    #endif
                    if query.isEmpty {
                        #if os(tvOS)
                        browse(width: geo.size.width)
                        #else
                        explore(width: geo.size.width)
                        #endif
                    } else {
                        resultsBody(width: geo.size.width, inset: inset)
                    }
                }
                .padding(.vertical, Spacing.l)
                .animation(Motion.standard(reduceMotion), value: query.isEmpty)
                .animation(Motion.standard(reduceMotion), value: query.isEmpty ? nil : resultsPhase)
            }
            .scrollDismissesKeyboard(.immediately)
            .scrollIndicators(.hidden)
            .reportsHeaderScroll()
        }
        .blueboxScreen()
        .navigationTitle("Search")
        // Typed on the remote (the Mac's Search, driven from the phone).
        .onChange(of: app.remoteSearchText, initial: true) { _, text in
            guard let text else { return }
            query = text
            app.remoteSearchText = nil
        }
        #if os(iOS)
        // Pinned: with the default placement the field stayed hidden in the search tab.
        .modifier(DebouncedSearchable(query: $query, enabled: !usesTopNav, onSubmit: remember))
        #endif
        #if DEBUG
        .task {
            // Screenshots: `-search-query harbor` searches at once.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-search-query"), args.indices.contains(i + 1) { query = args[i + 1] }
        }
        #endif
        // Restarted (and the last one cancelled) whenever the query or content filter changes.
        .task(id: "\(query)|\(app.contentFilterRevision)") { await search(query) }
        // "Search Bluebox for…" from Siri or a link.
        .task(id: app.features.searchRequest) {
            guard let q = app.features.searchRequest else { return }
            app.features.searchRequest = nil
            query = SearchDebounce.trimmed(q)
        }
        .task(id: query) { await searchPeople(query) }
        .task(id: "\(query)|\(filter.sources?.sorted() ?? [])|\(app.contentFilterRevision)|\(app.sourcesRevision)") {
            await loadSourceHits(query)
        }
        .task(id: app.sourcesRevision) { searchSources = await app.searchSources() }
        .task(id: "\(app.catalogMode == .live)|\(app.contentFilterRevision)") { await loadBrowse() }
        .task(id: AvailabilityRequest(needed: filter.needsAvailability, downloads: app.completedDownloadKeys)) {
            guard filter.needsAvailability else { return }
            // Downloads and releases already found show at once; the debrid cloud joins when it answers (capped).
            let quick = await app.searchAvailability(includingCloud: false)
            guard !Task.isCancelled else { return }
            if quick != availability { availability = quick }
            guard app.searchHasCloud else { return }
            cloudPending = true
            defer { cloudPending = false }
            let full = await app.searchAvailability()
            guard !Task.isCancelled else { return }
            if full != availability { withAnimation(Motion.standard(reduceMotion)) { availability = full } }
        }
        // Back online: the browse page and a failed search load again by themselves.
        .reloadsWhenBackOnline(browseFailed || results.error != nil || results.moreError != nil) {
            if browseFailed { await loadBrowse() }
            if results.error != nil { await search(query) }
            else if results.moreError != nil { await results.retryMore() }
        }
        // Only a real switch clears the field: on first appear this ran after a
        // query from Siri or the phone's remote had been typed in, and wiped it.
        .onChange(of: app.currentProfileID) { query = "" }
        .task(id: app.currentProfileID) {
            recents = RecentSearches.load(profile: app.currentProfileID)
            filter = SearchFilterMemory.filter(profile: app.currentProfileID)
        }
        .onChange(of: app.searchHistoryRevision) { recents = RecentSearches.load(profile: app.currentProfileID) }
        .task(id: "\(app.currentProfileID)|\(app.libraryRevision)") { await loadLibrary() }
        .onChange(of: filter) { _, f in SearchFilterMemory.set(f, profile: app.currentProfileID) }
        .onChange(of: sectionInputs, initial: true) { _, inputs in rebuildSections(inputs) }
    }

    /// The finished downloads, not the downloads revision: that ticks twice a
    /// second while anything downloads, and redrew Search each time.
    private struct AvailabilityRequest: Hashable { let needed: Bool; let downloads: Set<MediaKey> }

    // MARK: Results

    /// Everything the sections depend on. Compared on change, so they're built
    /// once per answer rather than on every redraw.
    private struct SectionInputs: Equatable {
        var query: String
        var titles: [Title]
        var people: [Person]
        var filter: SearchFilter
        var availability: SearchAvailability?
        var sourceHits: [[SearchHit]]
    }

    private var sectionInputs: SectionInputs {
        let q = results.query ?? query
        // From ▾ without TMDB: its titles and people stay out (they're still asked, for when it's back).
        let tmdb = UnifiedSearch.asks(.tmdb, chosen: filter.sources)
        return SectionInputs(query: q, titles: tmdb ? results.items : [], people: tmdb && peopleQuery == q ? people : [],
                             filter: filter, availability: filter.needsAvailability ? availability : nil,
                             sourceHits: sourceQuery == q ? sourceHits : [])
    }

    private func rebuildSections(_ inputs: SectionInputs) {
        // TMDB's results first, then what only a server or catalogue has; each title once.
        let merged = UnifiedSearch.merge([inputs.titles.map { SearchHit(title: $0, source: .tmdb, plays: false) }] + inputs.sourceHits)
        tags = Dictionary(merged.map { ($0.id, $0.tags) }, uniquingKeysWith: { a, _ in a })
        sections = inputs.filter.sections(query: inputs.query, titles: merged.map(\.title), people: inputs.people,
                                          availability: inputs.availability ?? SearchAvailability())
        // A recent search typed before its results came in gets their picture now.
        guard recents.items.contains(where: { $0.artwork == nil && $0.query.caseInsensitiveCompare(inputs.query) == .orderedSame })
        else { return }
        let unfiltered = SearchSections.build(query: inputs.query, titles: inputs.titles, people: inputs.people)
        let (art, detail) = Self.preview(unfiltered.top)
        if recents.fillArtwork(for: inputs.query, artwork: art, detail: detail) { recents.save(profile: app.currentProfileID) }
    }

    /// The people search for the current query hasn't answered yet.
    private var peopleLoading: Bool {
        filter.includesPeople && app.hasPersonPages && peopleQuery != query
    }

    /// Waiting on "Playable now" / "4K" knowledge.
    /// While the cloud is still answering and the quick answer matched nothing,
    /// the skeleton stays rather than a "Nothing matches" the cloud then takes back.
    private var availabilityLoading: Bool {
        filter.needsAvailability && (availability == nil || (cloudPending && sections.isEmpty))
    }

    /// Which of the results' states is showing, so moving between them
    /// (skeleton, results, no results, an error) cross-fades instead of cutting.
    private enum ResultsPhase: Hashable { case failed, noResults, loading, filteredOut, results }

    private var resultsPhase: ResultsPhase {
        let peopleHits = peopleQuery == query ? people : []
        if results.error != nil { return .failed }
        if results.isEmptyResult && results.query == query && peopleHits.isEmpty && !peopleLoading && sections.isEmpty { return .noResults }
        if results.showsSkeleton || (results.items.isEmpty && results.query != query) || availabilityLoading { return .loading }
        if sections.isEmpty && !peopleLoading { return .filteredOut }
        return .results
    }

    @ViewBuilder private func resultsBody(width: CGFloat, inset: CGFloat) -> some View {
        let matches = libraryMatches
        let phase = resultsPhase
        if !matches.isEmpty { librarySection(matches, inset: inset) }
        if phase == .failed, let error = results.error {
            if app.settings.isOffline || UserFacingError.isOffline(error) {
                OfflineMessage(reason: "Search needs the internet.") { Task { await search(query) } }
            } else {
                StateMessage(.failed, systemImage: "exclamationmark.magnifyingglass", title: "Search didn't finish",
                             message: UserFacingError.message(for: error, context: .catalog), actionTitle: "Try Again") {
                    Task { await search(query) }
                }
            }
        } else if phase == .noResults {
            if matches.isEmpty {
                StateMessage(systemImage: "film.stack", title: "No results for “\(query)”",
                             message: "Check the spelling, or try a different title, year or person.")
                // Something to tap instead of a dead end.
                if !topSearches.isEmpty { topSearchesSection(inset: inset) }
            }
        } else if phase == .loading {
            // The sections' own shape straight away, so nothing jumps when they fill in.
            SearchResultsSkeleton(width: width, showsTitles: filter.includesTitles,
                                  showsPeople: filter.includesPeople && app.hasPersonPages)
        } else if phase == .filteredOut {
            VStack(spacing: Spacing.m) {
                StateMessage(systemImage: "line.3.horizontal.decrease.circle", title: "Nothing matches these filters",
                             message: filter.needsAvailability ? Self.availabilityNote : nil,
                             actionTitle: "Show All") { set { $0 = SearchFilter() } }
                if results.hasMore {
                    Button("Load More Results") { Task { await results.loadMore() } }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        } else {
            // Top result, people, films, TV shows (the Apple TV app's layout).
            SearchResultsSections(sections: sections, results: results, searchTags: tags, width: width,
                                  peopleLoading: peopleLoading && !results.isStale) { remember(query) }
                // The last query's results stay, dimmed, until the new ones arrive: no blank flash.
                .opacity(results.isStale ? 0.4 : 1)
                .animation(Motion.appear, value: results.isStale)
            if filter.needsAvailability {
                Text(Self.availabilityNote)
                    .font(.footnote).foregroundStyle(Palette.textTertiary)
                    .padding(.horizontal, inset)
            }
        }
    }

    private static let availabilityNote =
        "“Playable now” and “4K” go by your downloads, your debrid cloud, and releases found this session."

    private func filterChips(inset: CGFloat) -> some View {
        ChipRow(inset: inset) {
            // Back to All in one go, once any chip narrows the results.
            if filter.isNarrowed {
                FilterChip("Clear", systemImage: "xmark", selected: false) { set { $0 = SearchFilter() } }
                    .accessibilityLabel("Clear Filters")
                    .transition(Motion.pop(reduceMotion, scale: 0.8))
                ChipDivider()
            }
            ForEach(SearchFilter.Scope.allCases.filter { $0 != .people || app.hasPersonPages }, id: \.self) { scope in
                FilterChip(scope.title, selected: filter.scope == scope) { set { $0.scope = scope } }
            }
            ChipDivider()
            FilterChip("Playable now", systemImage: "bolt.fill", selected: filter.playableNow) { set { $0.playableNow.toggle() } }
                .accessibilityHint("Only what's downloaded, in your debrid cloud, or found cached")
            FilterChip("4K", selected: filter.uhd) { set { $0.uhd.toggle() } }
            ChipDivider()
            // One search for everything: where to look, then the chips Explore shares.
            if searchSources.count > 1 {
                FilterChip(fromTitle, selected: filter.sources != nil, opensMenu: true) { fromOpen = true }
                    .blueboxMenu(isPresented: $fromOpen, title: "From") {
                        BlueboxMenuButton("Everywhere", checked: filter.sources == nil) { set { $0.sources = nil } }
                        BlueboxMenuDivider()
                        for source in searchSources {
                            BlueboxMenuButton(source.name, subtitle: sourceKindTitle(source),
                                              checked: UnifiedSearch.asks(source, chosen: filter.sources)) { toggle(source) }
                        }
                    }
            }
            DiscoverFilterChips(filter: $filter, genres: genres, showsLengthAndLanguage: false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filters")
    }

    private var fromTitle: String {
        guard let chosen = filter.sources else { return "From" }
        let names = searchSources.filter { chosen.contains($0.id) }.map(\.name)
        return names.count == 1 ? names[0] : "From"
    }

    private func sourceKindTitle(_ s: SearchSource) -> String {
        switch s.kind {
        case .catalogue: "Catalogue"
        case .server: "Your library"
        case .addon: "Add-on"
        }
    }

    /// Turns one source on or off; the last one stays on.
    private func toggle(_ source: SearchSource) {
        var chosen = filter.sources ?? Set(searchSources.map(\.id))
        if chosen.contains(source.id) { chosen.remove(source.id) } else { chosen.insert(source.id) }
        guard !chosen.isEmpty else { return }
        set { $0.sources = chosen.isSuperset(of: searchSources.map(\.id)) ? nil : chosen }
    }

    private func set(_ change: (inout SearchFilter) -> Void) {
        var f = filter
        change(&f)
        withAnimation(Motion.standard(reduceMotion)) { filter = f }
    }

    // MARK: Searching

    /// Shows a query's results: from memory at once when it was searched
    /// recently, otherwise from the network. The field has already waited for
    /// a pause in typing; the last results stay on screen, dimmed, until then.
    private func search(_ q: String) async {
        guard !q.isEmpty else { await results.reset(nil); return }
        // Offline: skip network search so downloaded and library matches show immediately.
        if app.settings.isOffline { await results.reset(nil); return }
        if results.answered(for: q) { return }  // e.g. back from a title page
        let metadata = app.metadata
        // "dune 2021": the words go to the catalog, and that year's titles lead.
        let parsed = SearchQuery(q)
        let fetch: (Int) async throws -> Page<Title> = {
            let page = try await metadata.search(parsed.text, page: $0)
            return Page(items: parsed.ranked(page.items), page: page.page, totalPages: page.totalPages)
        }
        if let cache = metadata as? CachedMetadataProvider, let hit = await cache.cachedSearch(parsed.text) {
            guard !Task.isCancelled else { return }
            await results.load(q, cached: Page(items: parsed.ranked(hit.items), page: hit.page, totalPages: hit.totalPages),
                               fetch: fetch)
            return
        }
        guard !Task.isCancelled else { return }
        await results.load(q, fetch: fetch)
    }

    /// What your servers and add-on catalogues have for the words typed.
    private func loadSourceHits(_ q: String) async {
        guard !q.isEmpty, !app.settings.isOffline else { sourceHits = []; sourceQuery = q; return }
        // Servers' hits show as soon as they're in; add-on catalogues' join them after.
        let hits = await app.sourceHits(q, chosen: filter.sources) { servers in
            guard !Task.isCancelled else { return }
            sourceHits = servers
            sourceQuery = q
        }
        guard !Task.isCancelled else { return }
        sourceHits = hits
        sourceQuery = q
    }

    /// People for Search's People row (TMDB only: without it there are no person pages).
    /// Shown from memory at once when searched recently. A failure just leaves the row out.
    private func searchPeople(_ q: String) async {
        // People have no year: "dune 2021" looks for no one.
        guard !q.isEmpty, SearchQuery(q).year == nil, app.hasPersonPages, let extras = app.metadata as? any MetadataExtras else {
            people = []; peopleQuery = q
            return
        }
        if peopleQuery == q { return }
        if let cache = app.metadata as? CachedMetadataProvider, let hit = await cache.cachedPeople(q) {
            people = hit; peopleQuery = q
            return
        }
        let found = (try? await extras.searchPeople(q)) ?? []
        guard !Task.isCancelled else { return }
        people = found; peopleQuery = q
    }

    /// Top Searches and genres for the empty page. A failure with nothing
    /// saved shows the failed page (not skeletons forever).
    private func loadBrowse() async {
        browseLoading = true
        defer { browseLoading = false }
        var failed = false
        // Both asked at once, not one after the other.
        let metadata = app.metadata
        async let foundGenres = metadata.genres()
        async let trending = metadata.list(.trending, page: 1)
        do { genres = try await foundGenres } catch { failed = true }
        do { topSearches = Array(try await trending.items.prefix(8)) } catch { failed = true }
        browseFailed = failed
    }

    // MARK: Your library

    private func loadLibrary() async {
        var titles = (try? await app.store.watchlist()) ?? []
        var seen = Set(titles.map(\.key))
        var keys: [MediaKey] = []
        for p in (try? await app.store.continueWatching(limit: 50)) ?? [] {
            let key = p.key.seriesKey ?? p.key
            if seen.insert(key).inserted { keys.append(key) }
        }
        // Include downloaded titles so offline search always finds everything on the device.
        for rawKey in app.completedDownloadKeys {
            let key = rawKey.seriesKey ?? rawKey
            if seen.insert(key).inserted { keys.append(key) }
        }
        // Only what's already stored, in one read: this list is for instant matches, not more requests.
        let cached = (try? await app.store.titles(for: keys)) ?? [:]
        for key in keys {
            if let t = cached[key] {
                titles.append(t)
            } else if let rec = app.downloads.completedRecord(for: key) {
                titles.append(Title(key: key, kind: key.isSeries ? .series : .movie, name: rec.title))
            }
        }
        library = titles
    }

    private var libraryMatches: [Title] {
        guard !query.isEmpty, filter.includesTitles else { return [] }
        let known = availability ?? SearchAvailability()
        let parsed = SearchQuery(query)
        return Array(library.lazy.filter { title in
            #if os(tvOS)
            if case .title(let top) = self.sections.top, top.key == title.key, self.resultsPhase == .results { return false }
            #endif
            return parsed.matches(title) && self.filter.matches(title, availability: known)
        }.prefix(12))
    }

    private func librarySection(_ titles: [Title], inset: CGFloat) -> some View {
        #if os(tvOS)
        let cardWidth: CGFloat = 384
        #else
        let cardWidth: CGFloat = 104
        #endif
        return VStack(alignment: .leading, spacing: Self.headerGap) {
            Text("In Your Library").font(Typography.rowTitle).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, inset)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Spacing.cardGap) {
                    ForEach(titles) { t in
                        TitleCardLink(t, onOpen: { remember(query) }) {
                            VStack(alignment: .leading, spacing: Spacing.xs) {
                                #if os(tvOS)
                                TVBackdrop(title: t, width: cardWidth)
                                    .frame(width: cardWidth, height: 216)
                                    .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                                #else
                                PosterCard(title: t, app: app, width: cardWidth,
                                           badge: !isDownloaded(t.key) && availability?.playable.contains(t.key) == true ? "Ready" : nil,
                                           isDownloaded: isDownloaded(t.key))
                                #endif
                                Text(t.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            }
                            .frame(width: cardWidth, alignment: .leading)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(t.name)
                            .accessibilityValue("In your library")
                        }
                    }
                }
                .padding(.horizontal, inset)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    private func topSearchesSection(inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: SearchView.headerGap) {
            Text("Top Searches").font(Typography.rowTitle).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: TopSearchRow.column), spacing: TopSearchRow.gap)], spacing: TopSearchRow.rowGap) {
                ForEach(topSearches) { t in TopSearchRow(title: t) }
            }
        }
        .padding(.horizontal, inset)
    }

    // MARK: Recent searches

    /// A query worth keeping: submitted, or one whose result you opened.
    /// Keeps the top result's picture when the results are this query's.
    private func remember(_ q: String) {
        guard SearchHistoryPreference.saves else { return }
        let q = q.trimmingCharacters(in: .whitespaces)
        let (art, detail) = results.query == q ? Self.preview(sections.top) : (nil, nil)
        recents.add(q, artwork: art, detail: detail)
        recents.save(profile: app.currentProfileID)
    }

    private func forget(_ q: String) {
        withAnimation(Motion.standard(reduceMotion)) { recents.remove(q) }
        recents.save(profile: app.currentProfileID)
    }

    /// Clear All, with Undo: a whole list is easy to lose with one stray tap.
    private func forgetAll() {
        let cleared = recents
        let profile = app.currentProfileID
        withAnimation(Motion.standard(reduceMotion)) { recents.removeAll() }
        recents.save(profile: profile)
        app.showToast(AppToast("Cleared Recent Searches", actionTitle: "Undo") { [app] in
            cleared.save(profile: profile)
            app.searchHistoryRevision += 1
        })
    }

    /// The picture and line a recent search shows for its top result.
    static func preview(_ top: SearchSections.Top?) -> (Artwork?, String?) {
        switch top {
        case .title(let t)?: (t.poster ?? t.backdrop, "\(t.name) · \(TitleGrid.meta(t))")
        case .person(let p)?: (p.profile, p.name)
        case nil: (nil, nil)
        }
    }

    // MARK: Explore (empty query)

    /// Before you type (design/mockups-explore-2026-12-11.html, question 1 A):
    /// recent searches, then Explore's chips, moods and rows.
    @ViewBuilder private func explore(width: CGFloat) -> some View {
        let inset = Spacing.pageInset(for: width)
        VStack(alignment: .leading, spacing: Self.sectionGap) {
            if app.settings.isOffline {
                OfflineMessage(reason: "Search needs the internet.") { Task { await loadBrowse() } }
            }
            if !recents.isEmpty {
                RecentSearchesList(recents: recents.items, onPick: { query = $0.query; remember($0.query) },
                                   onRemove: { forget($0.query) }, onClear: forgetAll)
                    .padding(.horizontal, inset)
            }
            if !app.settings.isOffline {
                ExploreContent(filter: $filter, width: width)
            }
        }
    }

    // MARK: Browse (empty query, Apple TV)

    @ViewBuilder private func browse(width: CGFloat) -> some View {
        let inset = Spacing.pageInset(for: width)
        let phase = LoadPhase.resolve(hasContent: !topSearches.isEmpty || !genres.isEmpty, isLoading: browseLoading,
                                      failed: browseFailed, isOffline: app.settings.isOffline)
        VStack(alignment: .leading, spacing: Self.sectionGap) {
            // Offline, Search can't do anything but your recent searches: say
            // so, and point to what still plays.
            if app.settings.isOffline {
                OfflineMessage(reason: "Search needs the internet.") { Task { await loadBrowse() } }
            } else if phase == .failed {
                StateMessage(.failed, systemImage: "exclamationmark.magnifyingglass", title: "Couldn't load Search",
                             message: "Top Searches and genres didn't load. Check your connection, then try again.",
                             actionTitle: "Try Again") { Task { await loadBrowse() } }
            }
            if !recents.isEmpty {
                // Searching one again moves it to the top.
                RecentSearchesList(recents: recents.items, onPick: { query = $0.query; remember($0.query) },
                                   onRemove: { forget($0.query) }, onClear: forgetAll)
                    .padding(.horizontal, inset)
            }

            if app.settings.isOffline {
                EmptyView()
            } else if !topSearches.isEmpty {
                topSearchesSection(inset: inset)
            } else if phase == .loading {
                // First load: the rows' shape, not a spinner. One sweep across all of it.
                VStack(alignment: .leading, spacing: Spacing.s) {
                    SkeletonBlock(width: 160, height: 20, radius: 4)
                    ForEach(0..<5, id: \.self) { _ in
                        HStack(spacing: Spacing.m) {
                            SkeletonBlock(width: 132, height: 74, radius: Radius.thumbnail)
                            SkeletonBlock(width: 140, height: 14, radius: 4)
                            Spacer()
                        }
                    }
                }
                .shimmering()
                .padding(.horizontal, inset)
            }

            if !genres.isEmpty && !app.settings.isOffline {
                VStack(alignment: .leading, spacing: Self.headerGap) {
                    Text("Browse by Genre").font(Typography.rowTitle).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.genreTileWidth), spacing: Self.tileGap)], spacing: Self.tileGap) {
                        ForEach(genres) { g in
                            // Neutral tiles: blue is for state and the one accent, not decoration.
                            NavigationLink(value: Route.genre(g, .movie)) {
                                Text(g.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .padding(Spacing.m)
                                    .frame(maxWidth: .infinity, minHeight: 104, alignment: .center)
                                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.edge))
                                    .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                            }
                            .buttonStyle(PressableStyle())
                            .tvRemoteAction("genre:\(g.id)", label: g.name) { pushRoute(.genre(g, .movie)) }
                        }
                    }
                }
                .padding(.horizontal, inset)
            }
        }
    }
}

/// A Top Searches entry: landscape thumbnail, title, and a play glyph, as in Netflix's search.
private struct TopSearchRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pushRoute) private var pushRoute
    let title: Title
    @State private var hovering = false

    #if os(tvOS)
    // Three across, so names like "Agent 327: Operation Barbershop" fit and
    // a focused row has room to lift.
    static let column: CGFloat = 500, gap: CGFloat = Spacing.xxxl, rowGap: CGFloat = Spacing.xl
    private let thumb = CGSize(width: 200, height: 112)
    #else
    static let column: CGFloat = 320, gap: CGFloat = Spacing.l, rowGap: CGFloat = Spacing.s
    private let thumb = CGSize(width: 132, height: 74)
    #endif

    var body: some View {
        NavigationLink(value: Route.title(title)) {
            HStack(spacing: Spacing.m) {
                ArtworkView(url: app.imageURL(title.backdrop ?? title.poster, width: 150), fallbackTitle: title.name,
                            kind: .backdrop, pixelWidth: 300, showsFallbackTitle: false)
                    .frame(width: thumb.width, height: thumb.height)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.thumbnail, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(TitleGrid.meta(title)).font(.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: Spacing.s)
                Image(systemName: "play.circle")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(hovering ? Palette.brandBright : .white)
                    .accessibilityHidden(true)
            }
            .padding(.trailing, Spacing.s)
            .background(hovering ? Palette.surface : .clear, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .tvRemoteAction("title:\(title.key.rawValue)", label: title.name) { pushRoute(.title(title)) }
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .accessibilityElement(children: .combine)
    }
}

struct GenreView: View {
    @Environment(AppModel.self) private var app
    let genre: Genre
    @State var kind: TitleKind
    @State private var results = PagedTitles()

    init(genre: Genre, kind: TitleKind) { self.genre = genre; _kind = State(initialValue: kind) }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: Spacing.l) {
                    PageTitle(title: genre.name, inset: Spacing.pageInset(for: geo.size.width))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Spacing.chipGap) {
                        CategoryChip("Movies", selected: kind == .movie) { kind = .movie }
                        CategoryChip("Series", selected: kind == .series) { kind = .series }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Spacing.pageInset(for: geo.size.width))
                    if let error = results.error {
                        if app.settings.isOffline || UserFacingError.isOffline(error) {
                            OfflineMessage(reason: "Genres need the internet.") { Task { await reload() } }
                        } else {
                            StateMessage(.failed, title: "Couldn't load \(genre.name)",
                                         message: UserFacingError.message(for: error, context: .catalog),
                                         actionTitle: "Try Again") { Task { await reload() } }
                        }
                    } else if results.isEmptyResult {
                        StateMessage(systemImage: "film", title: "Nothing here yet")
                    } else {
                        TitleGrid(results: results, width: geo.size.width)
                    }
                }
                .padding(.vertical, Spacing.l)
            }
            .reportsHeaderScroll()
        }
        .blueboxScreen()
        .navigationTitle(genre.name)
        .task(id: kind) { await reload() }
        .reloadsWhenBackOnline(results.error != nil) { await reload() }
    }

    private func reload() async {
        let m = app.metadata, g = genre, k = kind
        // Load, not reset: Movies ↔ Series keeps the last grid, dimmed, until the new one arrives.
        await results.load("\(k)") { try await m.discover(genre: g, kind: k, page: $0) }
    }
}

