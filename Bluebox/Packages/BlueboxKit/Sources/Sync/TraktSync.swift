import Domain
import Foundation
import Persistence

/// Two-way sync of the watchlist and watched history with Trakt.
///
/// Watchlist: a three-way merge against the set both sides agreed on after the
/// last sync, so a removal on either side is carried over instead of being
/// undone by the other side still having the title. The first sync only adds.
///
/// History: titles marked watched on Trakt are imported as completed (normal
/// progress merging applies, so a newer rewatch in progress here wins).
/// Titles finished here since the last sync are sent to Trakt, unless Trakt
/// already has that play. Only TMDB-matched movies and episodes take part.
public actor TraktSync {
    public struct Report: Sendable, Equatable {
        public var pushed = 0
        /// Local records changed by what Trakt had.
        public var applied = 0
        public init(pushed: Int = 0, applied: Int = 0) { self.pushed = pushed; self.applied = applied }
    }

    let client: TraktClient
    let store: LibraryStore
    let prefs: PreferencesStore
    let now: @Sendable () -> Date
    /// Builds a full title (artwork, overview) for something added on Trakt.
    let resolveTitle: @Sendable (MediaKey) async -> Title?
    let ratings: TraktRatingsStore
    /// Every foreground, closed player and My List change asks for a pass. One
    /// with nothing here waiting to go up is skipped until this long after the
    /// last pass, so flicking between apps doesn't keep asking Trakt.
    let minimumInterval: TimeInterval
    private var running = false

    public init(client: TraktClient, store: LibraryStore, prefs: PreferencesStore,
                now: @escaping @Sendable () -> Date = { Date() },
                minimumInterval: TimeInterval = 5 * 60,
                resolveTitle: @escaping @Sendable (MediaKey) async -> Title? = { _ in nil }) {
        self.client = client; self.store = store; self.prefs = prefs; self.now = now; self.resolveTitle = resolveTitle
        self.minimumInterval = minimumInterval
        ratings = TraktRatingsStore(prefs: prefs)
    }

    /// Settings › Trakt › Sync Lists (a Bool, off unless set).
    public static let syncListsKey = "bluebox.trakt.syncLists"

    /// Forgets what was agreed with Trakt, e.g. after connecting another account.
    public func resetState() {
        for key in [Keys.watchlistBase, Keys.historyCursor, Keys.historyBase, Keys.ratingsBase, Keys.ratingsCursor, Keys.outbox,
                    Keys.listIDs, Keys.listBases, Keys.activities] {
            prefs.set(String?.none, for: key)
        }
    }

    /// Forgets what was agreed about the library (watchlist, history, lists),
    /// for when the library store was lost but preferences weren't: an Apple
    /// TV clearing its cache. Kept, an agreed watchlist next to an empty
    /// library would read as "removed here" and empty the watchlist on Trakt.
    /// Ratings live in preferences, and the outbox still has to go up, so both stay.
    public static func forgetLibraryState(_ prefs: PreferencesStore) {
        for key in [Keys.watchlistBase, Keys.historyCursor, Keys.historyBase, Keys.listBases, Keys.activities] {
            prefs.set(String?.none, for: key)
        }
    }

    /// The parts of a pass that can be skipped on their own, each with its
    /// own time in `sync/last_activities`.
    enum Section: String, CaseIterable, Sendable {
        case watchlist, watchedMovies, watchedEpisodes, ratedMovies, ratedShows, ratedEpisodes, lists
    }

    /// What `sync/last_activities` said for each part at the last pass, and
    /// when that pass ran, for one Trakt account: another account's times
    /// mean nothing, so a different account starts with a full pass.
    struct ActivityState: Codable, Equatable, Sendable {
        var account: String
        var stamps: [String: String] = [:]
        var lastPass: Date?
    }

    /// Asks Trakt what changed since the last pass (`sync/last_activities`)
    /// and syncs only those parts, plus any part with something here waiting
    /// to go up. If Trakt can't say, everything syncs. A pass with nothing
    /// waiting here within `minimumInterval` of the last one is skipped
    /// altogether unless `force` (an explicit Sync Now).
    @discardableResult
    public func sync(force: Bool = false) async throws -> Report {
        guard !running else { return Report() }
        running = true
        defer { running = false }
        var report = Report()
        try await flushOutbox(&report)
        // Taken before looking for local changes, and used as the history and
        // ratings cursors, so a change made while this pass runs is still
        // newer than the cursor next time.
        let started = now()
        let listsOn = prefs.value(Bool.self, for: Keys.listsEnabled) == true
        let account = await client.username ?? ""
        var state = activityState(for: account)
        let waiting = try await localChanges(listsOn: listsOn)
        if !force, waiting.isEmpty, let last = state.lastPass, started >= last, started.timeIntervalSince(last) < minimumInterval {
            return report
        }
        let activities = await lastActivities()
        // Due when something here waits, or Trakt's time moved or is unknown.
        func due(_ section: Section) -> Bool {
            guard let stamp = activities?.stamp(section) else { return true }
            return waiting.contains(section) || state.stamps[section.rawValue] != stamp
        }
        // Saved part by part, so a failure later in the pass keeps what was done.
        func done(_ sections: [Section]) {
            guard let activities else { return }
            for s in sections { state.stamps[s.rawValue] = activities.stamp(s) }
            prefs.set(state, for: Keys.activities)
        }

        if due(.watchlist) { try await syncWatchlist(&report); done([.watchlist]) }
        if listsOn, due(.lists) { try await syncLists(&report); done([.lists]) }
        let history = [Section.watchedMovies, .watchedEpisodes].filter { due($0) }
        if !history.isEmpty {
            try await syncHistory(movies: history.contains(.watchedMovies), episodes: history.contains(.watchedEpisodes),
                                  started: started, &report)
            done(history)
        }
        let rated = [Section.ratedMovies, .ratedShows, .ratedEpisodes].filter { due($0) }
        if !rated.isEmpty {
            try await syncRatings(Set(rated), started: started, &report)
            done(rated)
        }
        state.lastPass = started
        prefs.set(state, for: Keys.activities)
        return report
    }

    private func activityState(for account: String) -> ActivityState {
        if let saved = prefs.value(ActivityState.self, for: Keys.activities), saved.account == account { return saved }
        return ActivityState(account: account)
    }

    /// Trakt's last-change times, or nil when it can't say (offline, an
    /// error, a reply that isn't JSON): then every part syncs, as it always did.
    private func lastActivities() async -> TraktActivities? {
        do {
            let data = try await client.get("sync/last_activities")
            return TraktActivities(data)
        } catch {
            Log.sync.notice("Trakt: no last activities, syncing everything: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Changes waiting here

    /// History records looked at for unsent changes; if every one of them
    /// changed since the last pass there may be more, so history counts as waiting.
    static let recentScan = 500

    /// The parts with something here that Trakt hasn't had: compared with
    /// what both sides agreed at the last pass, as if Trakt still held that.
    /// Only local data is read.
    func localChanges(listsOn: Bool) async throws -> Set<Section> {
        var out: Set<Section> = []

        let base = prefs.value([MediaKey].self, for: Keys.watchlistBase).map(Set.init)
        let watchlist = Set(try await store.watchlist().map(\.key).filter { $0.tmdbID != nil && $0.seriesKey == nil })
        if watchlist != base { out.insert(.watchlist) }

        if listsOn {
            let ids = prefs.value([String: Int].self, for: Keys.listIDs) ?? [:]
            let bases = prefs.value([String: [MediaKey]].self, for: Keys.listBases) ?? [:]
            for list in try await store.lists() {
                let entries = Set(try await store.entries(in: list.id).map(\.key).filter { $0.tmdbID != nil && $0.seriesKey == nil })
                if ids[list.id] == nil || bases[list.id].map(Set.init) != entries { out.insert(.lists); break }
            }
        }

        if let cursor = prefs.value(Date.self, for: Keys.historyCursor),
           let agreed = Self.dates(prefs.value([String: Date].self, for: Keys.historyBase)) {
            // Only records that changed here since the last pass can hold anything new.
            let recent = try await store.recent(limit: Self.recentScan)
            if recent.count == Self.recentScan, let oldest = recent.last, oldest.updatedAt > cursor {
                out.formUnion([.watchedMovies, .watchedEpisodes])
            } else {
                let changed = try await store.completedProgress(updatedAfter: cursor) + recent.filter { $0.updatedAt > cursor }
                let local = Dictionary(changed.filter { Self.syncsHistory($0.key) }.map { ($0.key, $0) }) { a, _ in a }
                let plan = HistoryReconcile.plan(local: local, remote: agreed.filter { local[$0.key] != nil }, base: agreed)
                for key in Set(plan.addRemote.keys).union(plan.removeRemote) {
                    out.insert(key.isMovie ? .watchedMovies : .watchedEpisodes)
                }
            }
        } else {
            out.formUnion([.watchedMovies, .watchedEpisodes])
        }

        if let cursor = prefs.value(Date.self, for: Keys.ratingsCursor) {
            for (key, rating) in ratings.all() where rating.updatedAt > cursor { out.insert(Self.ratingSection(key)) }
        } else {
            out.formUnion([.ratedMovies, .ratedShows, .ratedEpisodes])
        }
        return out
    }

    /// Which `sync/ratings/*` list a rating belongs to.
    static func ratingSection(_ key: MediaKey) -> Section {
        if key.seriesKey != nil { return .ratedEpisodes }
        return key.isSeries ? .ratedShows : .ratedMovies
    }

    // MARK: Watchlist

    private func syncWatchlist(_ report: inout Report) async throws {
        let remoteItems = try await remoteWatchlist()
        let remote = Set(remoteItems.keys)
        let localTitles = try await store.watchlist().filter { $0.key.tmdbID != nil && $0.key.seriesKey == nil }
        let local = Set(localTitles.map(\.key))
        let base = prefs.value([MediaKey].self, for: Keys.watchlistBase).map(Set.init)
        let plan = WatchlistReconcile.plan(local: local, remote: remote, base: base)

        if !plan.addRemote.isEmpty {
            _ = try await client.post("sync/watchlist", TraktItems(plan.addRemote))
            report.pushed += plan.addRemote.count
        }
        if !plan.removeRemote.isEmpty {
            _ = try await client.post("sync/watchlist/remove", TraktItems(plan.removeRemote))
            report.pushed += plan.removeRemote.count
        }
        let byKey = Dictionary(localTitles.map { ($0.key, $0) }) { a, _ in a }
        for key in plan.removeLocal {
            if let t = byKey[key] { try await store.setWatchlisted(t, false); report.applied += 1 }
        }
        let added = await titlesToAdd(plan.addLocal.sorted(), fallback: remoteItems)
        if !added.isEmpty {
            // One save for the lot: a first sync can add hundreds.
            try await store.setWatchlisted(added, true)
            report.applied += added.count
        }
        prefs.set(plan.agreed.sorted(), for: Keys.watchlistBase)
    }

    /// Full titles for keys added on Trakt, in the keys' order: the cache in one
    /// read, then `resolveTitle` for the rest a few at a time (each is a detail
    /// request), and Trakt's own sparse title where neither has one.
    private func titlesToAdd(_ keys: [MediaKey], fallback: [MediaKey: Title]) async -> [Title] {
        guard !keys.isEmpty else { return [] }
        let cached = (try? await store.titles(for: keys)) ?? [:]
        let missing = keys.filter { cached[$0] == nil }
        let resolve = resolveTitle
        let resolved = await withTaskGroup(of: (MediaKey, Title?).self, returning: [MediaKey: Title].self) { group in
            var out: [MediaKey: Title] = [:]
            var next = 0
            while next < min(6, missing.count) {
                let key = missing[next]
                group.addTask { (key, await resolve(key)) }
                next += 1
            }
            for await (key, title) in group {
                if let title { out[key] = title }
                if next < missing.count {
                    let key = missing[next]
                    group.addTask { (key, await resolve(key)) }
                    next += 1
                }
            }
            return out
        }
        return keys.compactMap { cached[$0] ?? resolved[$0] ?? fallback[$0] }
    }

    private func remoteWatchlist() async throws -> [MediaKey: Title] {
        var out: [MediaKey: Title] = [:]
        // Side by side: neither list waits for the other.
        async let movieData = client.get("sync/watchlist/movies")
        async let showData = client.get("sync/watchlist/shows")
        let movies = try decode([TraktListItem].self, try await movieData)
        let shows = try decode([TraktListItem].self, try await showData)
        for item in movies + shows {
            if let t = item.title { out[t.key] = t }
        }
        return out
    }

    // MARK: History

    /// Three-way merge of watched state (`HistoryReconcile`): plays go both
    /// ways, and so do removals (unwatching here, or removing a play on Trakt).
    /// Movies and episodes merge apart, so one that hasn't changed on either
    /// side isn't fetched; its agreed plays are kept as they were.
    private func syncHistory(movies: Bool, episodes: Bool, started: Date, _ report: inout Report) async throws {
        func included(_ key: MediaKey) -> Bool { key.isMovie ? movies : episodes }
        let watched = try await remoteWatched(movies: movies, episodes: episodes)
        let allBase = Self.dates(prefs.value([String: Date].self, for: Keys.historyBase))
        let base = allBase?.filter { included($0.key) }
        let all = try await store.recent(limit: 100_000).filter { Self.syncsHistory($0.key) && included($0.key) }
        let local = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })

        let plan = HistoryReconcile.plan(local: local, remote: watched, base: base)
        report.applied += try await store.importCompleted(plan.importLocal)
        for key in plan.markLocalUnwatched.sorted() {
            let old = local[key]
            _ = try await store.save(WatchProgress(key: key, position: 0, duration: old?.duration, updatedAt: now()))
            report.applied += 1
        }
        let adds = plan.addRemote.sorted { $0.key < $1.key }.compactMap { key, at in
            local[key].map { p -> WatchProgress in var p = p; p.updatedAt = at; return p }
        }
        for batch in adds.chunked(500) {
            _ = try await client.post("sync/history", TraktHistory(Array(batch)))
            report.pushed += batch.count
        }
        if !plan.removeRemote.isEmpty {
            _ = try await client.post("sync/history/remove", TraktEpisodeItems(plan.removeRemote))
            report.pushed += plan.removeRemote.count
        }
        let untouched = allBase?.filter { !included($0.key) } ?? [:]
        prefs.set(Self.raw(plan.agreed.merging(untouched) { a, _ in a }), for: Keys.historyBase)
        prefs.set(started, for: Keys.historyCursor)
    }

    static func dates(_ raw: [String: Date]?) -> [MediaKey: Date]? {
        raw.map { Dictionary(uniqueKeysWithValues: $0.map { (MediaKey(rawValue: $0.key), $0.value) }) }
    }

    static func raw(_ dates: [MediaKey: Date]) -> [String: Date] {
        Dictionary(uniqueKeysWithValues: dates.map { ($0.key.rawValue, $0.value) })
    }

    /// TMDB-matched movies and episodes take part in history sync.
    static func syncsHistory(_ key: MediaKey) -> Bool {
        key.tmdbID != nil && (key.seriesKey != nil || key.isMovie)
    }

    private func remoteWatched(movies: Bool, episodes: Bool) async throws -> [MediaKey: Date] {
        struct Movie: Decodable { let last_watched_at: String?; let movie: TraktMedia }
        struct Show: Decodable {
            struct Season: Decodable {
                struct Episode: Decodable { let number: Int; let last_watched_at: String? }
                let number: Int; let episodes: [Episode]
            }
            let show: TraktMedia; let seasons: [Season]?
        }
        var out: [MediaKey: Date] = [:]
        if movies {
            for m in try decode([Movie].self, try await client.get("sync/watched/movies")) {
                guard let id = m.movie.ids.tmdb, let at = m.last_watched_at.flatMap(TraktDate.parse) else { continue }
                out[.movie(tmdbID: id)] = at
            }
        }
        guard episodes else { return out }
        for s in try decode([Show].self, try await client.get("sync/watched/shows")) {
            guard let id = s.show.ids.tmdb else { continue }
            for season in s.seasons ?? [] where season.number > 0 {
                for ep in season.episodes {
                    guard let at = ep.last_watched_at.flatMap(TraktDate.parse) else { continue }
                    out[.episode(seriesID: id, season: season.number, episode: ep.number)] = at
                }
            }
        }
        return out
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw TraktError.decoding(String(describing: T.self)) }
    }

    enum Keys {
        static let watchlistBase = "bluebox.trakt.watchlistBase"
        static let historyCursor = "bluebox.trakt.historyCursor"
        static let historyBase = "bluebox.trakt.historyBase"
        static let ratingsBase = "bluebox.trakt.ratingsBase"
        static let ratingsCursor = "bluebox.trakt.ratingsCursor"
        /// [MediaKey: Date]: plays Trakt should hear about (scrobbles that couldn't be sent).
        static let outbox = "bluebox.trakt.outbox"
        /// Bool: your own lists sync with Trakt custom lists too (off unless turned on).
        static let listsEnabled = TraktSync.syncListsKey
        /// [list ID: Trakt list ID]: which Trakt list each of yours is.
        static let listIDs = "bluebox.trakt.listIDs"
        /// [list ID: [MediaKey]]: what both sides held after the last sync, per list.
        static let listBases = "bluebox.trakt.listBases"
        /// ActivityState: Trakt's last-change times at the last pass, and when it ran.
        static let activities = "bluebox.trakt.activities"
    }

    // MARK: Lists

    /// Each of your lists against a private Trakt list of the same name, with
    /// My List's three-way merge per list. A list made here is created on
    /// Trakt (or matched to one of yours there by name, the first time). Lists
    /// that exist only on Trakt aren't brought in, and deleting a list on
    /// either side never deletes the other: a list deleted here just stops
    /// syncing, and one deleted on Trakt is made again from this side.
    private func syncLists(_ report: inout Report) async throws {
        let local = try await store.lists()
        var ids = prefs.value([String: Int].self, for: Keys.listIDs) ?? [:]
        var bases = prefs.value([String: [MediaKey]].self, for: Keys.listBases) ?? [:]
        let liveIDs = Set(local.map(\.id))
        ids = ids.filter { liveIDs.contains($0.key) }
        bases = bases.filter { liveIDs.contains($0.key) }

        let remoteLists = try decode([TraktCustomList].self, try await client.get("users/me/lists"))
        let remoteIDs = Set(remoteLists.map(\.ids.trakt))
        for list in local {
            let traktID: Int
            if let known = ids[list.id], remoteIDs.contains(known) {
                traktID = known
            } else {
                bases[list.id] = nil  // new to Trakt (or gone from it): the first sync only adds
                let taken = Set(ids.values)
                if let same = remoteLists.first(where: { $0.name == list.name && !taken.contains($0.ids.trakt) }) {
                    traktID = same.ids.trakt
                } else {
                    let made = try await client.post("users/me/lists", TraktNewList(name: list.name))
                    traktID = try decode(TraktCustomList.self, made).ids.trakt
                }
                ids[list.id] = traktID
            }
            try await syncList(list, traktID: traktID, bases: &bases, &report)
            // Saved per list, so a failure part-way keeps what was already agreed.
            prefs.set(ids, for: Keys.listIDs)
            prefs.set(bases, for: Keys.listBases)
        }
        prefs.set(ids, for: Keys.listIDs)
        prefs.set(bases, for: Keys.listBases)
    }

    private func syncList(_ list: UserList, traktID: Int, bases: inout [String: [MediaKey]], _ report: inout Report) async throws {
        let path = "users/me/lists/\(traktID)/items"
        var remoteItems: [MediaKey: Title] = [:]
        for item in try decode([TraktListItem].self, try await client.get(path)) {
            if let t = item.title { remoteItems[t.key] = t }
        }
        let entries = try await store.entries(in: list.id).filter { $0.key.tmdbID != nil && $0.key.seriesKey == nil }
        let plan = WatchlistReconcile.plan(local: Set(entries.map(\.key)), remote: Set(remoteItems.keys),
                                           base: bases[list.id].map(Set.init))

        if !plan.addRemote.isEmpty {
            _ = try await client.post(path, TraktItems(plan.addRemote))
            report.pushed += plan.addRemote.count
        }
        if !plan.removeRemote.isEmpty {
            _ = try await client.post(path + "/remove", TraktItems(plan.removeRemote))
            report.pushed += plan.removeRemote.count
        }
        if !plan.removeLocal.isEmpty {
            try await store.removeFromList(plan.removeLocal.sorted(), listID: list.id)
            report.applied += plan.removeLocal.count
        }
        for title in await titlesToAdd(plan.addLocal.sorted(), fallback: remoteItems) {
            try await store.setOnList(title, listID: list.id, true)
            report.applied += 1
        }
        bases[list.id] = plan.agreed.sorted()
    }

    // MARK: Ratings

    /// Ratings here (1–10). Setting one marks it for the next sync.
    public func rating(for key: MediaKey) -> Int? { ratings.all()[key]?.rating }

    public func setRating(_ rating: Int?, for key: MediaKey) {
        ratings.set(rating.map { min(max($0, 1), 10) }, for: key, at: now())
    }

    /// Movies, shows and episodes merge apart (like history), so only the
    /// kinds in `kinds` are fetched; the others' agreed ratings stay as they were.
    private func syncRatings(_ kinds: Set<Section>, started: Date, _ report: inout Report) async throws {
        func included(_ key: MediaKey) -> Bool { kinds.contains(Self.ratingSection(key)) }
        let remote = try await remoteRatings(kinds)
        let local = ratings.all().filter { included($0.key) }
        let allBase = Self.dates(prefs.value([String: Date].self, for: Keys.ratingsBase))
        let base = allBase?.filter { included($0.key) }
        let plan = RatingsReconcile.plan(local: local, remote: remote, base: base)
        if !plan.setRemote.isEmpty {
            _ = try await client.post("sync/ratings", TraktRatingItems(plan.setRemote.compactMapValues { l in
                l.rating.map { ($0, l.updatedAt) }
            }))
            report.pushed += plan.setRemote.count
        }
        if !plan.removeRemote.isEmpty {
            _ = try await client.post("sync/ratings/remove", TraktRatingItems(Dictionary(uniqueKeysWithValues: plan.removeRemote.map { ($0, (0, started)) })))
            report.pushed += plan.removeRemote.count
        }
        for (key, r) in plan.setLocal { ratings.set(r.rating, for: key, at: r.ratedAt); report.applied += 1 }
        for key in plan.removeLocal { ratings.set(nil, for: key, at: started); report.applied += 1 }
        // Markers set after this pass started haven't reached Trakt yet: they stay for the next one.
        ratings.dropRemovalMarkers(through: started)
        let untouched = allBase?.filter { !included($0.key) } ?? [:]
        prefs.set(Self.raw(plan.agreed.merging(untouched) { a, _ in a }), for: Keys.ratingsBase)
        prefs.set(started, for: Keys.ratingsCursor)
    }

    private func remoteRatings(_ kinds: Set<Section>) async throws -> [MediaKey: RemoteRating] {
        struct Entry: Decodable {
            struct Episode: Decodable { let season: Int?; let number: Int? }
            let rated_at: String?; let rating: Int; let type: String?
            let movie: TraktMedia?; let show: TraktMedia?; let episode: Episode?
        }
        var out: [MediaKey: RemoteRating] = [:]
        let paths: [(Section, String)] = [(.ratedMovies, "movies"), (.ratedShows, "shows"), (.ratedEpisodes, "episodes")]
        for (section, kind) in paths where kinds.contains(section) {
            for e in try decode([Entry].self, try await client.get("sync/ratings/\(kind)")) {
                let at = e.rated_at.flatMap(TraktDate.parse) ?? .distantPast
                let key: MediaKey?
                switch kind {
                case "movies": key = e.movie?.ids.tmdb.map { .movie(tmdbID: $0) }
                case "shows": key = e.show?.ids.tmdb.map { .series(tmdbID: $0) }
                default:
                    if let id = e.show?.ids.tmdb, let s = e.episode?.season, let n = e.episode?.number {
                        key = .episode(seriesID: id, season: s, episode: n)
                    } else { key = nil }
                }
                if let key { out[key] = RemoteRating(rating: e.rating, ratedAt: at) }
            }
        }
        return out
    }

    // MARK: Scrobbling and the outbox

    public enum ScrobbleAction: String, Sendable { case start, pause, stop }

    /// Tells Trakt what's playing. A stop at 80% or more counts as a play on
    /// Trakt; if it can't be sent (offline, Trakt down), the play is kept and
    /// sent with the next sync. Start and pause are only live status, so a
    /// failed one is dropped.
    public func scrobble(_ action: ScrobbleAction, key: MediaKey, progress: Double) async {
        guard Self.syncsHistory(key) || key.imdbID != nil, await client.isConnected else { return }
        let percent = min(max(progress, 0), 100)
        do {
            try await client.scrobble(action.rawValue, TraktScrobbleBody(key: key, progress: percent))
        } catch {
            guard action == .stop, percent >= 80, Self.syncsHistory(key) else { return }
            var outbox = prefs.value([String: Date].self, for: Keys.outbox) ?? [:]
            outbox[key.rawValue] = now()
            prefs.set(outbox, for: Keys.outbox)
        }
    }

    /// Plays waiting from scrobbles that couldn't be sent.
    public var pendingPlays: Int { (prefs.value([String: Date].self, for: Keys.outbox) ?? [:]).count }

    private func flushOutbox(_ report: inout Report) async throws {
        let outbox = prefs.value([String: Date].self, for: Keys.outbox) ?? [:]
        guard !outbox.isEmpty else { return }
        let plays = outbox.map { WatchProgress(key: MediaKey(rawValue: $0.key), position: 1, duration: 1, isCompleted: true, updatedAt: $0.value) }
        _ = try await client.post("sync/history", TraktHistory(plays))
        report.pushed += plays.count
        prefs.set([String: Date]?.none, for: Keys.outbox)
    }
}

/// Ratings here, with removal markers, in preferences (Trakt syncs the
/// default profile only, like the rest of Trakt sync).
public final class TraktRatingsStore: @unchecked Sendable {
    private let prefs: PreferencesStore
    private let lock = NSLock()
    static let key = "bluebox.trakt.ratings"

    public init(prefs: PreferencesStore) { self.prefs = prefs }

    public func all() -> [MediaKey: LocalRating] {
        lock.withLock {
            let raw = prefs.value([String: LocalRating].self, for: Self.key) ?? [:]
            return Dictionary(uniqueKeysWithValues: raw.map { (MediaKey(rawValue: $0.key), $0.value) })
        }
    }

    public func set(_ rating: Int?, for key: MediaKey, at date: Date) {
        lock.withLock {
            var raw = prefs.value([String: LocalRating].self, for: Self.key) ?? [:]
            raw[key.rawValue] = LocalRating(rating: rating, updatedAt: date)
            prefs.set(raw, for: Self.key)
        }
    }

    /// Once removals have reached Trakt, the markers aren't needed. Only those
    /// made by `date` go: a later one hasn't been sent yet.
    func dropRemovalMarkers(through date: Date) {
        lock.withLock {
            let raw = (prefs.value([String: LocalRating].self, for: Self.key) ?? [:])
                .filter { $0.value.rating != nil || $0.value.updatedAt > date }
            prefs.set(raw, for: Self.key)
        }
    }
}

/// The watchlist three-way merge, kept pure for testing.
public enum WatchlistReconcile {
    public struct Plan: Equatable, Sendable {
        public var addRemote: Set<MediaKey> = []
        public var removeRemote: Set<MediaKey> = []
        public var addLocal: Set<MediaKey> = []
        public var removeLocal: Set<MediaKey> = []
        /// What both sides hold once the plan is applied.
        public var agreed: Set<MediaKey> = []
    }

    /// `base` is what both sides held after the last sync, or nil before the first.
    public static func plan(local: Set<MediaKey>, remote: Set<MediaKey>, base: Set<MediaKey>?) -> Plan {
        var p = Plan()
        guard let base else {
            p.addRemote = local.subtracting(remote)
            p.addLocal = remote.subtracting(local)
            p.agreed = local.union(remote)
            return p
        }
        p.addRemote = local.subtracting(remote).subtracting(base)
        p.removeLocal = local.intersection(base).subtracting(remote)
        p.addLocal = remote.subtracting(local).subtracting(base)
        p.removeRemote = remote.intersection(base).subtracting(local)
        p.agreed = local.union(p.addLocal).subtracting(p.removeLocal)
        return p
    }
}

// MARK: Wire format

/// `GET sync/last_activities`: when each part of the account last changed on
/// Trakt (`{ all, movies: { watched_at, rated_at, watchlisted_at, … },
/// episodes: {…}, shows: {…}, lists: { updated_at, … }, watchlist: { updated_at } }`).
/// The times are kept as Trakt's own strings and only compared for equality,
/// so a format change can't confuse anything; a missing one counts as changed.
struct TraktActivities: Sendable, Equatable {
    let fields: [String: [String: String]]

    init?(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var fields: [String: [String: String]] = [:]
        for (group, value) in object {
            if let values = value as? [String: Any] { fields[group] = values.compactMapValues { $0 as? String } }
        }
        self.fields = fields
    }

    /// One part's time, or nil when Trakt didn't say.
    func stamp(_ section: TraktSync.Section) -> String? {
        func field(_ group: String, _ name: String) -> String? { fields[group]?[name] }
        switch section {
        case .watchlist:
            // My List holds movies and shows. `watchlist.updated_at` is newer
            // and only adds to the stamp when it's there.
            guard let movies = field("movies", "watchlisted_at"), let shows = field("shows", "watchlisted_at") else { return nil }
            return [movies, shows, field("watchlist", "updated_at") ?? ""].joined(separator: "|")
        case .watchedMovies: return field("movies", "watched_at")
        case .watchedEpisodes: return field("episodes", "watched_at")
        case .ratedMovies: return field("movies", "rated_at")
        case .ratedShows: return field("shows", "rated_at")
        case .ratedEpisodes: return field("episodes", "rated_at")
        case .lists: return field("lists", "updated_at")
        }
    }
}

struct TraktIDs: Codable, Sendable {
    var tmdb: Int?
    var imdb: String?
    init(tmdb: Int? = nil, imdb: String? = nil) { self.tmdb = tmdb; self.imdb = imdb }

    /// IDs of a movie or series key (TMDB or IMDb).
    init?(_ key: MediaKey) {
        if let id = key.tmdbID { self.init(tmdb: id) } else if let id = key.imdbID { self.init(imdb: id) } else { return nil }
    }
}

/// `/scrobble/*` body: a movie, or a show plus the episode's numbers.
struct TraktScrobbleBody: Encodable {
    struct Media: Encodable { let ids: TraktIDs }
    struct Episode: Encodable { let season: Int; let number: Int }
    let movie: Media?
    let show: Media?
    let episode: Episode?
    let progress: Double

    init(key: MediaKey, progress: Double) {
        self.progress = (progress * 100).rounded() / 100
        if let series = key.seriesKey, let n = key.episodeNumbers, let ids = TraktIDs(series) {
            movie = nil; show = Media(ids: ids); episode = Episode(season: n.season, number: n.episode)
        } else {
            movie = TraktIDs(key).map(Media.init); show = nil; episode = nil
        }
    }
}

/// Movies, shows and episodes by ID for `/sync/history/remove`.
struct TraktEpisodeItems: Encodable {
    struct Item: Encodable { let ids: TraktIDs }
    struct EpisodeNumber: Encodable { let number: Int }
    struct Season: Encodable { let number: Int; let episodes: [EpisodeNumber] }
    struct Show: Encodable { let ids: TraktIDs; let seasons: [Season] }
    let movies: [Item]
    let shows: [Show]

    init(_ keys: Set<MediaKey>) {
        movies = keys.filter(\.isMovie).sorted().compactMap { TraktIDs($0).map(Item.init) }
        var shows: [Int: [Int: [Int]]] = [:]
        for key in keys {
            guard let id = key.seriesKey?.tmdbID, let n = key.episodeNumbers else { continue }
            shows[id, default: [:]][n.season, default: []].append(n.episode)
        }
        self.shows = shows.keys.sorted().map { id in
            Show(ids: TraktIDs(tmdb: id), seasons: shows[id]!.keys.sorted().map { s in
                Season(number: s, episodes: shows[id]![s]!.sorted().map(EpisodeNumber.init))
            })
        }
    }
}

/// `/sync/ratings` (and `/remove`) body: movies, shows, and episodes nested by show and season.
struct TraktRatingItems: Encodable {
    struct Rated: Encodable { let ids: TraktIDs; let rating: Int?; let rated_at: String? }
    struct RatedEpisode: Encodable { let number: Int; let rating: Int?; let rated_at: String? }
    struct Season: Encodable { let number: Int; let episodes: [RatedEpisode] }
    struct Show: Encodable {
        let ids: TraktIDs; let rating: Int?; let rated_at: String?; let seasons: [Season]?
    }
    let movies: [Rated]
    let shows: [Show]

    /// `ratings` is key → (rating, when). A rating of 0 means "remove" (no rating sent).
    init(_ ratings: [MediaKey: (Int, Date)]) {
        func fields(_ r: (Int, Date)) -> (Int?, String?) { r.0 > 0 ? (r.0, TraktDate.format(r.1)) : (nil, nil) }
        movies = ratings.filter { $0.key.isMovie }.sorted { $0.key < $1.key }.compactMap { key, r in
            TraktIDs(key).map { let f = fields(r); return Rated(ids: $0, rating: f.0, rated_at: f.1) }
        }
        var showRatings: [Int: (Int, Date)] = [:]
        var episodes: [Int: [Int: [RatedEpisode]]] = [:]
        for (key, r) in ratings {
            if key.isSeries, let id = key.tmdbID {
                showRatings[id] = r
            } else if let id = key.seriesKey?.tmdbID, let n = key.episodeNumbers {
                let f = fields(r)
                episodes[id, default: [:]][n.season, default: []].append(RatedEpisode(number: n.episode, rating: f.0, rated_at: f.1))
            }
        }
        shows = Set(showRatings.keys).union(episodes.keys).sorted().map { id in
            let f = showRatings[id].map(fields) ?? (nil, nil)
            let seasons = episodes[id].map { s in
                s.keys.sorted().map { Season(number: $0, episodes: s[$0]!.sorted { $0.number < $1.number }) }
            }
            return Show(ids: TraktIDs(tmdb: id), rating: f.0, rated_at: f.1, seasons: seasons)
        }
    }
}

struct TraktMedia: Decodable, Sendable {
    let title: String?
    let year: Int?
    let ids: TraktIDs
}

struct TraktListItem: Decodable, Sendable {
    let type: String
    let movie: TraktMedia?
    let show: TraktMedia?

    /// A bare title from the list entry, used when nothing better is available.
    var title: Title? {
        let (media, kind): (TraktMedia?, TitleKind) = type == "movie" ? (movie, .movie) : (show, .series)
        guard let media, let id = media.ids.tmdb, type == "movie" || type == "show" else { return nil }
        let key: MediaKey = kind == .movie ? .movie(tmdbID: id) : .series(tmdbID: id)
        let date = media.year.flatMap { DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .gmt, year: $0, month: 1, day: 1).date }
        return Title(key: key, kind: kind, name: media.title ?? "Untitled", releaseDate: date)
    }
}

/// One of your custom lists on Trakt (`users/me/lists`).
struct TraktCustomList: Decodable, Sendable {
    struct IDs: Decodable, Sendable { let trakt: Int }
    let name: String
    let ids: IDs
}

/// `POST users/me/lists`: a new list only you can see.
struct TraktNewList: Encodable {
    let name: String
    var privacy = "private"
}

/// `{ movies: [...], shows: [...] }` for watchlist add/remove.
struct TraktItems: Encodable {
    struct Item: Encodable { let ids: TraktIDs }
    let movies: [Item]
    let shows: [Item]
    init(_ keys: Set<MediaKey>) {
        movies = keys.filter { $0.rawValue.hasPrefix("tmdb:movie:") }.sorted().compactMap { $0.tmdbID.map { Item(ids: TraktIDs(tmdb: $0)) } }
        shows = keys.filter { $0.rawValue.hasPrefix("tmdb:tv:") }.sorted().compactMap { $0.tmdbID.map { Item(ids: TraktIDs(tmdb: $0)) } }
    }
}

/// `/sync/history` body: movies with a watch time, episodes grouped by show and season.
struct TraktHistory: Encodable {
    struct Movie: Encodable { let ids: TraktIDs; let watched_at: String }
    struct Episode: Encodable { let number: Int; let watched_at: String }
    struct Season: Encodable { let number: Int; let episodes: [Episode] }
    struct Show: Encodable { let ids: TraktIDs; let seasons: [Season] }
    let movies: [Movie]
    let shows: [Show]

    init(_ items: [WatchProgress]) {
        var movies: [Movie] = []
        var shows: [Int: [Int: [Episode]]] = [:]
        for p in items.sorted(by: { $0.key < $1.key }) {
            let at = TraktDate.format(p.updatedAt)
            if let series = p.key.seriesKey?.tmdbID, let n = p.key.episodeNumbers {
                shows[series, default: [:]][n.season, default: []].append(Episode(number: n.episode, watched_at: at))
            } else if let id = p.key.tmdbID {
                movies.append(Movie(ids: TraktIDs(tmdb: id), watched_at: at))
            }
        }
        self.movies = movies
        self.shows = shows.keys.sorted().map { id in
            Show(ids: TraktIDs(tmdb: id), seasons: shows[id]!.keys.sorted().map { Season(number: $0, episodes: shows[id]![$0]!) })
        }
    }
}

enum TraktDate {
    static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func format(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }
}
