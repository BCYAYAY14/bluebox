import Addons
import DesignSystem
import Domain
import Observation
import Playback
import SwiftUI

/// A Continue Watching entry: something in progress, or (with `next`) the
/// episode after a finished one.
struct WatchEntry: Identifiable, Hashable {
    let progress: WatchProgress
    let title: Title
    var next: ContinueWatchingRules.NextEpisode?
    var id: MediaKey { progress.key }

    var label: String {
        if let next {
            let code = next.season.flatMap { s in next.episode.map { "S\(s)·E\($0)" } }
            if next.isNew { return (code.map { $0 + " · " } ?? "") + "New Episode" }
            return code.map { $0 + " · Next" } ?? "Next Episode"
        }
        if let (s, e) = progress.key.episodeNumbers {
            return "S\(s)·E\(e)" + (progress.remaining.map { " · " + Formatters.remaining($0) } ?? "")
        }
        return progress.remaining.map(Formatters.remaining) ?? ""
    }

    /// What the card's menu acts on: the next episode (not yet started) for a
    /// next-episode card, or the show (which plays its next episode) when
    /// which one isn't known yet.
    var menuEntry: WatchEntry? {
        guard let next else { return self }
        guard let key = next.key else { return nil }
        return WatchEntry(progress: WatchProgress(key: key, position: 0, duration: nil, updatedAt: progress.updatedAt), title: title)
    }
}

/// What Home shows: everything, or only series or movies (the chips on
/// iPhone, the TV Shows / Movies tabs on iPad and Mac).
enum HomeCategory: String, Hashable, CaseIterable {
    case all, series, movies, live

    var title: String {
        switch self {
        case .all: "Home"
        case .series: "TV Shows"
        case .movies: "Movies"
        case .live: "Live"
        }
    }

    var kind: TitleKind? {
        switch self {
        case .all, .live: nil
        case .series: .series
        case .movies: .movie
        }
    }

    func includes(_ t: Title) -> Bool { kind.map { t.kind == $0 } ?? true }
}

struct HomeRow: Identifiable, Equatable {
    enum Style: String, Codable { case poster, landscape, topTen }
    let id: String
    let title: String
    var titles: [Title]
    var style: Style = .poster
    var genre: (Genre, TitleKind)?
    /// An add-on's catalog: its See All page.
    var addonCatalog: ResolvedCatalog?
    /// A pinned MDBList or Trakt custom list: its See All page and source badge.
    var externalList: PinnedExternalList?
    /// Top Picks: why each title is there, shown on its card.
    var reasons: [MediaKey: String] = [:]

    /// Written out because `genre` is a tuple. Lets a reload that brings back
    /// the same rows skip the write, and the redraw of every shelf with it.
    static func == (a: HomeRow, b: HomeRow) -> Bool {
        a.id == b.id && a.title == b.title && a.titles == b.titles && a.style == b.style
            && a.genre?.0 == b.genre?.0 && a.genre?.1 == b.genre?.1
            && a.addonCatalog == b.addonCatalog && a.externalList == b.externalList
            && a.reasons == b.reasons
    }
}

extension HomeRow {
    /// An editorial row as saved in the profile's file (`PersonalHomeSnapshot.Catalogue`).
    init(saved r: PersonalHomeSnapshot.Catalogue.Row) {
        self.init(id: r.id, title: r.title, titles: r.titles, style: r.style,
                  genre: r.genre.flatMap { g in r.genreKind.map { (g, $0) } })
    }
}

@Observable
@MainActor
final class HomeModel {
    var hero: Title?
    /// Trending titles the hero can be, in order: Not Interested on the hero moves it on.
    private(set) var heroCandidates: [Title] = []
    var continueWatching: [WatchEntry] = []
    var myList: [Title] = []
    var availableNow: [Title] = []
    /// The editorial rows (TMDB's lists and genres), in today's order.
    var rows: [HomeRow] = []
    /// Rows from your add-ons' own catalogs, after the editorial ones.
    var addonRows: [HomeRow] = []
    /// Rows from pinned MDBList and Trakt custom lists.
    var externalListRows: [HomeRow] = []
    /// Personal rows, from the profile's file at once, then rebuilt when stale.
    var topPicks: [ScoredPick] = []
    var because: [BecauseRow] = []
    /// The profile's Not Interested titles, left out of every row.
    var hidden: Set<MediaKey> = []
    var catalogError: Error?
    var isLoading = true
    private(set) var category: HomeCategory = .all
    @ObservationIgnored private var snapshot = PersonalHomeSnapshot()
    /// The library revision the library rows were last read at, so a full
    /// load doesn't also run the library-only reload after it.
    @ObservationIgnored private var libraryRevision: Int?
    /// The same for the sources: a source change (a magnet added, a rescan)
    /// reloads only the rows read from them, not the whole page.
    @ObservationIgnored private var sourcesRevision: Int?
    /// The add-on catalogs the add-on rows were last read from. The add-on
    /// settings and the debrid key bump `sourcesRevision` too; their rows are
    /// read again only when these change.
    @ObservationIgnored private var shownAddonCatalogs: [ResolvedCatalog]?
    /// The genre list the genre rows were picked from, kept in the profile's file.
    @ObservationIgnored private var catalogueGenres: [Genre] = []
    /// Counts full loads, so one that was overtaken (pull to refresh, then
    /// the Movies chip) can't write its rows over the newer one's.
    @ObservationIgnored private var generation = 0
    /// Counts Ready to Play / add-on row reloads separately, so a source change
    /// during a full load (including launch's bootstrap finishing) can't be
    /// overwritten by the earlier load's slower source read.
    @ObservationIgnored private var sourceGeneration = 0
    /// The same for the add-on rows, kept apart because a library change reloads
    /// Ready to Play but not them: sharing one count would drop a full load's
    /// add-on rows with nothing reading them again.
    @ObservationIgnored private var addonGeneration = 0
    /// Separate revision and generation for pinned MDBList / Trakt external list rows.
    @ObservationIgnored private var externalListsRevision: Int?
    @ObservationIgnored private var externalListGeneration = 0
    /// What the last full load that worked was built from, so coming back
    /// from a title page doesn't load the whole page again.
    @ObservationIgnored private var loaded = PageLoadMemory<LoadKey>()

    /// Everything a full load depends on but the library and the sources
    /// (they have their own, lighter reloads) and Not Interested (applied
    /// without a load).
    struct LoadKey: Hashable, Sendable {
        let category: HomeCategory
        let profileID: String
        let live: Bool
        let tasteRows: Bool
        let minimumPickRating: Double
        let contentFilter: ContentFilter?
    }

    /// What the personal rows are built from, read once per load (all local).
    struct Plan: Sendable {
        let history: HomeHistory
        let fingerprint: String
        /// Rows from the file that are still good (same history, under 6 hours old).
        let fresh: PersonalHomeSnapshot.Rows?
        /// Older rows to show while new ones are built.
        let stale: PersonalHomeSnapshot.Rows?
        let affinity: [Int: Double]
        let profile: TasteProfile
        let signals: [TasteSignals.Signal]
        let learnedWeights: LearnedWeights
        let enoughHistory: Bool
        var needsRebuild: Bool { fresh == nil && enoughHistory }
    }

    /// The whole page. `force` (pull to refresh, Try Again, back online) loads
    /// even when nothing it's built from has changed; without it, coming back
    /// to Home within `PageLoadMemory.maxAge` keeps the page as it is.
    func load(_ app: AppModel, category: HomeCategory, force: Bool = false) async {
        let key = LoadKey(category: category, profileID: app.currentProfileID,
                          live: app.catalogMode == .live, tasteRows: app.featureSwitches.tasteRows,
                          minimumPickRating: app.featureSwitches.minimumPickRating,
                          contentFilter: app.currentProfile.contentFilter)
        if !force, loaded.isCurrent(key) { return }
        loaded.forget()
        generation += 1
        let gen = generation
        sourceGeneration += 1
        let sourceGen = sourceGeneration
        addonGeneration += 1
        let addonGen = addonGeneration
        externalListGeneration += 1
        let listGen = externalListGeneration
        if category != self.category { rows = []; addonRows = []; externalListRows = []; hero = nil; topPicks = []; because = []; isLoading = true }
        // A first load cancelled on the way to a title page left nothing: the skeleton shows again.
        if rows.isEmpty { isLoading = true }
        self.category = category
        catalogError = nil
        update(\.hidden, app.hiddenKeys())
        let started = ContinuousClock.now
        let profileID = app.currentProfileID
        libraryRevision = app.libraryRevision
        sourcesRevision = app.sourcesRevision
        externalListsRevision = app.externalLists.revision
        snapshot = await app.personalHome.load(profileID: profileID) ?? PersonalHomeSnapshot()
        let context = Self.catalogueContext(app)
        let saved = snapshot.catalogues?[category.rawValue].flatMap { $0.context == context ? $0 : nil }
        // A cold page: the hero and rows from the last launch at once, replaced as today's land.
        if isCurrent(gen), rows.isEmpty, let saved {
            rows = saved.rows.map(HomeRow.init(saved:))
            heroCandidates = saved.heroCandidates
            if hero == nil { hero = saved.hero }
        }
        let savedGenres = saved?.genres
        let plan = Task { await self.makePlan(app, category: category) }
        async let library: Void = loadLibrary(app, plan: plan, generation: gen)
        // Ready to Play isn't waited for below: a slow server mustn't hold up the
        // end of the load (and the profile's file being saved).
        async let available: Void = loadAvailable(app, generation: gen, sourceGeneration: sourceGen)
        async let catalog: Void = loadCatalog(app, plan: plan, generation: gen, savedGenres: savedGenres)
        async let personal: Void = loadBecauseYouWatched(app, plan: plan, generation: gen)
        async let addon: Void = loadAddonRows(app, generation: gen, addonGeneration: addonGen)
        async let external: Void = loadExternalListRows(app, generation: gen, listGeneration: listGen)
        _ = await (library, catalog, personal, addon, external)
        guard isCurrent(gen) else { return }
        await saveSnapshot(app, plan: await plan.value, profileID: profileID, context: context)
        guard isCurrent(gen) else { return }
        isLoading = false
        if catalogError == nil { loaded.remember(key) }
        Log.metadata.info("Home loaded (\(String(describing: category), privacy: .public)) in \(String(describing: ContinuousClock.now - started), privacy: .public)")
        await available
        // No catalogue: your own titles can still lead the page.
        if isCurrent(gen), catalogError != nil, hero == nil { hero = availableNow.first }
    }

    /// What the saved catalogue rows depend on besides the profile and category:
    /// rows saved under another catalogue, maturity limit or taste setting aren't shown.
    private static func catalogueContext(_ app: AppModel) -> String {
        "\(app.catalogMode)|\(contentFilterKey(app))|\(app.featureSwitches.tasteRows)"
    }

    private static func contentFilterKey(_ app: AppModel) -> String {
        app.currentProfile.contentFilter.map { String(describing: $0) } ?? "none"
    }

    /// After a source change (a magnet added, a server removed, a rescan, the
    /// add-on settings): Ready to Play, and the add-on rows if their catalogs
    /// changed. The catalogue and the personal rows don't depend on sources.
    func reloadSourceRows(_ app: AppModel) async {
        // nil: the first full load hasn't started, and it reads these rows itself.
        guard let seen = sourcesRevision, seen != app.sourcesRevision else { return }
        sourcesRevision = app.sourcesRevision
        // Not a new generation, as with the library rows, but its own source
        // generation so an earlier full load's source read can't overwrite this one.
        let gen = generation
        sourceGeneration += 1
        let sourceGen = sourceGeneration
        async let available: Void = loadAvailable(app, generation: gen, sourceGeneration: sourceGen)
        if app.homeCatalogs() != shownAddonCatalogs {
            addonGeneration += 1
            await loadAddonRows(app, generation: gen, addonGeneration: addonGeneration)
        }
        await available
        // Cancelled on the way to another page, so nothing was written: read again on the way back.
        if Task.isCancelled, gen == generation { sourcesRevision = seen }
    }

    /// Reloads only pinned MDBList & Trakt external list rows when lists are pinned or unpinned.
    func reloadExternalListRows(_ app: AppModel) async {
        guard let seen = externalListsRevision, seen != app.externalLists.revision else { return }
        externalListsRevision = app.externalLists.revision
        let gen = generation
        externalListGeneration += 1
        await loadExternalListRows(app, generation: gen, listGeneration: externalListGeneration)
        if Task.isCancelled, gen == generation { externalListsRevision = seen }
    }

    /// Whether a load's results may still be shown: no newer full load has
    /// started, and its task wasn't cancelled (leaving for a title page, or
    /// the category changing). A cancelled load's requests fail, and writing
    /// their empty results would blank rows that were fine.
    private func isCurrent(_ gen: Int) -> Bool { gen == generation && !Task.isCancelled }

    private func isCurrentSource(_ gen: Int, _ sourceGen: Int) -> Bool {
        isCurrent(gen) && sourceGen == sourceGeneration
    }

    /// Writes only a changed value: every write to an observed property
    /// redraws the page and all its shelves, even when it's the same.
    private func update<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<HomeModel, T>, _ value: T) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// After a library change (watching, My List, a download): only the rows
    /// read from the library. The catalogue and the personal rows stay as
    /// they are until the next full load (catalogue, category or profile
    /// change, or pull to refresh).
    func reloadLibraryRows(_ app: AppModel) async {
        // nil: the first full load hasn't started, and it reads these rows itself.
        guard let seen = libraryRevision, seen != app.libraryRevision else { return }
        libraryRevision = app.libraryRevision
        // Not a new generation: it mustn't stop a full load's catalogue
        // landing, but a full load started after it supersedes its rows.
        let gen = generation
        sourceGeneration += 1
        let sourceGen = sourceGeneration
        let store = app.store
        let ratings = app.ratingEntries()
        let history = Task { HomeHistory(records: (try? await store.recent(limit: 400)) ?? [], ratings: ratings) }
        async let library: Void = loadLibrary(app, history: history, generation: gen)
        async let available: Void = loadAvailable(app, generation: gen, sourceGeneration: sourceGen)
        _ = await (library, available)
        // Cancelled on the way to another page, so nothing was written: read again on the way back.
        if Task.isCancelled, gen == generation { libraryRevision = seen }
    }

    /// Reads history and ratings, and the profile's file; works out taste only
    /// when the rows need building again.
    private func makePlan(_ app: AppModel, category: HomeCategory) async -> Plan {
        let store = app.store
        let now = Date()
        let records = (try? await store.recent(limit: 400)) ?? []
        let watchlistTitles = (try? await store.watchlist()) ?? []
        let watchlist = watchlistTitles.map { TasteSignals.WatchlistEntry(key: $0.key) }
        let notInterested = app.hiddenKeys()
        let history = HomeHistory(
            records: records,
            ratings: app.ratingEntries(),
            watchlist: watchlist,
            notInterested: notInterested,
            tasteRows: app.featureSwitches.tasteRows,
            now: now
        )
        // Top Picks saved under another Minimum Rating for Picks or maturity filter aren't reused.
        let fingerprint = history.fingerprint(category, contentFilter: app.currentProfile.contentFilter)
            + "|\(app.featureSwitches.minimumPickRating)"
        let fresh = snapshot.freshRows(category.rawValue, fingerprint: fingerprint, now: now)
        let enough = history.allowsPersonalRows
        var affinity: [Int: Double] = [:]
        var profile = TasteProfile()
        var signals: [TasteSignals.Signal] = []
        var learnedWeights = LearnedWeights.defaultPrior
        if let fresh {
            // The file's genre order stands in for the taste it came from.
            for (i, g) in fresh.genreOrder.enumerated() { affinity[g] = Double(fresh.genreOrder.count - i) }
            profile.genres = affinity
        } else if enough {
            signals = history.signals.extract(now: now)
            var keys = history.watched.prefix(60).map(\.key)
            var seenKeys = Set(keys)
            for k in history.ratings.keys where seenKeys.insert(k).inserted && (k.isMovie || k.isSeries) {
                keys.append(k)
                if keys.count >= 100 { break }
            }
            for item in watchlist where seenKeys.insert(item.key).inserted {
                keys.append(item.key)
                if keys.count >= 130 { break }
            }
            for k in notInterested where seenKeys.insert(k).inserted {
                keys.append(k)
                if keys.count >= 160 { break }
            }
            let storedTitles = (try? await store.titles(for: keys)) ?? [:]
            let traits = await app.cachedTraits(for: keys)
            let computed = await Task.detached(priority: .userInitiated) { [signals, storedTitles, traits, now] in
                let prof = TasteSignals.buildProfile(from: signals, traits: traits, now: now)
                let weights = TasteWeightLearner.learn(signals: signals, titles: storedTitles, traits: traits, now: now)
                return (prof, weights)
            }.value
            profile = computed.0
            learnedWeights = computed.1
            affinity = profile.genres
        }
        return Plan(history: history, fingerprint: fingerprint, fresh: fresh,
                    stale: fresh == nil ? snapshot.rows[category.rawValue] : nil,
                    affinity: affinity, profile: profile, signals: signals,
                    learnedWeights: learnedWeights, enoughHistory: enough)
    }

    /// Continue Watching (one row that moves on to the next episode) and My
    /// List. Each entry's title is looked up side by side (a cache miss is a
    /// catalogue request each). A row whose read fails keeps what it showed
    /// rather than vanishing (it's the local library, so that's rare).
    func loadLibrary(_ app: AppModel, plan: Task<Plan, Never>, generation gen: Int) async {
        await loadLibrary(app, history: Task { await plan.value.history }, generation: gen)
    }

    private func loadLibrary(_ app: AppModel, history: Task<HomeHistory, Never>, generation gen: Int) async {
        let progressRead = try? await app.watchingProgress(limit: 20)
        if let progress = progressRead {
            let held = Set(app.heldShows.map(\.key))
            let records = await history.value.records.filter { !held.contains($0.key.seriesKey ?? $0.key) }
            let now = Date()
            var shows: [MediaKey] = []
            for p in records where now.timeIntervalSince(p.updatedAt) <= ContinueWatchingRules.nextUpWindow {
                if let s = p.key.seriesKey, !shows.contains(s) { shows.append(s) }
                if shows.count >= 30 { break }
            }
            let info = await app.showInfo(for: shows)
            let entries = ContinueWatchingRules.build(inProgress: progress, recent: records, shows: info,
                                                      announced: app.features.tracker.notified, now: now)
            let titles = await app.titles(for: entries.map { $0.progress.key.seriesKey ?? $0.progress.key })
            guard isCurrent(gen) else { return }
            let shown: [WatchEntry] = zip(entries, titles).compactMap { e, t in
                t.flatMap { category.includes($0) ? WatchEntry(progress: e.progress, title: $0, next: e.next) : nil }
            }
            update(\.continueWatching, shown)
        }
        if let list = try? await app.store.watchlist(), isCurrent(gen) { update(\.myList, list.filter(category.includes)) }
    }

    /// Ready to Play, from your sources. A source that can't be reached
    /// (a media server while offline), or doesn't answer in time, keeps its
    /// titles from the last load.
    func loadAvailable(_ app: AppModel, generation gen: Int, sourceGeneration sourceGen: Int? = nil) async {
        let sources = await app.registry.enabled(with: .play)
        // Every source at once, each for no longer than its `answersWithin` (as My
        // Library asks them): asked in turn, one offline server held the row up for
        // its whole 20 s timeout. Past the limit its answer is dropped (nil).
        let answers = await withTaskGroup(of: (Int, [MediaVariant]?).self) { group in
            for (i, source) in sources.enumerated() {
                group.addTask {
                    let limit = source.answersWithin ?? SourceCatalogResults.defaultLimit
                    return (i, await Deadline.value(within: limit) { try? await source.catalog() })
                }
            }
            var out = [[MediaVariant]?](repeating: nil, count: sources.count)
            for await (i, variants) in group { out[i] = variants }
            return out
        }
        var keys: [MediaKey] = []
        var seen = Set<MediaKey>()
        // In the sources' order, as before.
        for variants in answers {
            for v in variants ?? [] {
                if let k = v.mediaKey?.seriesKey ?? v.mediaKey, seen.insert(k).inserted { keys.append(k) }
            }
        }
        let anyFailed = answers.contains { $0 == nil }
        let titles = await app.titles(for: keys).compactMap { $0 }.filter(category.includes)
        guard sourceGen.map({ isCurrentSource(gen, $0) }) ?? isCurrent(gen) else { return }
        if anyFailed {
            // Keep what was there and add anything new.
            let kept = availableNow.filter(category.includes)
            update(\.availableNow, kept + titles.filter { t in !kept.contains { $0.key == t.key } })
        } else {
            update(\.availableNow, titles)
        }
    }

    func loadCatalog(_ app: AppModel, plan planTask: Task<Plan, Never>, generation gen: Int, savedGenres: [Genre]? = nil) async {
        let m = app.metadata
        let category = category
        let kind = category.kind ?? .movie
        // A slow genre list falls back to the one saved last launch, or (TMDB) the fixed rows' genres.
        let fallbackGenres = savedGenres ?? (app.catalogMode == .live ? GenreRowOrder.fallback : [])
        do {
            // Each list on its own: one failed request costs a row, not the whole page.
            async let trending = Self.attempt { try await m.list(.trending, page: 1) }
            async let movies = Self.attempt { try await m.list(.popularMovies, page: 1) }
            async let series = Self.attempt { try await m.list(.popularSeries, page: 1) }
            async let topRated = Self.attempt { try await m.list(.topRated, page: 1) }
            // The genre rows start alongside the lists, not after them: they only
            // need the genre list and your taste.
            async let genreWork = Self.genreRows(m, kind: kind, count: category == .all ? 3 : 4, plan: planTask,
                                                 fallback: fallbackGenres)
            let (rt, rmv, rsr, rtr) = await (trending, movies, series, topRated)
            let lists = [rt, rmv, rsr, rtr]
            if let firstError = lists.compactMap(\.failure).first, lists.allSatisfy({ $0.failure != nil }) {
                throw firstError
            }
            let plan = await planTask.value
            guard isCurrent(gen) else { return }
            // Discovery rows leave out what you've watched or rated Not for Me (Top 10s keep their ranks).
            let seen = plan.history.discoveryExcluded
            let fresh = { (items: [Title]) in items.filter { !seen.contains($0.key) } }
            let empty = Page<Title>(items: [], page: 1, totalPages: 1)
            let t = (try? rt.get()) ?? empty, mv = (try? rmv.get()) ?? empty
            let sr = (try? rsr.get()) ?? empty, tr = (try? rtr.get()) ?? empty
            let trendingHere = t.items.filter(category.includes)
            // The hero stays editorial: trending, skipping what you've watched.
            let heroPool = fresh(trendingHere).isEmpty ? trendingHere : fresh(trendingHere)
            var candidates = heroPool.filter { $0.backdrop != nil } + heroPool.filter { $0.backdrop == nil }
            if candidates.isEmpty { candidates = Array((category == .movies ? mv.items : sr.items).prefix(1)) }
            update(\.heroCandidates, candidates)
            update(\.hero, candidates.first { !hidden.contains($0.key) } ?? candidates.first)

            let topShows = HomeRow(id: "top-series", title: "Top 10 TV Shows Today", titles: Array(sr.items.prefix(10)), style: .topTen)
            let topMovies = HomeRow(id: "top-movies", title: "Top 10 Movies Today", titles: Array(mv.items.prefix(10)), style: .topTen)
            var built: [HomeRow]
            switch category {
            case .all:
                built = [
                    HomeRow(id: "trending", title: "Trending Now", titles: fresh(t.items)),
                    topShows,
                    HomeRow(id: "movies", title: "Popular Movies", titles: fresh(mv.items)),
                    HomeRow(id: "series", title: "Bingeworthy Series", titles: fresh(sr.items), style: .landscape),
                    topMovies,
                    HomeRow(id: "acclaimed", title: "Critically Acclaimed", titles: fresh(tr.items)),
                ]
            case .movies:
                built = [
                    topMovies,
                    HomeRow(id: "movies", title: "Popular Movies", titles: fresh(mv.items)),
                    HomeRow(id: "trending", title: "Trending Movies", titles: fresh(trendingHere), style: .landscape),
                    HomeRow(id: "acclaimed", title: "Critically Acclaimed Movies", titles: fresh(tr.items.filter(category.includes))),
                ]
            case .series:
                built = [
                    topShows,
                    HomeRow(id: "series", title: "Popular TV Shows", titles: fresh(sr.items)),
                    HomeRow(id: "trending", title: "Trending Shows", titles: fresh(trendingHere), style: .landscape),
                    HomeRow(id: "acclaimed", title: "Critically Acclaimed Shows", titles: fresh(tr.items.filter(category.includes))),
                ]
            case .live:
                built = []
            }
            built.removeAll { $0.titles.isEmpty }
            // The first time, these show while the genre rows load. Rows already
            // on screen stay until the full set replaces them, so a reload doesn't
            // take the genre rows away and bring them back.
            if rows.isEmpty { rows = Self.withoutRepeats(built) }

            let (listed, genreRows) = await genreWork
            let g = listed ?? fallbackGenres
            let unseenGenreRows = genreRows.compactMap { row -> HomeRow? in
                var r = row
                r.titles = fresh(row.titles)
                return r.titles.isEmpty ? nil : r
            }
            guard isCurrent(gen) else { return }
            // Persist only a real genre list (or keep the saved one), never the 6-item fallback.
            if let listed { catalogueGenres = listed } else if let savedGenres { catalogueGenres = savedGenres }
            update(\.rows, Self.withoutRepeats(built + unseenGenreRows))

            // Top Picks: multi-channel candidate pool scored off the main actor by the 4-stage Recommendation Engine.
            if plan.needsRebuild {
                let now = Date()
                let filterKey = Self.contentFilterKey(app)
                let contentFilter = app.currentProfile.contentFilter
                let tItems = t.items.filter(category.includes)
                let mvItems = mv.items.filter(category.includes)
                let srItems = sr.items.filter(category.includes)
                let trItems = tr.items.filter(category.includes)
                let genreItems = genreRows.flatMap(\.titles).filter(category.includes)

                // Gather cached & collaborative recommendations via CollaborativeSeeder.
                // Seeds already handled by `loadBecauseYouWatched` reuse cached snapshot recs;
                // additional loved seeds fetch from TMDB `/recommendations` via `CachedMetadataProvider`.
                let collabSeeds = CollaborativeSeeder.selectSeeds(from: plan.signals, limit: 4, now: now)
                let becauseSet = Set(plan.history.seeds)
                var cachedRecs: [MediaKey: [Title]] = [:]
                var seedsToRun: [(title: Title, weight: Double, loved: Bool)] = []
                if !collabSeeds.isEmpty {
                    let storedSeeds = (try? await app.store.titles(for: collabSeeds.map(\.key))) ?? [:]
                    for s in collabSeeds {
                        guard let seedTitle = storedSeeds[s.key] else { continue }
                        if let hit = snapshot.freshRecommendations(for: s.key, filterKey: filterKey, now: now) {
                            let allowed = hit.filter { t in
                                category.includes(t) && (contentFilter?.allows(t, certification: nil) ?? true)
                            }
                            cachedRecs[s.key] = allowed
                            seedsToRun.append((title: seedTitle, weight: s.weight, loved: s.loved))
                        } else if !becauseSet.contains(s.key) {
                            seedsToRun.append((title: seedTitle, weight: s.weight, loved: s.loved))
                        }
                    }
                }

                var pool = CandidatePool()
                let newlyFetchedRecs = await CollaborativeSeeder.seed(
                    into: &pool,
                    seeds: seedsToRun,
                    metadata: app.metadata,
                    cached: cachedRecs
                )
                for (seedKey, recs) in newlyFetchedRecs {
                    snapshot.recommendations[seedKey.rawValue] = .init(fetchedAt: now, titles: recs, filterKey: filterKey)
                }

                // Attach locally cached traits (directors, cast, keywords, runtime, language) to every candidate.
                let allCandidateKeys = Array(Set(
                    (tItems + mvItems + srItems + trItems + genreItems + pool.allTitles).map(\.key)
                ))
                let candidateTraits = await app.cachedTraits(for: allCandidateKeys)
                // Re-attach traits to collaborative items already in pool, then add catalog channels with traits.
                if !candidateTraits.isEmpty {
                    var enriched = CandidatePool()
                    for item in pool.allCandidates {
                        for ch in item.channels {
                            enriched.add([item.title], channel: ch, traits: candidateTraits)
                        }
                    }
                    pool = enriched
                }
                pool.add(tItems, channel: .catalog(.trending), traits: candidateTraits)
                pool.add(mvItems, channel: .catalog(.popular), traits: candidateTraits)
                pool.add(srItems, channel: .catalog(.popular), traits: candidateTraits)
                pool.add(trItems, channel: .catalog(.topRated), traits: candidateTraits)
                pool.add(genreItems, channel: .catalog(.genreDiscover), traits: candidateTraits)

                let started = plan.history.records.filter { $0.position > 0 || $0.isCompleted }.map { $0.key.seriesKey ?? $0.key }
                let excluded = seen.union(started).union(hidden)
                let names = Dictionary(g.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                let minimum = app.featureSwitches.minimumPickRating
                let dailySeed = DailySeed.make(profileID: app.currentProfileID, now: now)
                let config = RecommendationRanker.Config(weights: plan.learnedWeights)
                let profile = plan.profile
                let finalPool = pool
                let scored = await Task.detached(priority: .userInitiated) {
                    RecommendationRanker.rank(
                        pool: finalPool,
                        profile: profile,
                        excluded: excluded,
                        genreNames: names,
                        now: now,
                        minimumRating: minimum > 0 ? minimum : nil,
                        seed: dailySeed,
                        config: config
                    )
                }.value
                guard isCurrent(gen) else { return }
                update(\.topPicks, scored.count >= TopPicks.minimumPicks ? scored : [])
            } else if !plan.enoughHistory {
                update(\.topPicks, [])
            }
            try? await app.store.store(t.items + mv.items + sr.items)
        } catch {
            // Every list failing because the load was cancelled (or overtaken)
            // isn't a catalogue problem: no error card, and the next load decides.
            guard isCurrent(gen), !(error is CancellationError) else { return }
            catalogError = error
            if hero == nil { hero = availableNow.first }
        }
    }

    /// A few genre rows, fetched concurrently and dropped if empty: your
    /// strongest genres first, then the usual ones (as many as before). Also
    /// returns the genre list they were picked from. Off the main actor: it
    /// runs alongside the lists.
    nonisolated private static func genreRows(_ m: any MetadataProvider, kind: TitleKind, count: Int,
                                              plan: Task<Plan, Never>, fallback: [Genre]) async -> ([Genre]?, [HomeRow]) {
        // Kept for a day, so usually instant; cold, a slow list mustn't hold the rows up.
        // Past the wait the request goes on, filling the cache for next time.
        let listed = await Deadline.value(within: 1.5) { try? await m.genres() }
        let genres = listed ?? fallback
        let affinity = await plan.value.affinity
        let picks = GenreRowOrder.pick(available: genres, affinity: affinity, kind: kind, count: count)
        let rows = await withTaskGroup(of: (Int, HomeRow?).self) { group in
            for (i, genre) in picks.enumerated() {
                group.addTask {
                    let page = try? await m.discover(genre: genre, kind: kind, page: 1)
                    guard let items = page?.items, !items.isEmpty else { return (i, nil) }
                    let name = kind == .series ? "\(genre.name) Shows" : "\(genre.name) Movies"
                    return (i, HomeRow(id: "genre-\(genre.id)", title: name, titles: items, genre: (genre, kind)))
                }
            }
            var out: [(Int, HomeRow?)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        return (listed, rows)
    }

    /// Your add-ons' catalogs, each on its own: one that fails or comes back
    /// empty (for this category) costs only its row. Their titles are saved
    /// like the editorial rows', so a TMDB-keyed one opens with Cinemeta too.
    func loadAddonRows(_ app: AppModel, generation gen: Int, addonGeneration addonGen: Int? = nil) async {
        await app.readMissingAddonCatalogs()
        let all = app.homeCatalogs()
        let catalogs = all.filter { c in category.kind.map { ($0 == .movie) == c.catalog.isMovie } ?? true }
        let current = { self.isCurrent(gen) && addonGen.map { $0 == self.addonGeneration } ?? true }
        guard !catalogs.isEmpty else {
            if current() { update(\.addonRows, []); shownAddonCatalogs = all }
            return
        }
        let reader = app.addonCatalogs
        let category = category
        let pages = await concurrentMap(catalogs, limit: 4) { c in
            try? await reader.page(c, limit: AddonCatalogReader.rowLength).items.filter(category.includes)
        }
        let built = zip(catalogs, pages).compactMap { c, titles -> HomeRow? in
            guard let titles, !titles.isEmpty else { return nil }
            return HomeRow(id: "addon-\(c.id)", title: c.catalog.name, titles: titles, addonCatalog: c)
        }
        // Cancelled, every page comes back nil: keep the rows rather than blank them.
        guard current() else { return }
        update(\.addonRows, built)
        shownAddonCatalogs = all
        try? await app.store.store(built.flatMap(\.titles))
    }

    /// Pinned MDBList and Trakt custom lists, each fetched independently so one
    /// failing list doesn't block the others.
    func loadExternalListRows(_ app: AppModel, generation gen: Int, listGeneration listGen: Int? = nil) async {
        let pinned = app.externalLists.pinned
        let current = { self.isCurrent(gen) && listGen.map { $0 == self.externalListGeneration } ?? true }
        guard !pinned.isEmpty else {
            if current() { update(\.externalListRows, []) }
            return
        }
        let reader = app.externalListReader
        let category = category
        let results = await concurrentMap(pinned, limit: 4) { list in
            try? await reader.titles(for: list, limit: ExternalListReader.rowLength).filter(category.includes)
        }
        let built = zip(pinned, results).compactMap { list, titles -> HomeRow? in
            guard let titles, !titles.isEmpty else { return nil }
            return HomeRow(id: list.id, title: list.title, titles: titles, externalList: list)
        }
        guard current() else { return }
        update(\.externalListRows, built)
        try? await app.store.store(built.flatMap(\.titles))
    }

    /// "Because You Watched" your two most recent titles: TMDB's
    /// recommendations, which come with a title's detail (so usually from
    /// memory or the profile's file), minus what you've watched or hidden.
    func loadBecauseYouWatched(_ app: AppModel, plan planTask: Task<Plan, Never>, generation gen: Int) async {
        let plan = await planTask.value
        guard isCurrent(gen) else { return }
        guard plan.enoughHistory else { update(\.topPicks, []); update(\.because, []); return }
        // The file's rows at once; new ones replace them below if they're stale.
        if let rows = plan.fresh ?? plan.stale {
            if topPicks.isEmpty || plan.fresh != nil { update(\.topPicks, rows.topPicks) }
            update(\.because, rows.because)
        }
        guard plan.needsRebuild else { return }
        let now = Date()
        let filterKey = Self.contentFilterKey(app)
        let contentFilter = app.currentProfile.contentFilter
        let seeds = plan.history.seeds
        let seedTitles = await app.titles(for: seeds)
        let cached = seeds.map { snapshot.freshRecommendations(for: $0, filterKey: filterKey, now: now) }
        let m = app.metadata
        let fetched: [[Title]?] = await concurrentMap(Array(zip(seeds, cached))) { pair in
            if let cached = pair.1 { return cached }
            return try? await m.detail(for: pair.0).related
        }
        let excluded = plan.history.discoveryExcluded.union(hidden)
        var shown = Set<MediaKey>()
        var built: [BecauseRow] = []
        for (i, seed) in seeds.enumerated() {
            guard let recs = fetched[i], let seedTitle = seedTitles[i] else { continue }
            if cached[i] == nil { snapshot.recommendations[seed.rawValue] = .init(fetchedAt: now, titles: recs, filterKey: filterKey) }
            let titles = recs.filter {
                $0.key != seed && !excluded.contains($0.key) && !shown.contains($0.key) && !seeds.contains($0.key)
                    && (contentFilter?.allows($0, certification: nil) ?? true)
            }
            guard titles.count >= 3 else { continue }
            shown.formUnion(titles.map(\.key))
            built.append(BecauseRow(seed: seedTitle, titles: titles))
        }
        guard isCurrent(gen) else { return }
        update(\.because, built)
    }

    /// Keeps freshly built rows in the profile's file: the personal rows, and
    /// the hero and editorial rows for the next cold launch. Not after a failed
    /// catalogue (Top Picks would be empty for the wrong reason, and the rows
    /// on screen are the old ones). Written only when something changed.
    private func saveSnapshot(_ app: AppModel, plan: Plan, profileID: String, context: String) async {
        guard catalogError == nil, !rows.isEmpty else { return }
        var changed = false
        if plan.needsRebuild {
            let order = plan.affinity.filter { $0.value > 0 }.sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }.map(\.key)
            snapshot.rows[category.rawValue] = .init(fingerprint: plan.fingerprint, builtAt: .now, topPicks: topPicks,
                                                     because: because, genreOrder: order)
            changed = true
        }
        let perRow = PersonalHomeSnapshot.Catalogue.titlesPerRow
        let catalogue = PersonalHomeSnapshot.Catalogue(
            context: context, savedAt: .now, hero: hero, heroCandidates: Array(heroCandidates.prefix(6)),
            rows: rows.map { r in
                PersonalHomeSnapshot.Catalogue.Row(id: r.id, title: r.title, titles: Array(r.titles.prefix(perRow)),
                                                   style: r.style, genre: r.genre?.0, genreKind: r.genre?.1)
            },
            genres: catalogueGenres)
        if snapshot.catalogues?[category.rawValue].map({ !$0.sameContent(as: catalogue) }) ?? true {
            snapshot.catalogues = (snapshot.catalogues ?? [:]).merging([category.rawValue: catalogue]) { _, new in new }
            changed = true
        }
        guard changed else { return }
        snapshot.prune(now: .now)
        await app.personalHome.save(snapshot, profileID: profileID)
    }

    /// The personal rows as they're shown, for this category.
    func personalRows(_ profile: Profile) -> [HomeRow] {
        var out: [HomeRow] = []
        let picks = topPicks.filter { category.includes($0.title) }
        if picks.count >= TopPicks.minimumPicks {
            out.append(HomeRow(id: "top-picks", title: HomeRowTitles.topPicks(profile), titles: picks.map(\.title), style: .landscape,
                               reasons: Dictionary(picks.map { ($0.title.key, $0.reason) }, uniquingKeysWith: { a, _ in a })))
        }
        for b in because {
            let titles = b.titles.filter(category.includes)
            if titles.count >= 3 {
                out.append(HomeRow(id: "because-\(b.seed.key.rawValue)", title: HomeRowTitles.becauseYouWatched(b.seed.name), titles: titles))
            }
        }
        return out
    }

    /// Editorial and personal rows taking turns, minus hidden titles.
    func visibleRows(_ profile: Profile) -> [HomeRow] {
        HomeLayout.hiding(hidden, from: HomeLayout.interleave(editorial: rows + addonRows, personal: personalRows(profile)))
    }

    /// The hero, moved on to the next trending title if it was hidden.
    var visibleHero: Title? {
        guard let hero, hidden.contains(hero.key) else { return hero }
        return heroCandidates.first { !hidden.contains($0.key) } ?? hero
    }

    /// The lists overlap (Popular Movies starts with Top 10 Movies; with
    /// Cinemeta the same few titles fill most rows), so each title appears
    /// once: the first row and the Top 10 rows stay as they are, later rows
    /// drop titles already shown in those or above them, and a row left with
    /// fewer than `minimum` goes.
    static func withoutRepeats(_ rows: [HomeRow], minimum: Int = 5) -> [HomeRow] {
        let kept = rows.prefix(1) + rows.dropFirst().filter { $0.style == .topTen }
        var seen = Set(kept.flatMap { $0.titles.map(\.key) })
        var out: [HomeRow] = []
        for (i, row) in rows.enumerated() {
            guard i > 0, row.style != .topTen else { out.append(row); continue }
            let fresh = row.titles.filter { !seen.contains($0.key) }
            guard fresh.count == row.titles.count || fresh.count >= minimum else { continue }
            seen.formUnion(fresh.map(\.key))
            out.append(HomeRow(id: row.id, title: row.title, titles: fresh, style: row.style, genre: row.genre))
        }
        return out
    }

    private static func attempt<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let e) = self { e } else { nil } }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isDownloaded) private var isDownloaded
    var category: HomeCategory = .all
    @State private var model = HomeModel()
    @Environment(\.pushRoute) private var pushRoute
    @Environment(\.openSettingsPage) private var openSettingsPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SetupFlow.cardClosedKey) private var setupCardClosed = false

    /// Finish Setting Up (it replaced the welcome card): on Home's everything
    /// view until it's closed or everything is done (SetupChecklistViews.swift).
    private var showsFirstRunCard: Bool {
        category == .all && SetupChecklistCard.isShown(closed: setupCardClosed)
    }

    /// The TV's overscan margins for the hero's picture; none elsewhere.
    private static func tvSides(_ geo: GeometryProxy) -> (leading: CGFloat, trailing: CGFloat) {
        #if os(tvOS)
        (geo.safeAreaInsets.leading, geo.safeAreaInsets.trailing)
        #else
        (0, 0)
        #endif
    }

    var body: some View {
        if category == .live {
            LiveView(embedded: true)
        } else {
            homeBody
        }
    }

    private var homeBody: some View {
        GeometryReader { geo in
            let inset = Spacing.pageInset(for: geo.size.width)
            let metrics = CardMetrics(containerWidth: geo.size.width)
            let compact = geo.size.width < 600
            let heroTop = compact ? geo.safeAreaInsets.top : 0
            // Built once per body pass: layout reconciliation and hiding shouldn't rerun per shelf.
            let layout = app.reconciledHomeLayout()
            let orderedDescriptors = layout.rows.filter(\.isVisible)
            let personal = HomeLayout.hiding(model.hidden, from: model.personalRows(app.currentProfile))
            let topPicksRow = personal.first { $0.id == "top-picks" }
            let becauseRows = personal.filter { $0.id.hasPrefix("because-") }
            let editorialRows = HomeLayout.hiding(model.hidden, from: model.rows.filter { $0.genre == nil })
            let genreRows = HomeLayout.hiding(model.hidden, from: model.rows.filter { $0.genre != nil })
            let addonRows = HomeLayout.hiding(model.hidden, from: model.addonRows)
            let externalListRows = HomeLayout.hiding(model.hidden, from: model.externalListRows)
            let hasVisibleTopPicks = topPicksRow != nil && layout.isVisible(.topPicks)
            let hasVisibleContinueWatching = !model.continueWatching.isEmpty && layout.isVisible(.continueWatching)
            let rowIDs = orderedDescriptors.map(\.id.id) + editorialRows.map(\.id) + genreRows.map(\.id) + addonRows.map(\.id) + externalListRows.map(\.id) + personal.map(\.id)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.rowGap) {
                    Group {
                        #if os(tvOS)
                        if hasVisibleContinueWatching && orderedDescriptors.first?.id == .continueWatching {
                            TVResumeShelf(entries: model.continueWatching, listed: model.myList,
                                          width: geo.size.width, inset: inset, sides: Self.tvSides(geo),
                                          play: { entry in Task { await resume(entry) } },
                                          remove: removeAction)
                                .id(app.currentProfileID)
                        } else if geo.size.width > inset * 2 {
                            // The first TV layout can offer zero width before
                            // the tab bar and safe area have been measured.
                            featured(geo, inset: inset, top: heroTop)
                        }
                        #else
                        featured(geo, inset: inset, top: heroTop)
                        #endif
                    }
                    .padding(.bottom, compact ? 0 : -Spacing.xl)

                    // First thing under the hero, so the hero still leads the page.
                    if showsFirstRunCard {
                        firstRunCard
                            .frame(maxWidth: 720, alignment: .leading)
                            .padding(.horizontal, inset)
                    }

                    #if !os(tvOS)
                    // December and January, once per profile: this year's Wrapped is ready.
                    WrappedHomeBanner()
                        .frame(maxWidth: 720, alignment: .leading)
                        .padding(.horizontal, inset)
                    #endif

                    // Offline: a slim card pointing to Downloads; everything saved stays under it.
                    if app.settings.isOffline {
                        OfflineBanner()
                            .frame(maxWidth: 720, alignment: .leading)
                            .padding(.horizontal, inset)
                            .padding(.top, model.hero == nil && compact ? geo.safeAreaInsets.top : 0)
                            .transition(.opacity)
                    } else if let error = model.catalogError {
                        if model.rows.isEmpty {
                            StateMessage(.failed, systemImage: "wifi.exclamationmark", title: "Couldn't load the catalog",
                                         message: catalogErrorMessage(error), actionTitle: "Try Again") {
                                Task { await model.load(app, category: category, force: true) }
                            }
                            // With no hero above it, keep clear of the logo and category chips.
                            .padding(.top, model.hero == nil && compact ? geo.safeAreaInsets.top : 0)
                            .transition(.opacity)
                        } else {
                            // The rows from before stay; say they're not fresh.
                            StaleNotice(offline: false) { Task { await model.load(app, category: category, force: true) } }
                                .padding(.horizontal, inset)
                                .transition(.opacity)
                        }
                    }

                    if showsMoods && !hasVisibleTopPicks && !hasVisibleContinueWatching {
                        moods(inset: inset)
                    }

                    ForEach(orderedDescriptors) { descriptor in
                        switch descriptor.id {
                        case .continueWatching:
                            #if os(tvOS)
                            let inHero = orderedDescriptors.first?.id == .continueWatching
                            #else
                            let inHero = false
                            #endif
                            if !inHero && !model.continueWatching.isEmpty {
                                continueWatchingRow(
                                    descriptor.trimmedCustomTitle ?? HomeRowTitles.continueWatching(app.currentProfile, profiles: app.profiles.count),
                                    items: model.continueWatching, metrics: metrics, inset: inset,
                                    seeAll: { pushRoute(.continueWatching) }
                                )
                            }
                            if showsMoods && hasVisibleContinueWatching && !hasVisibleTopPicks { moods(inset: inset) }
                        case .newEpisodes:
                            let newEpisodes = model.continueWatching.filter { $0.next?.isNew == true }
                            if !newEpisodes.isEmpty {
                                continueWatchingRow(
                                    descriptor.trimmedCustomTitle ?? "New Episodes",
                                    items: newEpisodes, metrics: metrics, inset: inset, seeAll: nil
                                )
                            }
                        case .readyToPlay:
                            if !model.availableNow.isEmpty {
                                posterRow(descriptor.trimmedCustomTitle ?? "Ready to Play",
                                          titles: model.availableNow, metrics: metrics, inset: inset)
                            }
                        case .myList:
                            if !model.myList.isEmpty {
                                posterRow(descriptor.trimmedCustomTitle ?? HomeRowTitles.myList(app.currentProfile, profiles: app.profiles.count),
                                          titles: model.myList, metrics: metrics, inset: inset,
                                          seeAll: { pushRoute(.myList) })
                            }
                        case .topPicks:
                            if let row = topPicksRow {
                                homeShelf(row, titleOverride: descriptor.trimmedCustomTitle, metrics: metrics, inset: inset)
                                if showsMoods { moods(inset: inset) }
                            }
                        case .top10:
                            ForEach(editorialRows) { row in
                                homeShelf(row, titleOverride: nil, metrics: metrics, inset: inset)
                            }
                        case .becauseYouWatched:
                            ForEach(becauseRows) { row in
                                homeShelf(row, titleOverride: nil, metrics: metrics, inset: inset)
                            }
                        case .genres:
                            ForEach(genreRows) { row in
                                homeShelf(row, titleOverride: nil, metrics: metrics, inset: inset)
                            }
                        case .addonCatalog(let addonID, let catalogID):
                            if let row = addonRows.first(where: { $0.addonCatalog?.addon.id == addonID && $0.addonCatalog?.catalog.id == catalogID }) {
                                homeShelf(row, titleOverride: descriptor.trimmedCustomTitle, metrics: metrics, inset: inset)
                            }
                        case .mdblist, .traktList:
                            if let row = externalListRows.first(where: { $0.externalList?.homeRowID == descriptor.id }) {
                                homeShelf(row, titleOverride: descriptor.trimmedCustomTitle, metrics: metrics, inset: inset)
                            }
                        }
                    }
                    .modifier(ChromeTextCap())

                    if model.isLoading && model.rows.isEmpty {
                        ForEach(0..<3, id: \.self) { _ in
                            ShelfPlaceholder(inset: inset, width: metrics.posterWidth, height: metrics.posterHeight)
                        }
                    }

                    editHomeButton.padding(.horizontal, inset)

                    CatalogFooter(mode: app.catalogMode).padding(.horizontal, inset)
                }
                .padding(.bottom, Spacing.xxxl)
                .background(alignment: .top) {
                    // Navy wash behind the inset hero on iPhone (Netflix tints this from the art).
                    // It scrolls away with the hero.
                    if compact { NavyGlow(height: geo.safeAreaInsets.top + geo.size.width * 1.55) }
                }
            }
            .scrollIndicators(.hidden)
            #if DEBUG
            .modifier(DebugHomeScroll())
            #endif
            .reportsHeaderScroll()
            .ignoresSafeArea(edges: .top)
            // Rows, the hero and the skeletons crossfade as loads land, instead of popping in
            // (personal rows too, and a title folding out after Not Interested).
            .animation(Motion.standard(reduceMotion), value: rowIDs)
            .animation(Motion.standard(reduceMotion), value: model.visibleHero?.key)
            .animation(Motion.standard(reduceMotion), value: model.continueWatching.map(\.id))
            .animation(Motion.standard(reduceMotion), value: model.myList.map(\.key))
            .animation(Motion.standard(reduceMotion), value: model.hidden)
            .animation(Motion.standard(reduceMotion), value: model.catalogError != nil)
            // Ready to Play usually lands last (it waits on your servers).
            .animation(Motion.standard(reduceMotion), value: model.availableNow.map(\.key))
        }
        .blueboxScreen()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationTitle(category.title)
        // The whole page: when what it's built from changes. The task also restarts
        // on the way back from a title page; the model keeps the page then (`PageLoadMemory`).
        .task(id:"\(app.catalogMode == .live)-\(category)-\(app.currentProfileID)-\(app.contentFilterRevision)-\(app.featureSwitches.tasteRows)-\(app.featureSwitches.minimumPickRating)") {
            await model.load(app, category: category)
        }
        // Watching, My List or a download: only the rows read from the library.
        .task(id: app.libraryRevision) { await model.reloadLibraryRows(app) }
        // A source added, removed or rescanned (or the add-on settings): only the rows read from them.
        .task(id: app.sourcesRevision) { await model.reloadSourceRows(app) }
        // Pinned MDBList or Trakt custom lists added or removed.
        .task(id: app.externalLists.revision) { await model.reloadExternalListRows(app) }
        .refreshable { await refresh() }
        .refreshShortcut { await refresh() }
        // A failed catalogue loads again by itself once the network or the app comes back.
        .onChange(of: app.settings.network.isOnline) { _, online in
            if online, model.catalogError != nil { Task { await model.load(app, category: category, force: true) } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, model.catalogError != nil { Task { await model.load(app, category: category, force: true) } }
        }
        // Not Interested (or Undo): the title folds out of its row at once, no reload.
        .onChange(of: app.hiddenRevision) { model.hidden = app.hiddenKeys() }
    }

    /// Says offline only when the device is; otherwise points at what usually blocks one app.
    private func catalogErrorMessage(_ error: Error) -> String {
        if app.settings.isOffline {
            return "You're offline. The catalog loads again by itself when you reconnect."
        }
        switch error as? MetadataError {
        case .offline?, .transport?:
            #if os(iOS) || os(tvOS)
            return "Bluebox couldn't reach the catalog, though this device is online. If it keeps happening, check that Bluebox is allowed to use Wi‑Fi and mobile data in the Settings app (Apps › Bluebox)."
            #else
            return "Bluebox couldn't reach the catalog, though this Mac is online. Check a VPN, firewall or content blocker, then try again."
            #endif
        default:
            return UserFacingError.message(for: error, context: .catalog)
        }
    }

    /// Pull to refresh (⌘R on Mac): skips the catalogue cache.
    private func refresh() async {
        await app.refreshCatalog()
        await model.load(app, category: category, force: true)
    }

    private func subtitle(for t: Title) -> String? {
        [t.year.map(String.init), t.kind == .series ? "Series" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private func continueWatchingRow(_ title: String, items: [WatchEntry], metrics: CardMetrics, inset: CGFloat,
                                     seeAll: (() -> Void)?) -> some View {
        ShelfRow(title, items: items, inset: inset, itemWidth: metrics.landscapeWidth, seeAll: seeAll) { entry in
            ResumeCardButton(entry, play: { Task { await resume(entry) } },
                             details: { pushRoute(.title(entry.title)) },
                             remove: removeAction(entry)) {
                LandscapeCard(title: entry.title.name, subtitle: entry.label,
                              url: app.imageURL(entry.title.backdrop, width: metrics.landscapeWidth),
                              width: metrics.landscapeWidth, progress: entry.next == nil ? entry.progress.fraction : nil,
                              showsPlayGlyph: true)
                    .overlay(alignment: .topLeading) {
                        if entry.next?.isNew == true { NewEpisodeTag().padding(Spacing.s) }
                    }
            }
            .accessibilityHint(entry.next == nil ? "Resumes playback" : "Plays the next episode")
        }
        .modifier(ChromeTextCap())
    }

    @ViewBuilder
    private func homeShelf(_ row: HomeRow, titleOverride: String?, metrics: CardMetrics, inset: CGFloat) -> some View {
        let heading = titleOverride ?? row.title
        let sourceBadge: RowSourceBadge? = row.externalList.map {
            $0.source == .mdblist ? RowSourceBadge("MDBList", tone: .brand) : RowSourceBadge("Trakt", tone: .warm)
        }
        let isVerbatim = titleOverride != nil || row.addonCatalog != nil || row.externalList != nil
        Group {
            switch row.style {
            case .poster:
                posterRow(heading, verbatimTitle: isVerbatim, badge: sourceBadge,
                          titles: row.titles, metrics: metrics, inset: inset,
                          seeAll: row.genre.map { g in { pushRoute(.genre(g.0, g.1)) } }
                            ?? row.addonCatalog.map { c in { pushRoute(.addonCatalog(addonID: c.addon.id, catalogID: c.catalog.id)) } }
                            ?? row.externalList.map { list in { pushRoute(.externalList(list)) } })
            case .topTen:
                ShelfRow(heading, items: Array(row.titles.enumerated().map { RankedTitle(rank: $0.offset + 1, title: $0.element) }),
                         inset: inset, itemWidth: metrics.topTenWidth) { r in
                    TitleCardLink(r.title) {
                        let poster = app.posterPresentation(for: r.title, width: metrics.posterWidth)
                        TopTenCard(rank: r.rank, title: r.title.name, url: poster.url, fallbackURL: poster.fallbackURL,
                                   posterWidth: metrics.posterWidth, ratingBadge: poster.ratingBadge)
                    }
                }
            case .landscape:
                ShelfRow(heading, items: row.titles, inset: inset, itemWidth: metrics.landscapeWidth) { t in
                    TitleCardLink(t) {
                        LandscapeCard(title: t.name, subtitle: subtitle(for: t),
                                      url: app.imageURL(t.backdrop, width: metrics.landscapeWidth), width: metrics.landscapeWidth)
                    }
                    // Why it's a pick, behind an ⓘ (design/mockups-explore-2026-12-11.html, question 6 B).
                    .overlay(alignment: .topLeading) {
                        if let reason = row.reasons[t.key] { ReasonBadge(reason: reason).padding(Spacing.s) }
                    }
                }
            }
        }
        .remoteSection(heading)  // the phone names the row (the better remote, question 6)
    }

    private var editHomeButton: some View {
        Button {
            openSettingsPage(.homeLayout)
        } label: {
            Label("Edit Home", systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).strokeBorder(Palette.edge))
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("homeEditLayout")
    }

    private func posterRow(_ title: String, verbatimTitle: Bool = false, badge: RowSourceBadge? = nil,
                           titles: [Title], metrics: CardMetrics, inset: CGFloat,
                           seeAll: (() -> Void)? = nil) -> some View {
        ShelfRow(title, verbatimTitle: verbatimTitle, badge: badge,
                 items: titles, inset: inset, itemWidth: metrics.posterWidth, seeAll: seeAll,
                 prefetch: { app.imageURL($0.poster, width: metrics.posterWidth) }) { t in
            TitleCardLink(t) {
                PosterCard(title: t, app: app, width: metrics.posterWidth, isDownloaded: isDownloaded(t.key))
            }
        }
        .remoteSection(title)
        .modifier(ChromeTextCap())
    }

    @ViewBuilder private func featured(_ geo: GeometryProxy, inset: CGFloat, top: CGFloat) -> some View {
        if let hero = model.visibleHero {
            HeroView(title: hero, width: geo.size.width, inset: inset, topInset: top, pageHeight: geo.size.height,
                     sides: Self.tvSides(geo))
                .id(hero.key)
        } else if model.isLoading {
            HeroSkeleton(width: geo.size.width, inset: inset, topInset: top, pageHeight: geo.size.height)
        }
    }

    /// Resumes, or plays the next episode from the start (asking which one
    /// it is when Home couldn't tell).
    private func resume(_ entry: WatchEntry) async {
        if let next = entry.next {
            guard let key = next.key, let (s, e) = key.episodeNumbers else {
                await app.playNextEpisode(after: entry.progress.key, seriesName: entry.title.name)
                return
            }
            await app.play(NowPlayingItem(key: key, title: entry.title.name, subtitle: "S\(s)·E\(e)",
                                          artworkURL: app.imageURL(entry.title.backdrop, width: 640)), resume: false)
            return
        }
        let p = entry.progress
        let subtitle = p.key.episodeNumbers.map { "S\($0.season)·E\($0.episode)" }
        await app.play(NowPlayingItem(key: p.key, title: entry.title.name, subtitle: subtitle,
                                      artworkURL: app.imageURL(entry.title.backdrop, width: 640)))
    }

    /// Remove from Row: resets an item in progress; a next-episode card is
    /// set aside until you watch the show again. Not offered when the next
    /// episode isn't known.
    private func removeAction(_ entry: WatchEntry) -> (@MainActor () -> Void)? {
        guard let next = entry.next else { return { Task { await app.removeFromContinueWatching(entry.progress) } } }
        guard next.key != nil else { return nil }
        return { Task { await app.dismissUpNext(entry) } }
    }

    /// Explore's moods on Home: from the catalogue, so not offline or with the sample one.
    private var showsMoods: Bool {
        app.catalogMode == .live && !app.settings.isOffline && category != .series
    }

    private func moods(inset: CGFloat) -> some View {
        MoodTiles(inset: inset) { pushRoute(.mood($0), zoomFrom: nil) }
    }

    private var firstRunCard: some View {
        SetupChecklistCard {
            withAnimation(Motion.standard(reduceMotion)) { setupCardClosed = true }
        }
        .transition(.opacity)
    }
}

/// Shelf headers, chips and hero buttons stop growing at the largest
/// non-accessibility text size: past it they truncate ("Continue W…") or
/// break words, and the cards they sit on are a fixed size anyway.
struct ChromeTextCap: ViewModifier {
    func body(content: Content) -> some View {
        content.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// Continue Watching's actions: the same Bluebox quick-action menu as every
/// poster (Resume, Play Next Episode once an episode is done or nearly so,
/// My List, Mark as Watched, Download, Go to Show, Share, Remove from Row),
/// on touch and hold or right-click, and on hover from a ⋯ on the card.
/// One menu, where there used to be a system context menu and a different ⋯ menu.
struct ContinueWatchingActions: ViewModifier {
    @Environment(AppModel.self) private var app
    let entry: WatchEntry
    let details: @MainActor () -> Void
    let remove: @MainActor () -> Void
    var gate: QuickActionGate?
    @State private var hovering = false
    /// The ⋯'s menu is open. The ⋯ stays while it is: the menu's backdrop
    /// ends the card's hover, and taking the ⋯ away closed its menu at once.
    @State private var menuOpen = false

    private var offersNext: Bool { entry.next == nil && entry.progress.key.episodeNumbers != nil && entry.progress.isNearlyFinished }
    private var subject: QuickActionSubject { QuickActionSubject(title: entry.title, entry: entry.menuEntry, remove: remove) }

    func body(content: Content) -> some View {
        content
            .quickActions(subject, opened: gate)
            #if !os(tvOS)
            .overlay(alignment: .topTrailing) {
                QuickActionsMoreButton(subject: subject, size: 28) { menuOpen = $0 }
                    .padding(Spacing.s)
                    .opacity(hovering || menuOpen ? 1 : 0)
                    .allowsHitTesting(hovering || menuOpen)
                    .accessibilityHidden(true)  // the same actions are in the rotor
            }
            .onHover { hovering = $0 }
            .animation(Motion.hover, value: hovering)
            #endif
            .accessibilityAction(named: "Details", details)
            .accessibilityAction(named: "Remove from Row", remove)
            .modifier(OptionalAction(name: offersNext ? "Play Next Episode" : nil, action: playNext))
    }

    private func playNext() {
        Task { await app.playNextEpisode(after: entry.progress.key, seriesName: entry.title.name) }
    }
}

/// A round ⋯ that opens a card's quick-action menu.
struct QuickActionsMoreButton: View {
    let subject: QuickActionSubject
    var size: CGFloat = 28
    var filled = true
    var onOpenChange: (@MainActor (Bool) -> Void)?

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: filled ? size * 0.48 : 15, weight: .bold))
            .foregroundStyle(filled ? Palette.textPrimary : Palette.textSecondary)
            .frame(width: size, height: size)
            .background { if filled { Circle().fill(Palette.elevated) } }
            .overlay { if filled { Circle().strokeBorder(Palette.edge) } }
            .frame(width: filled ? size : 44, height: filled ? size : 44)
            .contentShape(Rectangle())
            .quickActions(subject, tapToOpen: true, onOpenChange: onOpenChange)
            .accessibilityLabel("More for \(subject.title.name)")
            .accessibilityAddTraits(.isButton)
    }
}

/// A Continue Watching or episode card: a tap resumes, a hold or right-click
/// opens the quick-action menu (and the tap that ends the hold doesn't resume).
struct ResumeCardButton<Label: View>: View {
    let entry: WatchEntry
    let play: () -> Void
    let details: @MainActor () -> Void
    var remove: (@MainActor () -> Void)?
    var style: Style = .pressable
    let label: Label
    @State private var gate = QuickActionGate()

    enum Style { case pressable, plain }

    init(_ entry: WatchEntry, style: Style = .pressable, play: @escaping () -> Void, details: @escaping @MainActor () -> Void,
         remove: (@MainActor () -> Void)? = nil, @ViewBuilder label: () -> Label) {
        self.entry = entry; self.style = style; self.play = play; self.details = details; self.remove = remove
        self.label = label()
    }

    var body: some View {
        let button = Button {
            guard !gate.consumeHold() else { return }
            play()
        } label: { label }
        Group {
            switch style {
            case .pressable: button.buttonStyle(PressableStyle())
            case .plain: button.buttonStyle(PressableStyle(scale: 1))
            }
        }
        .modifier(OptionalRemoveActions(entry: entry, details: details, remove: remove, gate: gate))
    }
}

/// Continue Watching gets Remove from Row and the hover ⋯; other episode cards just the menu.
private struct OptionalRemoveActions: ViewModifier {
    let entry: WatchEntry
    let details: @MainActor () -> Void
    let remove: (@MainActor () -> Void)?
    let gate: QuickActionGate

    func body(content: Content) -> some View {
        if let remove {
            content.modifier(ContinueWatchingActions(entry: entry, details: details, remove: remove, gate: gate))
        } else {
            content.quickActions(QuickActionSubject(title: entry.title, entry: entry.menuEntry), opened: gate)
        }
    }
}

private struct OptionalAction: ViewModifier {
    let name: String?
    let action: () -> Void
    func body(content: Content) -> some View {
        if let name { content.accessibilityAction(named: name, action) } else { content }
    }
}

extension View {

    /// ⌘R runs `action` on Mac, where there's no pull to refresh.
    func refreshShortcut(_ action: @escaping @MainActor () async -> Void) -> some View {
        #if os(macOS)
        background {
            Button("Refresh") { Task { await action() } }
                .keyboardShortcut("r", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        #else
        self
        #endif
    }
}

struct RankedTitle: Identifiable {
    let rank: Int
    let title: Title
    var id: MediaKey { title.key }
}

/// The featured title. On iPhone it's an inset poster card over a navy glow,
/// as in Netflix's app; on wider screens, full-bleed backdrop art.
struct HeroView: View {
    @Environment(AppModel.self) private var app
    let title: Title
    let width: CGFloat
    let inset: CGFloat
    /// Status bar plus the header, which the iPhone card sits below.
    var topInset: CGFloat = 0
    /// The page's height, which caps the iPhone card's (`compactHeight`).
    var pageHeight: CGFloat = .infinity
    /// Apple TV: the overscan margins, which the picture runs under so it
    /// reaches the screen's edges (the words and buttons stay inside them).
    var sides: (leading: CGFloat, trailing: CGFloat) = (0, 0)
    @Environment(\.pushRoute) private var pushRoute
    @State private var onList = false
    @State private var playable = false
    /// A series you've started: the episode Resume (or Play) would start.
    @State private var seriesTarget: SeriesCursor.Target?
    @State private var genres: [String] = []
    /// Drives the entrance and the slow drift of the artwork.
    @State private var appeared = false
    /// After a few seconds the overview fades and the title settles smaller.
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The muted preview (iPad and Mac): loaded a second after the hero shows,
    /// visible once it plays, gone again when it ends.
    @State private var trailer: TitleVideo?
    @State private var trailerPlaying = false
    @State private var trailerMuted = true
    /// iPad and Mac: Home kept alive behind another tab stops its preview.
    @Environment(\.isTabVisible) private var isTabVisible
    /// Set once the slow push-in has been skipped to its end (the tab was hidden).
    @State private var kenBurnsDone = false
    @Environment(\.zoomNamespace) private var zoomNamespace
    @State private var zoomID = UUID()

    var isCompact: Bool { width < 600 }
    static func wideHeight(_ width: CGFloat) -> CGFloat { min(max(width * 0.52, 440), 700) }
    var cardWidth: CGFloat { width - inset * 2 }
    var cardHeight: CGFloat { Self.compactHeight(cardWidth: cardWidth, pageHeight: pageHeight) }
    /// The iPhone card: a poster's shape, but no more than 55% of the page, so
    /// the first row (Continue Watching) shows above the tab bar on smaller phones.
    static func compactHeight(cardWidth: CGFloat, pageHeight: CGFloat) -> CGFloat {
        min(cardWidth * 1.3, max(340, pageHeight * 0.55))
    }

    var body: some View {
        Group {
            if isCompact { compact } else { wide }
        }
        .onAppear { appeared = true }
        #if !os(tvOS)
        .task(id: title.key) {
            settled = false
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.spatial(reduceMotion)) { settled = true }
        }
        #endif
        .task(id: title.key) {
            onList = (try? await app.store.isOnWatchlist(title.key)) ?? false
            let all = (try? await app.metadata.genres()) ?? []
            genres = title.genreIDs.compactMap { id in all.first { $0.id == id }?.name }.prefix(3).map { $0 }
        }
        // Again after watching (progress moves on) or a source change.
        .task(id: "\(title.key.rawValue)|\(app.libraryRevision)|\(app.sourcesRevision)") { await loadPlayable() }
        .onChange(of: app.libraryRevision) {
            Task { onList = (try? await app.store.isOnWatchlist(title.key)) ?? false }
        }
        // Runs again whenever Home reappears; stops while the player is up
        // (on Mac the library stays alive under it) or previews are off.
        .task(id: previewID) { await loadTrailer() }
        .onDisappear { stopTrailer() }
        .onChange(of: isTabVisible) { _, visible in
            // Hidden mid push-in: jump to where it rests, rather than animate a full-window layer no one sees.
            if !visible, appeared, !kenBurnsDone {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { kenBurnsDone = true }
            }
        }
    }

    /// Movies play straight from the hero. A series does once you've started
    /// it: the next episode, worked out as the title page does
    /// (`SeriesCursor`); otherwise More Info, where the episode list is.
    private func loadPlayable() async {
        if title.kind == .movie {
            // Only whether it plays: no release search for a hero nobody has tapped.
            playable = await app.availability(for: title.key, prefetch: false).isPlayable
            return
        }
        let target = await seriesResumeTarget()
        guard !Task.isCancelled else { return }
        seriesTarget = target
        playable = target != nil
    }

    private func seriesResumeTarget() async -> SeriesCursor.Target? {
        guard title.key.isSeries else { return nil }
        let progress = (try? await app.store.progress(forSeries: title.key)) ?? []
        guard progress.contains(where: { $0.isCompleted || $0.position > 0 }),
              let detail = try? await app.metadata.detail(for: title.key),
              let target = SeriesCursor.target(series: title.key, progress: progress, seasons: detail.seasons),
              await app.availability(for: target.key).isPlayable else { return nil }
        return target
    }

    // MARK: Preview

    private var previewID: String {
        "\(title.key.rawValue)|\(app.features.autoplayPreviews)|\(app.canAutoplayPreviews)|\(app.activePlayer == nil && app.preparingItem == nil)|\(isTabVisible)"
    }

    /// `heroTrailer` answers nil on mobile data, in Low Data Mode, offline, or
    /// with Settings › Playback › Autoplay Previews off.
    private func loadTrailer() async {
        stopTrailer()
        guard !isCompact, isTabVisible, app.activePlayer == nil, app.preparingItem == nil, let video = await app.heroTrailer(for: title) else { return }
        try? await Task.sleep(for: .seconds(1))  // the artwork first, then the preview fades in over it
        guard !Task.isCancelled else { return }
        trailerMuted = true
        trailer = video
    }

    private func stopTrailer() {
        trailer = nil
        trailerPlaying = false
    }

    /// The preview over the backdrop, filling it like the art does.
    @ViewBuilder private func trailerLayer(height: CGFloat) -> some View {
        if let trailer {
            let w = max(width, height * 16 / 9)
            TrailerPlayerView(youtubeKey: trailer.youtubeKey, muted: trailerMuted, showsControls: false,
                              onReady: { withAnimation(Motion.crossfade) { trailerPlaying = true } },
                              onEnd: { withAnimation(Motion.crossfade) { stopTrailer() } })
                .frame(width: w, height: w * 9 / 16)
                .frame(width: width, height: height)
                .clipped()
                .opacity(trailerPlaying ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
        }
    }

    /// Netflix's round mute button at the hero's right edge, while a preview plays.
    @ViewBuilder private var muteButton: some View {
        if trailer != nil, trailerPlaying {
            Button { trailerMuted.toggle() } label: {
                Image(systemName: trailerMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(.black.opacity(0.35)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1.5))
                    .contentTransition(.symbolEffect(.replace))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .help(trailerMuted ? "Unmute" : "Mute")
            .accessibilityLabel(trailerMuted ? "Unmute Preview" : "Mute Preview")
            .accessibilityIdentifier("heroMute")
            .transition(.opacity)
        }
    }

    // MARK: iPhone

    private var compact: some View {
        ZStack(alignment: .bottom) {
            ArtworkView(url: app.imageURL(title.poster ?? title.backdrop, width: cardWidth),
                        fallbackTitle: title.name, kind: .poster, pixelWidth: Int(cardWidth * 2), showsFallbackTitle: false)
                .frame(width: cardWidth, height: cardHeight)
            // The bottom 30% is solid black: posters print their own title
            // there, which showed through behind ours and the buttons.
            LinearGradient(stops: [.init(color: .clear, location: 0.38), .init(color: .black.opacity(0.82), location: 0.58),
                                   .init(color: .black, location: 0.7), .init(color: .black, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: Spacing.m) {
                Text(title.name)
                    .font(Typography.display(compact: true))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .shadow(color: .black.opacity(0.5), radius: 10)
                    .accessibilityAddTraits(.isHeader)
                    .rise(appeared, delay: 0.05, reduceMotion: reduceMotion)
                if !genres.isEmpty {
                    Text(genres.joined(separator: " • "))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .rise(appeared, delay: 0.12, reduceMotion: reduceMotion)
                }
                HeroButtonRow {
                    primaryButton(fullWidth: true)
                    myListButton(fullWidth: true)
                }
                .modifier(ChromeTextCap())
                .successHaptic(onList)
                .rise(appeared, delay: 0.2, reduceMotion: reduceMotion)
            }
            .padding(Spacing.l)
        }
        .frame(width: cardWidth, height: cardHeight)
        // Like Netflix: the card itself opens the title (its buttons still work).
        .contentShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .onTapGesture { pushRoute(.title(title), zoomFrom: zoomNamespace == nil ? nil : zoomID) }
        .accessibilityAction(named: "More Info") { pushRoute(.title(title)) }
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .modifier(ZoomSource(id: zoomID, namespace: zoomNamespace))
        .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        // The shadow on a plain shape behind the card (as `HoverShadow` does), not on
        // the card: a shadow on the composite renders the artwork, gradient and text
        // offscreen again to find their outline, on every frame the card moves.
        .background {
            RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                .fill(.black)
                .shadow(color: .black.opacity(0.55), radius: 24, y: 14)
        }
        .padding(.horizontal, inset)
        .padding(.top, topInset + Spacing.s)
    }

    // MARK: iPad and Mac

    private var wide: some View {
        let height = Self.wideHeight(width)
        let full = width + sides.leading + sides.trailing
        return ZStack(alignment: .bottomLeading) {
            ZStack(alignment: .bottomLeading) {
            #if os(tvOS)
            TVBackdrop(title: title, width: full)
                .frame(width: full, height: height)
            #else
            ArtworkView(url: app.imageURL(title.backdrop ?? title.poster, width: full),
                        fallbackTitle: title.name, kind: .backdrop, pixelWidth: Int(full * 2), showsFallbackTitle: false)
                .frame(width: full, height: height)
                // Ken Burns: one 10 s push-in that then rests (24 s overlapped the
                // first scrolls of every visit). It used to repeat
                // forever, which kept a full-window layer animating at display
                // rate for as long as Home existed, even under the player on Mac.)
                .scaleEffect((appeared || kenBurnsDone) && !reduceMotion ? 1.06 : 1, anchor: UnitPoint(x: 0.6, y: 0.4))
                .animation(reduceMotion || kenBurnsDone ? nil : .easeOut(duration: 10), value: appeared)
                // A fresh view drops an animation still in flight.
                .id(kenBurnsDone)
            #endif
            trailerLayer(height: height)
            // Legibility: bottom fade into the page, plus a left fade for the text.
            LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: Palette.background.opacity(0.7), location: 0.78),
                                   .init(color: Palette.background, location: 1)], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [Palette.background.opacity(0.85), Palette.background.opacity(0.3), .clear],
                           startPoint: .leading, endPoint: UnitPoint(x: 0.65, y: 0.5))
            LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.25))
            }
            // The picture and its fades, out to the screen's edges on a TV.
            .frame(width: full, height: height)
            .clipped()
            .offset(x: -sides.leading)
            // Laid out at the hero's own width, so only the picture spills past it.
            .frame(width: width, height: height, alignment: .leading)
            VStack(alignment: .leading, spacing: Spacing.m) {
                #if os(tvOS)
                if !genres.isEmpty {
                    Text(genres.joined(separator: "   ·   "))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.84))
                }
                TVTitleHeading(title: title)
                    .frame(maxWidth: width * 0.55, alignment: .leading)
                if !title.overview.isEmpty {
                    Text(title.overview).font(.callout).foregroundStyle(.white.opacity(0.84))
                        .lineSpacing(4).lineLimit(2)
                        .frame(maxWidth: width * 0.55, alignment: .leading)
                        .padding(.bottom, Spacing.m)
                }
                #else
                if !genres.isEmpty {
                    HStack(spacing: 6) {
                        // Grey, not blue: blue marks state only.
                        Image(systemName: title.kind == .series ? "tv" : "film").font(.caption.weight(.bold))
                            .foregroundStyle(Palette.textSecondary)
                        Text(title.kind == .series ? "SERIES" : "FILM").font(.caption.weight(.heavy)).tracking(2.4)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .rise(appeared, delay: 0, reduceMotion: reduceMotion)
                }
                Text(title.name)
                    .font(Typography.display(compact: false))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .shadow(color: .black.opacity(0.5), radius: 10)
                    .accessibilityAddTraits(.isHeader)
                    // Reduce Motion keeps the title its size; only the overview fades away.
                    .scaleEffect(settled && !reduceMotion ? 0.8 : 1, anchor: .bottomLeading)
                    .rise(appeared, delay: 0.05, reduceMotion: reduceMotion)
                    .frame(maxWidth: 640, alignment: .leading)
                if !settled, !title.overview.isEmpty {
                    Text(title.overview).font(.body).foregroundStyle(.white.opacity(0.85)).lineLimit(3)
                        .frame(maxWidth: 520, alignment: .leading)
                        .shadow(color: .black.opacity(0.6), radius: 6)
                        .rise(appeared, delay: 0.15, reduceMotion: reduceMotion)
                        .transition(Motion.nudge(from: .bottom, reduceMotion, distance: 8))
                }
                #endif
                HStack(spacing: Spacing.m) {
                    primaryButton(fullWidth: false)
                    if playable {
                        NavigationLink(value: Route.title(title)) { Label("More Info", systemImage: "info.circle") }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    myListButton(fullWidth: false)
                }
                .modifier(ChromeTextCap())
                .successHaptic(onList)
                .rise(appeared, delay: 0.25, reduceMotion: reduceMotion)
                .padding(.top, Spacing.xs)
            }
            .padding(.horizontal, inset)
            .padding(.bottom, Spacing.xxl + Spacing.xl)
        }
        .overlay(alignment: .bottomTrailing) {
            muteButton
                .padding(.trailing, inset)
                .padding(.bottom, Spacing.xxl + Spacing.xl + 2)
        }
        .frame(width: width, height: height)
        #if !os(tvOS)  // a TV's picture runs out under the overscan margins (clipped above)
        .clipped()
        #endif
    }

    // MARK: Buttons

    @ViewBuilder private func primaryButton(fullWidth: Bool) -> some View {
        if playable, let target = seriesTarget {
            let code = "S\(target.season)·E\(target.episode)"
            Button {
                Task {
                    await app.play(NowPlayingItem(key: target.key, title: title.name, subtitle: code,
                                                  artworkURL: app.imageURL(title.backdrop, width: 640)), resume: true)
                }
            } label: { Label((target.isResume ? "Resume " : "Play ") + code, systemImage: "play.fill") }
            .buttonStyle(PrimaryButtonStyle(fullWidth: fullWidth))
            .accessibilityIdentifier("heroPlay")
        } else if playable {
            Button {
                Task { await app.play(NowPlayingItem(key: title.key, title: title.name, subtitle: title.year.map(String.init))) }
            } label: { Label("Play", systemImage: "play.fill") }
            .buttonStyle(PrimaryButtonStyle(fullWidth: fullWidth))
            .accessibilityIdentifier("heroPlay")
        } else {
            NavigationLink(value: Route.title(title)) {
                Label("More Info", systemImage: "info.circle")
            }
            .buttonStyle(PrimaryButtonStyle(fullWidth: fullWidth))
            .accessibilityIdentifier("heroInfo")
        }
    }

    private func myListButton(fullWidth: Bool) -> some View {
        Button {
            let on = !onList
            Task {
                await app.optimistic(on ? "Couldn't add to My List" : "Couldn't remove from My List",
                                     from: !on, to: on, apply: { onList = $0 }) { try await app.setOnMyList(title, on) }
            }
        } label: {
            Label("My List", systemImage: onList ? "checkmark" : "plus")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(SecondaryButtonStyle(fullWidth: fullWidth))
        .accessibilityValue(onList ? "On My List" : "Not on My List")
    }
}

/// The iPhone hero's buttons (and the title page's secondary ones): side by
/// side at equal widths when every label fits on one line that way,
/// otherwise stacked at full width (a long "Resume S2·E10", large text)
/// rather than wrapping inside the button. Empty views (a Download button
/// with nothing to download) take no column.
struct HeroButtonRow: Layout {
    var spacing: CGFloat = Spacing.m
    var stackedSpacing: CGFloat = Spacing.s

    private func columnWidth(_ width: CGFloat, _ count: Int) -> CGFloat {
        (width - spacing * CGFloat(max(count - 1, 0))) / CGFloat(max(count, 1))
    }

    private func fitsSideBySide(_ width: CGFloat, _ subviews: [LayoutSubview]) -> Bool {
        let column = columnWidth(width, subviews.count)
        return subviews.allSatisfy { $0.sizeThatFits(.unspecified).width <= column }
    }

    private func visible(_ subviews: Subviews) -> [LayoutSubview] {
        subviews.filter { $0.sizeThatFits(.unspecified) != .zero }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews all: Subviews, cache: inout ()) -> CGSize {
        let subviews = visible(all)
        guard !subviews.isEmpty else { return .zero }
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let width = proposal.width ?? widest * CGFloat(subviews.count) + spacing * CGFloat(max(subviews.count - 1, 0))
        if fitsSideBySide(width, subviews) {
            let column = columnWidth(width, subviews.count)
            let height = subviews.map { $0.sizeThatFits(.init(width: column, height: nil)).height }.max() ?? 0
            return CGSize(width: width, height: height)
        }
        let heights = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
        return CGSize(width: width, height: heights.reduce(0, +) + stackedSpacing * CGFloat(max(subviews.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews all: Subviews, cache: inout ()) {
        let subviews = visible(all)
        for view in all where view.sizeThatFits(.unspecified) == .zero {
            view.place(at: bounds.origin, proposal: .zero)
        }
        if fitsSideBySide(bounds.width, subviews) {
            let column = columnWidth(bounds.width, subviews.count)
            for (i, view) in subviews.enumerated() {
                view.place(at: CGPoint(x: bounds.minX + CGFloat(i) * (column + spacing), y: bounds.minY),
                           proposal: .init(width: column, height: bounds.height))
            }
        } else {
            var y = bounds.minY
            for view in subviews {
                let height = view.sizeThatFits(.init(width: bounds.width, height: nil)).height
                view.place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: height))
                y += height + stackedSpacing
            }
        }
    }
}

/// The hero's shape while Home loads.
struct HeroSkeleton: View {
    let width: CGFloat
    let inset: CGFloat
    let topInset: CGFloat
    var pageHeight: CGFloat = .infinity

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: Spacing.xl) {
            SkeletonBlock(width: 300, height: 24)
            SkeletonBlock(width: 650, height: 80)
            SkeletonBlock(width: 800, height: 24)
            SkeletonBlock(width: 540, height: 24)
            HStack(spacing: Spacing.xl) {
                SkeletonBlock(width: 260, height: 76, radius: Radius.control)
                SkeletonBlock(width: 220, height: 76, radius: Radius.control)
            }
        }
        .shimmering()
        .padding(.horizontal, inset)
        .padding(.bottom, Spacing.xxl)
        .frame(width: width, height: min(620, width * 0.36), alignment: .bottomLeading)
        #else
        if width < 600 {
            SkeletonBlock(width: width - inset * 2,
                          height: HeroView.compactHeight(cardWidth: width - inset * 2, pageHeight: pageHeight), radius: Radius.hero)
                .padding(.horizontal, inset)
                .padding(.top, topInset + Spacing.s)
        } else {
            ZStack(alignment: .bottomLeading) {
                Palette.surface.opacity(0.5)
                VStack(alignment: .leading, spacing: Spacing.m) {
                    SkeletonBlock(width: 360, height: 48)
                    SkeletonBlock(width: 480, height: 16)
                    SkeletonBlock(width: 420, height: 16)
                    HStack(spacing: Spacing.m) {
                        SkeletonBlock(width: 120, height: 44, radius: Radius.control)
                        SkeletonBlock(width: 120, height: 44, radius: Radius.control)
                    }
                }
                .shimmering()
                .padding(.horizontal, inset)
                .padding(.bottom, Spacing.xxl + Spacing.xl)
            }
            .frame(width: width, height: HeroView.wideHeight(width))
        }
        #endif
    }
}

/// TMDB attribution (required) and sample-mode notice.
struct CatalogFooter: View {
    let mode: AppModel.CatalogMode
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            switch mode {
            case .sample:
                Label("Showing the built-in sample catalog. Add a TMDB token in Settings for the full catalog.", systemImage: "info.circle")
            case .cinemeta:
                Label("Catalog from Cinemeta, Stremio's free catalog. Add a TMDB token in Settings › Catalog & Ratings for cast pages, more artwork and fuller details.",
                      systemImage: "info.circle")
            case .live:
                Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
            }
        }
        .font(.caption)
        .foregroundStyle(Palette.textTertiary)
    }
}

extension View {
    /// Fades and lifts into place once `on` is true, after `delay`.
    func rise(_ on: Bool, delay: Double, reduceMotion: Bool) -> some View {
        opacity(on ? 1 : 0)
            .offset(y: on || reduceMotion ? 0 : 18)
            .animation(reduceMotion ? Motion.appear : Motion.spatial(reduceMotion).delay(delay), value: on)
    }
}

/// Continue Watching's blue tag on a show that just aired an episode.
struct NewEpisodeTag: View {
    var body: some View {
        Text("New Episode")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Palette.brand, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 3)
            .accessibilityHidden(true)  // the card's subtitle says it too
    }
}

#if DEBUG
/// Screenshots: `-home-scroll-y 900` scrolls Home down that far once it has loaded.
private struct DebugHomeScroll: ViewModifier {
    @State private var position = ScrollPosition(edge: .top)
    private let target: CGFloat? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-home-scroll-y"), i + 1 < args.count else { return nil }
        return Double(args[i + 1]).map { CGFloat($0) }
    }()

    func body(content: Content) -> some View {
        if let target {
            content
                .scrollPosition($position)
                .task {
                    // Again after each load lands (rows arriving can move the page back).
                    for _ in 0..<4 {
                        try? await Task.sleep(for: .seconds(2))
                        position.scrollTo(y: target)
                    }
                }
        } else {
            content
        }
    }
}
#endif
