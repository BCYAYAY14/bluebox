import Domain
@testable import Features
import Foundation
import Metadata
import Persistence
import Testing
import TestingSupport

// Home on the device (design questions 13–17): scoring, row order, Continue
// Watching's next episode, hiding, the per-profile file, and what it costs.

private let now = ISO8601DateFormatter().date(from: "2026-10-29T12:00:00Z")!
private let day: TimeInterval = 86_400

private func movie(_ id: Int, _ name: String? = nil, genres: [Int], rating: Double? = nil, released: Date? = nil) -> Title {
    Title(key: .movie(tmdbID: id), kind: .movie, name: name ?? "M\(id)", releaseDate: released, genreIDs: genres, voteAverage: rating)
}

private func finished(_ key: MediaKey, daysAgo: Double) -> WatchProgress {
    WatchProgress(key: key, position: 3600, duration: 3600, isCompleted: true, updatedAt: now.addingTimeInterval(-daysAgo * day))
}

private func partway(_ key: MediaKey, _ fraction: Double, daysAgo: Double) -> WatchProgress {
    WatchProgress(key: key, position: 3600 * fraction, duration: 3600, updatedAt: now.addingTimeInterval(-daysAgo * day))
}

@Suite struct TasteScoringTests {
    @Test func aWatchCountsHalfAsMuchEveryThirtyDays() {
        #expect(TasteRules.decay(since: now, now: now) == 1)
        #expect(abs(TasteRules.decay(since: now.addingTimeInterval(-30 * day), now: now) - 0.5) < 1e-9)
        #expect(abs(TasteRules.decay(since: now.addingTimeInterval(-60 * day), now: now) - 0.25) < 1e-9)
        // A clock that's behind doesn't make a watch count more than new.
        #expect(TasteRules.decay(since: now.addingTimeInterval(day), now: now) == 1)
    }

    @Test func finishedCountsDoublePastAQuarterAndThumbsChangeIt() {
        #expect(TasteRules.weight(base: 1, rating: nil) == 1)
        #expect(TasteRules.weight(base: 2, rating: nil) == 2)
        #expect(TasteRules.weight(base: 1, rating: RatingThumb.up.rating) == 2)      // a thumbs-up doubles it…
        #expect(TasteRules.weight(base: 2, rating: RatingThumb.up.rating) == 3)      // …up to Love's 3
        #expect(TasteRules.weight(base: 1, rating: RatingThumb.love.rating) == 3)
        #expect(TasteRules.weight(base: 2, rating: RatingThumb.down.rating) == -2)   // Not for Me counts against
    }

    @Test func historyGroupsEpisodesByShowAndIgnoresBarelyStarted() {
        let show = MediaKey.series(tmdbID: 7)
        let records = [
            finished(show.episode(season: 1, episode: 1)!, daysAgo: 3),
            finished(show.episode(season: 1, episode: 2)!, daysAgo: 2),
            partway(show.episode(season: 1, episode: 3)!, 0.5, daysAgo: 1),
            partway(.movie(tmdbID: 1), 0.3, daysAgo: 5),
            partway(.movie(tmdbID: 2), 0.1, daysAgo: 0),
        ]
        let watched = TasteRules.watched(records)
        #expect(watched.map(\.key) == [.movie(tmdbID: 2), show, .movie(tmdbID: 1)])
        #expect(watched.map(\.base) == [0, 1, 1])   // two episodes isn't "finished" a show; 10% isn't watched
        let three = TasteRules.watched(records + [finished(show.episode(season: 1, episode: 4)!, daysAgo: 0)])
        #expect(three.first { $0.key == show }?.base == 2)
    }

    @Test func affinityWeighsRecencyAndThumbs() {
        let scifi = MediaKey.movie(tmdbID: 1), drama = MediaKey.movie(tmdbID: 2), comedy = MediaKey.movie(tmdbID: 3)
        let watched = TasteRules.watched([finished(scifi, daysAgo: 0), partway(drama, 0.5, daysAgo: 30), finished(comedy, daysAgo: 0)])
        let genres: [MediaKey: [Int]] = [scifi: [878], drama: [18], comedy: [35]]
        let ratings = [comedy: RatingEntry(rating: RatingThumb.down.rating, date: now)]
        let a = TasteRules.affinity(watched: watched, ratings: ratings, genres: genres, now: now)
        #expect(a[878] == 2)
        #expect(abs((a[18] ?? 0) - 0.5) < 1e-9)    // past 25% (1), a month ago (× 0.5)
        #expect(a[35] == -2)
        // Rated without watching: counts from when it was rated.
        let liked = MediaKey.movie(tmdbID: 9)
        let b = TasteRules.affinity(watched: [], ratings: [liked: RatingEntry(rating: RatingThumb.love.rating, date: now.addingTimeInterval(-30 * day))],
                                    genres: [liked: [9648]], now: now)
        #expect(b[9648] == 1.5)
    }

    @Test func theScoreIsGenreAffinityOverRootNPlusRatingAndNewness() {
        let affinity: [Int: Double] = [878: 2, 18: 0.5]
        let t = movie(10, genres: [878, 18], rating: 8)
        let s = TopPicks.score(t, affinity: affinity, now: now)
        #expect(abs(s.score - ((2 + 0.5) / 2.0.squareRoot() + 0.3 * 2)) < 1e-9)
        #expect(s.genre == 878)
        let new = movie(11, genres: [878], rating: 6, released: now.addingTimeInterval(-5 * day))
        #expect(abs(TopPicks.score(new, affinity: affinity, now: now).score - (2 + 0.5)) < 1e-9)
    }

    @Test func picksLeaveOutWhatYouveSeenAndExplainThemselves() {
        let affinity: [Int: Double] = [878: 2, 9648: 1, 35: -2]
        let names = [878: "Science Fiction", 9648: "Mystery", 35: "Comedy"]
        let candidates = [
            movie(1, genres: [878], rating: 7), movie(2, genres: [9648], rating: 9), movie(3, genres: [35], rating: 9),
            movie(4, genres: [878], rating: 7), movie(5, genres: [99], rating: 9),
        ]
        let picks = TopPicks.picks(candidates: candidates, affinity: affinity, excluded: [.movie(tmdbID: 4)], genreNames: names, now: now)
        #expect(picks.map(\.title.key) == [.movie(tmdbID: 1), .movie(tmdbID: 2)])  // no comedy (disliked), no unrelated genre
        #expect(picks.map(\.reason) == ["Because you like Sci-Fi", "Because you like Mystery"])
        #expect(TopPicks.reason(genre: 12345, names: [:]) == "Picked for you")
    }

    @Test func aThumbsUpReordersThePicks() {
        let scifi = MediaKey.movie(tmdbID: 1), mystery = MediaKey.movie(tmdbID: 2)
        let watched = TasteRules.watched([finished(scifi, daysAgo: 1), finished(mystery, daysAgo: 1)])
        let genres: [MediaKey: [Int]] = [scifi: [878], mystery: [9648]]
        let candidates = [movie(10, genres: [878], rating: 7), movie(11, genres: [9648], rating: 7)]
        func first(_ ratings: [MediaKey: RatingEntry]) -> MediaKey? {
            let a = TasteRules.affinity(watched: watched, ratings: ratings, genres: genres, now: now)
            return TopPicks.picks(candidates: candidates, affinity: a, excluded: [], genreNames: [:], now: now).first?.title.key
        }
        #expect(first([mystery: RatingEntry(rating: RatingThumb.love.rating, date: now)]) == .movie(tmdbID: 11))
        #expect(first([scifi: RatingEntry(rating: RatingThumb.love.rating, date: now)]) == .movie(tmdbID: 10))
    }

    @Test func noMoreThanTwoFromOneFranchise() {
        let films = ["Dune", "Dune: Part Two", "Dune: Part Three", "Arrival"].enumerated().map { i, n in movie(i + 1, n, genres: [878]) }
        let picks = TopPicks.picks(candidates: films, affinity: [878: 1], excluded: [], genreNames: [:], now: now)
        #expect(picks.count == 3 && picks.contains { $0.title.name == "Arrival" })
        #expect(picks.filter { $0.title.name.hasPrefix("Dune") }.count == 2)
        #expect(TopPicks.franchise("Toy Story 3") == "toy story")
    }

    @Test func littleHistoryMeansNoPersonalRows() {
        let one = TasteRules.watched([finished(.movie(tmdbID: 1), daysAgo: 1)])
        #expect(!TasteRules.hasEnoughHistory(one, ratings: [:]))
        let two = TasteRules.watched([finished(.movie(tmdbID: 1), daysAgo: 1), partway(.movie(tmdbID: 2), 0.4, daysAgo: 1)])
        #expect(TasteRules.hasEnoughHistory(two, ratings: [:]))
    }

    @Test func genreRowsFollowYourTasteWithTheSameCount() {
        let all = [Genre(id: 16, name: "Animation"), Genre(id: 35, name: "Comedy"), Genre(id: 18, name: "Drama"),
                   Genre(id: 9648, name: "Mystery"), Genre(id: 878, name: "Science Fiction"), Genre(id: 53, name: "Thriller"),
                   Genre(id: 27, name: "Horror"), Genre(id: 10765, name: "Sci-Fi & Fantasy")]
        // No taste: today's fixed rows, in the genre list's order.
        #expect(GenreRowOrder.pick(available: all, affinity: [:], kind: .movie, count: 3).map(\.id) == [16, 35, 18])
        // Horror first, then the fixed ones.
        #expect(GenreRowOrder.pick(available: all, affinity: [27: 3, 35: -1], kind: .movie, count: 3).map(\.id) == [27, 16, 35])
        // TV maps film Sci-Fi onto Sci-Fi & Fantasy.
        #expect(GenreRowOrder.pick(available: all, affinity: [878: 2], kind: .series, count: 2).map(\.id) == [10765, 16])
    }
}

@MainActor
@Suite struct HomeRowOrderTests {
    private func row(_ id: String, _ ids: [Int] = [1]) -> HomeRow {
        HomeRow(id: id, title: id, titles: ids.map { movie($0, genres: []) })
    }

    @Test func personalAndEditorialRowsTakeTurns() {
        let editorial = ["trending", "top-series", "movies", "series", "top-movies", "acclaimed"].map { row($0) }
        let personal = ["top-picks", "because-1", "because-2"].map { row($0) }
        let out = HomeLayout.interleave(editorial: editorial, personal: personal).map(\.id)
        #expect(out == ["trending", "top-series", "top-picks", "movies", "because-1", "series", "because-2", "top-movies", "acclaimed"])
    }

    @Test func withNoHistoryHomeLooksLikeToday() {
        let editorial = ["a", "b", "c"].map { row($0) }
        #expect(HomeLayout.interleave(editorial: editorial, personal: []).map(\.id) == ["a", "b", "c"])
        // Short editorial (a failed list): personal rows still all show.
        #expect(HomeLayout.interleave(editorial: [row("a")], personal: [row("p"), row("q")]).map(\.id) == ["a", "p", "q"])
    }

    @Test func hiddenTitlesLeaveEveryRowAndEmptyRowsGo() {
        let rows = [row("a", [1, 2, 3]), row("b", [2])]
        let out = HomeLayout.hiding([.movie(tmdbID: 2)], from: rows)
        #expect(out.map(\.id) == ["a"])
        #expect(out[0].titles.compactMap(\.key.tmdbID) == [1, 3])
    }

    @Test func personalRowTitlesGoThroughOneHelper() {
        #expect(HomeRowTitles.topPicks(.makeDefault()) == "Top Picks for You")
        let sam = Profile(id: "s", name: "Sam", updatedAt: now)
        #expect(HomeRowTitles.topPicks(sam) == "Top Picks for Sam")
        #expect(HomeRowTitles.becauseYouWatched("Sintel") == "Because You Watched Sintel")
        #expect(HomeRowTitles.continueWatching(sam) == "Continue Watching")
    }
}

@Suite struct ContinueWatchingNextEpisodeTests {
    let show = MediaKey.series(tmdbID: 5)
    let seasons = [SeasonSummary(number: 1, name: "S1", episodeCount: 3), SeasonSummary(number: 2, name: "S2", episodeCount: 8)]
    func ep(_ s: Int, _ e: Int) -> MediaKey { show.episode(season: s, episode: e)! }

    @Test func aFinishedEpisodeMovesOnToTheNextOne() {
        let done = finished(ep(1, 2), daysAgo: 1)
        let out = ContinueWatchingRules.build(inProgress: [], recent: [done], shows: [show: .init(seasons: seasons)], now: now)
        #expect(out.count == 1)
        #expect(out[0].next == .init(key: ep(1, 3), season: 1, episode: 3, isNew: false))
        // Across a season.
        let finale = ContinueWatchingRules.build(inProgress: [], recent: [finished(ep(1, 3), daysAgo: 1)],
                                                 shows: [show: .init(seasons: seasons)], now: now)
        #expect(finale.first?.next?.key == ep(2, 1))
    }

    @Test func caughtUpShowsLeaveTheRow() {
        // The last listed episode.
        #expect(ContinueWatchingRules.build(inProgress: [], recent: [finished(ep(2, 8), daysAgo: 1)],
                                            shows: [show: .init(seasons: seasons)], now: now).isEmpty)
        // Listed but not aired yet.
        #expect(ContinueWatchingRules.build(inProgress: [], recent: [finished(ep(2, 4), daysAgo: 1)],
                                            shows: [show: .init(seasons: seasons, lastAired: ep(2, 4))], now: now).isEmpty)
        // No season list, but the tracker says that was the latest.
        #expect(ContinueWatchingRules.build(inProgress: [], recent: [finished(ep(2, 4), daysAgo: 1)],
                                            shows: [show: .init(lastAired: ep(2, 4))], now: now).isEmpty)
    }

    @Test func aNewAiringIsTaggedAndGoesFirst() {
        let movieInProgress = partway(.movie(tmdbID: 1), 0.4, daysAgo: 0)
        let done = finished(ep(2, 3), daysAgo: 5)
        let info = ContinueWatchingRules.ShowInfo(seasons: seasons, lastAired: ep(2, 4), lastAiredDate: now.addingTimeInterval(-day))
        let out = ContinueWatchingRules.build(inProgress: [movieInProgress], recent: [movieInProgress, done], shows: [show: info], now: now)
        #expect(out.map(\.progress.key) == [ep(2, 3), .movie(tmdbID: 1)])
        #expect(out[0].next?.isNew == true && out[0].next?.key == ep(2, 4))
        // Aired a month ago: next, not new.
        let old = ContinueWatchingRules.ShowInfo(seasons: seasons, lastAired: ep(2, 4), lastAiredDate: now.addingTimeInterval(-30 * day))
        #expect(ContinueWatchingRules.build(inProgress: [], recent: [done], shows: [show: old], now: now).first?.next?.isNew == false)
        // No air date: the new-episode check's announcement decides.
        let announced = ContinueWatchingRules.build(inProgress: [], recent: [done], shows: [show: .init(lastAired: ep(2, 4))],
                                                    announced: [ep(2, 4).rawValue], now: now)
        #expect(announced.first?.next == .init(key: ep(2, 4), season: 2, episode: 4, isNew: true))
    }

    @Test func inProgressResumesAndANewerFinishedEpisodeWins() {
        let older = partway(ep(1, 1), 0.5, daysAgo: 3)
        let out = ContinueWatchingRules.build(inProgress: [older], recent: [older], shows: [:], now: now)
        #expect(out.map(\.progress.key) == [ep(1, 1)] && out[0].next == nil)
        let newer = finished(ep(1, 2), daysAgo: 1)
        let moved = ContinueWatchingRules.build(inProgress: [older], recent: [newer, older], shows: [show: .init(seasons: seasons)], now: now)
        #expect(moved.count == 1 && moved[0].next?.key == ep(1, 3))
    }

    @Test func removedOrUnknownOrOldShows() {
        // Taken out of the row (reset to 0): stays out.
        let reset = WatchProgress(key: ep(1, 3), position: 0, duration: nil, updatedAt: now)
        #expect(ContinueWatchingRules.build(inProgress: [], recent: [reset, finished(ep(1, 2), daysAgo: 1)],
                                            shows: [show: .init(seasons: seasons)], now: now).isEmpty)
        // A possible finale with nothing known: shown, number unknown (playing works it out).
        let unknown = ContinueWatchingRules.build(inProgress: [], recent: [finished(ep(1, 10), daysAgo: 1)],
                                                  shows: [show: .init(lastAired: ep(2, 2))], now: now)
        #expect(unknown.first?.next == .init(key: nil, season: nil, episode: nil, isNew: false))
        #expect(WatchEntry(progress: unknown[0].progress, title: Title(key: show, kind: .series, name: "S"), next: unknown[0].next).label
                == "Next Episode")
        // Months ago: no longer followed.
        #expect(ContinueWatchingRules.build(inProgress: [], recent: [finished(ep(1, 1), daysAgo: 120)],
                                            shows: [show: .init(seasons: seasons)], now: now).isEmpty)
    }

    @Test func labels() {
        let t = Title(key: show, kind: .series, name: "S")
        let p = finished(ep(2, 3), daysAgo: 1)
        #expect(WatchEntry(progress: p, title: t, next: .init(key: ep(2, 4), season: 2, episode: 4, isNew: false)).label == "S2·E4 · Next")
        #expect(WatchEntry(progress: p, title: t, next: .init(key: ep(2, 4), season: 2, episode: 4, isNew: true)).label == "S2·E4 · New Episode")
        // The menu acts on the next episode, not yet started.
        let menu = WatchEntry(progress: p, title: t, next: .init(key: ep(2, 4), season: 2, episode: 4, isNew: false)).menuEntry
        #expect(menu?.progress.key == ep(2, 4) && menu?.progress.position == 0)
    }
}

@Suite struct PersonalHomeCacheTests {
    func rows(_ fp: String, builtAt: Date) -> PersonalHomeSnapshot.Rows {
        .init(fingerprint: fp, builtAt: builtAt, topPicks: [], because: [], genreOrder: [878])
    }

    @Test func rowsLastSixHoursOrUntilHistoryChanges() {
        var s = PersonalHomeSnapshot()
        s.rows["all"] = rows("abc", builtAt: now)
        #expect(s.freshRows("all", fingerprint: "abc", now: now.addingTimeInterval(5.9 * 3600)) != nil)
        #expect(s.freshRows("all", fingerprint: "abc", now: now.addingTimeInterval(6 * 3600)) == nil)
        #expect(s.freshRows("all", fingerprint: "abd", now: now) == nil)          // you watched something
        #expect(s.freshRows("movies", fingerprint: "abc", now: now) == nil)
    }

    @Test func recommendationsLastADay() {
        var s = PersonalHomeSnapshot()
        let seed = MediaKey.movie(tmdbID: 1)
        s.recommendations[seed.rawValue] = .init(fetchedAt: now, titles: [movie(2, genres: [])])
        #expect(s.freshRecommendations(for: seed, now: now.addingTimeInterval(23 * 3600))?.count == 1)
        #expect(s.freshRecommendations(for: seed, now: now.addingTimeInterval(24 * 3600)) == nil)
        s.prune(now: now.addingTimeInterval(25 * 3600))
        #expect(s.recommendations.isEmpty)
    }

    @Test func theFileIsPerProfile() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "home-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PersonalHomeStore(directory: dir)
        var s = PersonalHomeSnapshot()
        s.rows["all"] = rows("x", builtAt: now)
        await store.save(s, profileID: "default")
        #expect(await store.load(profileID: "default") == s)
        #expect(await store.load(profileID: "sam") == nil)
        store.remove(profileID: "default")
        #expect(await store.load(profileID: "default") == nil)
    }

    @Test func theFingerprintChangesWhenYouWatchOrRate() {
        let a = HomeHistory(records: [finished(.movie(tmdbID: 1), daysAgo: 1)], ratings: [:])
        let b = HomeHistory(records: [partway(.movie(tmdbID: 2), 0.1, daysAgo: 0), finished(.movie(tmdbID: 1), daysAgo: 1)], ratings: [:])
        let c = HomeHistory(records: a.records, ratings: [.movie(tmdbID: 1): RatingEntry(rating: 10, date: now)])
        #expect(a.fingerprint(.all) == HomeHistory(records: a.records, ratings: [:]).fingerprint(.all))
        #expect(a.fingerprint(.all) != b.fingerprint(.all))
        #expect(a.fingerprint(.all) != c.fingerprint(.all))
        #expect(a.fingerprint(.all) != a.fingerprint(.movies))
    }
}

@MainActor
@Suite struct HidingTests {
    func app() throws -> AppModel {
        AppModel(store: try LibraryStore.make(inMemory: true), secrets: MemorySecretStore(),
                 prefs: PreferencesStore(defaults: UserDefaults(suiteName: "hiding.\(UUID().uuidString)")!), forceSample: true)
    }

    @Test func hiddenTitlesArePerProfileAndUndoable() throws {
        let app = try app()
        let t = movie(1, "Velocity", genres: [28])
        app.hideTitle(t)
        #expect(app.hiddenKeys() == [t.key])
        #expect(app.hiddenTitleList().map(\.title) == [t])
        #expect(app.toast?.message == "Hidden from Home")
        app.toast?.action?()
        #expect(app.hiddenKeys().isEmpty)
        app.hideTitle(t)
        // Another profile has its own list.
        let store = HiddenTitlesStore(prefs: app.prefs)
        #expect(store.keys(profileID: "someone-else").isEmpty)
        app.unhideTitle(t.key)
        #expect(app.hiddenTitleList().isEmpty)
    }

    @Test func notInterestedIsOnPostersButNotContinueWatching() {
        let poster = QuickActions.build(kind: .movie, onList: false, watched: false, downloaded: false, canShare: true, hideable: true)
        #expect(poster.groups.last == [.notInterested, .details, .share])
        let cw = QuickActions.build(kind: .movie, inProgress: true, onList: false, watched: false, downloaded: false,
                                    canShare: false, removable: true)
        #expect(!cw.groups.joined().contains(.notInterested))
    }

    @Test func homeDropsHiddenAndWatchedTitles() async throws {
        let app = try app()
        // Two finished films: enough history for personal rows (sample catalog).
        _ = try await app.store.save(finished(.movie(tmdbID: 45745), daysAgo: 1))     // Sintel
        _ = try await app.store.save(finished(.movie(tmdbID: 10378), daysAgo: 2))     // Big Buck Bunny
        try await app.store.store(SampleMetadataProvider.titles)
        let model = HomeModel()
        await model.load(app, category: .all)
        let shown = Set(model.visibleRows(app.currentProfile).filter { $0.style != .topTen }.flatMap(\.titles).map(\.key))
        #expect(!shown.contains(.movie(tmdbID: 45745)) && !shown.contains(.movie(tmdbID: 10378)))
        #expect(!model.topPicks.isEmpty)
        let victim = try #require(model.visibleRows(app.currentProfile).first { $0.style != .topTen }?.titles.first)
        app.hideTitle(victim)
        model.hidden = app.hiddenKeys()
        #expect(!model.visibleRows(app.currentProfile).flatMap(\.titles).contains(victim))
        #expect(model.visibleHero?.key != victim.key)
    }
}

/// Home's TMDB requests, counted at the HTTP layer with canned responses.
@MainActor
@Suite struct HomeRequestCountTests {
    static func page(_ ids: Range<Int>, tv: Bool = false, genre: Int = 878) -> FixtureHTTPClient.Reply {
        let results = ids.map { id -> [String: Any] in
            var r: [String: Any] = ["id": id, "overview": "", "poster_path": "/p\(id).jpg", "backdrop_path": "/b\(id).jpg",
                                    "genre_ids": [genre, 18], "vote_average": 7.0]
            if tv { r["name"] = "Show \(id)"; r["first_air_date"] = "2020-01-01"; r["media_type"] = "tv" }
            else { r["title"] = "Film \(id)"; r["release_date"] = "2020-01-01"; r["media_type"] = "movie" }
            return r
        }
        let body = try! JSONSerialization.data(withJSONObject: ["page": 1, "results": results, "total_pages": 1])
        return .init(body: body)
    }

    static func genres(_ list: [(Int, String)]) -> FixtureHTTPClient.Reply {
        .init(body: try! JSONSerialization.data(withJSONObject: ["genres": list.map { ["id": $0.0, "name": $0.1] as [String: Any] }]))
    }

    static func detail(_ id: Int, recs: Range<Int>) -> FixtureHTTPClient.Reply {
        let recPage = try! JSONSerialization.jsonObject(with: page(recs).body)
        let body = try! JSONSerialization.data(withJSONObject: [
            "id": id, "title": "Seed \(id)", "genres": [["id": 878, "name": "Science Fiction"]], "recommendations": recPage,
        ])
        return .init(body: body)
    }

    func makeApp(_ http: FixtureHTTPClient) throws -> AppModel {
        let secrets = MemorySecretStore([SecretAccount.tmdb: "0123456789abcdef0123456789abcdef"])
        return AppModel(store: try LibraryStore.make(inMemory: true), secrets: secrets,
                        prefs: PreferencesStore(defaults: UserDefaults(suiteName: "requests.\(UUID().uuidString)")!), http: http)
    }

    func tmdb(_ http: FixtureHTTPClient) -> Int { http.requests.filter { $0.url?.host == "api.themoviedb.org" }.count }

    @Test func coldHomeMakesAtMostTwelveAndCachedHomeNone() async throws {
        let http = FixtureHTTPClient()
        http.on("trending/all/week", Self.page(1000..<1020))
        http.on("movie/popular", Self.page(1100..<1120))
        http.on("tv/popular", Self.page(1200..<1220, tv: true))
        http.on("movie/top_rated", Self.page(1300..<1320))
        // TMDB's film genres (the six fixed rows' among them) and a TV list.
        http.on("genre/movie/list", Self.genres([(28, "Action"), (16, "Animation"), (35, "Comedy"), (18, "Drama"),
                                                 (9648, "Mystery"), (878, "Science Fiction"), (53, "Thriller")]))
        http.on("genre/tv/list", Self.genres([(10765, "Sci-Fi & Fantasy"), (18, "Drama")]))
        http.on("discover/movie", Self.page(1400..<1420))
        http.on("movie/101", Self.detail(101, recs: 1500..<1510))
        http.on("movie/102", Self.detail(102, recs: 1510..<1520))
        let app = try makeApp(http)
        #expect(app.catalogMode == .live)
        // History: two sci-fi films (their titles are in the local cache, as after playing them).
        try await app.store.store([movie(101, "Seed One", genres: [878]), movie(102, "Seed Two", genres: [878, 53])])
        _ = try await app.store.save(finished(.movie(tmdbID: 101), daysAgo: 1))
        _ = try await app.store.save(finished(.movie(tmdbID: 102), daysAgo: 2))
        let dir = FileManager.default.temporaryDirectory.appending(path: "home-requests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        app.personalHome = PersonalHomeStore(directory: dir)

        let clock = ContinuousClock()
        let cold = HomeModel()
        let coldTime = await clock.measure { await cold.load(app, category: .all) }
        let coldCount = tmdb(http)
        #expect(coldCount <= 12)
        #expect(coldCount == 11)   // 4 lists + 2 genre lists + 3 genre rows + 2 "Because You Watched"
        #expect(cold.catalogError == nil)
        #expect(cold.topPicks.count >= TopPicks.minimumPicks)
        #expect(cold.because.map(\.seed.key) == [.movie(tmdbID: 101), .movie(tmdbID: 102)])
        let ids = cold.visibleRows(app.currentProfile).map(\.id)
        #expect(ids.contains("top-picks") && ids.contains("because-tmdb:movie:101"))

        // Again in the same session: everything is cached.
        let warm = HomeModel()
        let warmTime = await clock.measure { await warm.load(app, category: .all) }
        #expect(tmdb(http) == coldCount)
        #expect(warm.visibleRows(app.currentProfile).map(\.id) == ids)

        // Next launch (memory cold, the profile's file kept): the recommendations come from the file.
        let relaunched = try makeApp(http)
        try await relaunched.store.store([movie(101, "Seed One", genres: [878]), movie(102, "Seed Two", genres: [878, 53])])
        _ = try await relaunched.store.save(finished(.movie(tmdbID: 101), daysAgo: 1))
        _ = try await relaunched.store.save(finished(.movie(tmdbID: 102), daysAgo: 2))
        relaunched.personalHome = PersonalHomeStore(directory: dir)
        let before = tmdb(http)
        let launch = HomeModel()
        await launch.load(relaunched, category: .all)
        #expect(tmdb(http) - before == 9)
        #expect(launch.because.count == 2)
        print("Home TMDB requests: cold \(coldCount), cached 0, relaunch \(tmdb(http) - before); load time cold \(coldTime), warm \(warmTime)")
    }
}

// MARK: - Smarter picks and Explore (design/mockups-explore-2026-12-11.html)

private func rated(_ id: Int, _ name: String? = nil, genres: [Int], rating: Double, votes: Int?, kind: TitleKind = .movie,
                   year: Int? = nil) -> Title {
    let released = year.map { ISO8601DateFormatter().date(from: "\($0)-06-01T00:00:00Z")! }
    return Title(key: kind == .movie ? .movie(tmdbID: id) : .series(tmdbID: id), kind: kind, name: name ?? "T\(id)",
                 releaseDate: released, genreIDs: genres, voteAverage: rating, voteCount: votes)
}

@Suite struct QualityBarTests {
    @Test func aFewVotesCountForLittle() {
        let obscure = QualityBar.weighted(rated(1, genres: [], rating: 9.0, votes: 40))!
        let loved = QualityBar.weighted(rated(2, genres: [], rating: 8.1, votes: 12_000))!
        #expect(abs(obscure - 6.685) < 0.01)
        #expect(abs(loved - 8.036) < 0.01)
        // Without a count (Cinemeta, older saved titles) the average is taken as it is.
        #expect(QualityBar.weighted(rated(3, genres: [], rating: 7.2, votes: nil)) == 7.2)
        #expect(QualityBar.weighted(Title(key: .movie(tmdbID: 4), kind: .movie, name: "x")) == nil)
    }

    @Test func theMinimumIsOptionalAndWeighted() {
        let t = rated(1, genres: [], rating: 9.0, votes: 40)
        #expect(QualityBar.passes(t, minimum: nil))
        #expect(QualityBar.passes(t, minimum: 0))
        #expect(QualityBar.passes(t, minimum: 6.5))
        #expect(!QualityBar.passes(t, minimum: 7))
        #expect(!QualityBar.passes(Title(key: .movie(tmdbID: 2), kind: .movie, name: "x"), minimum: 6))
    }

    @Test func hiddenGemsAreWellLikedByFew() {
        #expect(QualityBar.isHiddenGem(rated(1, genres: [], rating: 8.1, votes: 1500)))
        #expect(!QualityBar.isHiddenGem(rated(2, genres: [], rating: 8.1, votes: 25_000)))  // everyone's seen it
        #expect(!QualityBar.isHiddenGem(rated(3, genres: [], rating: 9.5, votes: 30)))      // too few to trust
        #expect(!QualityBar.isHiddenGem(rated(4, genres: [], rating: 6.9, votes: 800)))
    }

    @Test func anObscureNineDoesntBeatALovedEight() {
        let picks = TopPicks.picks(candidates: [rated(1, genres: [878], rating: 9.0, votes: 40), rated(2, genres: [878], rating: 8.0, votes: 9000)],
                                   affinity: [878: 1], excluded: [], genreNames: [:], now: now)
        #expect(picks.map(\.title.key) == [.movie(tmdbID: 2), .movie(tmdbID: 1)])
        let floor = TopPicks.picks(candidates: [rated(1, genres: [878], rating: 9.0, votes: 40), rated(2, genres: [878], rating: 8.0, votes: 9000)],
                                   affinity: [878: 1], excluded: [], genreNames: [:], now: now, minimumRating: 7)
        #expect(floor.map(\.title.key) == [.movie(tmdbID: 2)])
    }

    @Test func aHiddenGemSaysSo() {
        let picks = TopPicks.picks(candidates: [rated(1, genres: [878], rating: 8.1, votes: 1500)], affinity: [878: 1],
                                   excluded: [], genreNames: [:], now: now)
        #expect(picks.first?.reason == "Hidden gem · 8.1")
    }
}

@Suite struct SmarterTasteTests {
    @Test func aFilmLeftPartwayForTwoWeeksIsGivenUpOn() {
        let records = [
            partway(.movie(tmdbID: 1), 0.4, daysAgo: 20),   // given up on
            partway(.movie(tmdbID: 2), 0.4, daysAgo: 3),    // still going
            partway(.movie(tmdbID: 3), 0.8, daysAgo: 20),   // nearly done: not given up
            finished(.movie(tmdbID: 4), daysAgo: 40),
            partway(MediaKey.series(tmdbID: 9).episode(season: 1, episode: 1)!, 0.4, daysAgo: 30),  // a show never is
        ]
        let base = Dictionary(TasteRules.watched(records, now: now).map { ($0.key, $0.base) }, uniquingKeysWith: { a, _ in a })
        #expect(base[.movie(tmdbID: 1)] == TasteRules.abandonedBase)
        #expect(base[.movie(tmdbID: 2)] == 1)
        #expect(base[.movie(tmdbID: 3)] == 1)
        #expect(base[.movie(tmdbID: 4)] == 2)
        #expect(base[.series(tmdbID: 9)] == 1)
        // Without a date, as before.
        #expect(TasteRules.watched(records).first { $0.key == .movie(tmdbID: 1) }?.base == 1)
    }

    @Test func givingUpCountsAgainstAGenreButStillHidesTheTitle() {
        let records = [partway(.movie(tmdbID: 1), 0.4, daysAgo: 20)]
        let watched = TasteRules.watched(records, now: now)
        let a = TasteRules.affinity(watched: watched, ratings: [:], genres: [.movie(tmdbID: 1): [27]], now: now)
        #expect((a[27] ?? 0) < 0)
        let history = HomeHistory(records: records, ratings: [:], now: now)
        #expect(history.discoveryExcluded.contains(.movie(tmdbID: 1)))
        #expect(history.seeds.isEmpty)
    }

    @Test func peopleAndKeywordsAreLearntFromTwoTitles() {
        let villeneuve = CreditPerson(id: 137427, name: "Denis Villeneuve", role: "Director")
        let pugh = CreditPerson(id: 1373737, name: "Florence Pugh", role: "Chani")
        let once = CreditPerson(id: 5, name: "Someone Once", role: "Extra")
        let time = Keyword(id: 4379, name: "time travel")
        let a = MediaKey.movie(tmdbID: 1), b = MediaKey.movie(tmdbID: 2), c = MediaKey.movie(tmdbID: 3)
        let traits: [MediaKey: TitleTraits] = [
            a: TitleTraits(genres: [878], people: [villeneuve, pugh, once], keywords: [time]),
            b: TitleTraits(genres: [878], people: [villeneuve, pugh], keywords: [time]),
            c: TitleTraits(genres: [35], people: [], keywords: []),
        ]
        let watched = TasteRules.watched([finished(a, daysAgo: 1), finished(b, daysAgo: 2)])
        let p = TasteRules.profile(watched: watched, ratings: [:], traits: traits, notInterested: [c], now: now)
        #expect(p.topPeople.map(\.name) == ["Denis Villeneuve", "Florence Pugh"])
        #expect(p.topPeople.first?.isMaker == true)
        #expect(p.topPeople.last?.isMaker == false)
        #expect(p.topKeywords.map(\.name) == ["time travel"])
        #expect(p.topGenres == [878])
        #expect(p.genres[35] == TasteRules.notInterestedWeight)   // Not Interested counts against its genres
    }

    @Test func oneActorCantSwampAScore() {
        var p = TasteProfile()
        p.people[1] = LearntTrait(id: 1, name: "A", weight: 40, titles: 9)
        p.keywords[2] = LearntTrait(id: 2, name: "k", weight: 40, titles: 9)
        let t = TitleTraits(genres: [], people: [CreditPerson(id: 1, name: "A", role: "")], keywords: [Keyword(id: 2, name: "k")])
        #expect(TasteRules.traitScore(t, profile: p) == 1.5 + 1.5 * 0.5)
    }

    @Test func traitsReadTheDirectorAndTopThreeActors() {
        let title = Title(key: .movie(tmdbID: 1), kind: .movie, name: "x", genreIDs: [878])
        let cast = (1...6).map { CreditPerson(id: $0, name: "Actor \($0)", role: "Role") }
        let crew = [CreditPerson(id: 99, name: "Dir", role: "Director"), CreditPerson(id: 98, name: "Writer", role: "Screenplay")]
        let t = TitleTraits(TitleDetail(title: title, cast: cast, crew: crew, keywords: [Keyword(id: 1, name: "heist")]))
        #expect(t.people.map(\.id) == [99, 1, 2, 3])
        #expect(t.keywords.map(\.name) == ["heist"])
        #expect(t.genres == [878])
    }
}

@Suite struct FreshnessAndVarietyTests {
    @Test func theDailySeedHoldsAllDayAndChangesTomorrow() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let a = DailySeed.make(profileID: "me", now: now, calendar: utc)
        #expect(a == DailySeed.make(profileID: "me", now: now.addingTimeInterval(3600), calendar: utc))
        #expect(a != DailySeed.make(profileID: "me", now: now.addingTimeInterval(day), calendar: utc))
        #expect(a != DailySeed.make(profileID: "sam", now: now, calendar: utc))
        let rows = ["a", "b", "c", "d", "e"]
        #expect(DailySeed.shuffled(rows, seed: a, id: { $0 }) == DailySeed.shuffled(rows, seed: a, id: { $0 }))
        #expect(Set(DailySeed.shuffled(rows, seed: a, id: { $0 })) == Set(rows))
    }

    @Test func nearTiesReshuffleButClearWinnersStay() {
        let close = (1...6).map { rated($0, genres: [878], rating: 7.0, votes: 5000) }
        let best = rated(99, genres: [878], rating: 9.0, votes: 50_000)
        let orders = (0..<20).map { s in
            TopPicks.picks(candidates: close + [best], affinity: [878: 1], excluded: [], genreNames: [:], now: now, seed: UInt64(s * 7919))
        }
        #expect(orders.allSatisfy { $0.first?.title.key == best.key })
        #expect(Set(orders.map { $0.map(\.title.key) }).count > 1)
    }

    @Test func everyEighthPickIsAStretch() {
        let liked = (1...12).map { rated($0, genres: [878], rating: 7.5, votes: 5000) }
        let elsewhere = rated(50, "Elsewhere", genres: [99], rating: 8.4, votes: 6000)
        let disliked = rated(51, genres: [35], rating: 9.0, votes: 6000)
        let picks = TopPicks.picks(candidates: liked + [elsewhere, disliked], affinity: [878: 1, 35: -2], excluded: [],
                                   genreNames: [:], now: now)
        #expect(picks[7].title.key == elsewhere.key)
        #expect(picks[7].reason == TopPicks.stretchReason)
        #expect(!picks.contains { $0.title.key == disliked.key })   // never from a genre you've turned down
        // Too few picks for a stretch to fit: none.
        let few = TopPicks.picks(candidates: Array(liked.prefix(3)) + [elsewhere], affinity: [878: 1], excluded: [], genreNames: [:], now: now)
        #expect(!few.contains { $0.title.key == elsewhere.key })
    }

    @Test func nothingTwiceAndTwoRowsAGenreAtMost() {
        struct R { var titles: [Title]; let genre: Int? }
        let t = (1...20).map { rated($0, genres: [], rating: 7, votes: 100) }
        let rows = [
            R(titles: Array(t[0..<6]), genre: 878),
            R(titles: Array(t[3..<10]), genre: 878),     // 3 repeats dropped, 4 left: stays
            R(titles: Array(t[10..<16]), genre: 878),    // a third Sci-Fi row: dropped
            R(titles: Array(t[0..<5]) + [t[16]], genre: nil),  // only one new: too short
            R(titles: Array(t[14..<20]), genre: 18),
        ]
        var shown = Set<MediaKey>(), used: [Int: Int] = [:]
        let out = RowVariety.unique(rows, shown: &shown, genresUsed: &used, titles: \.titles, genre: { $0.genre })
        #expect(out.map(\.titles.count) == [6, 4, 6])
        let all = out.flatMap(\.titles).map(\.key)
        #expect(all.count == Set(all).count)
    }
}

@Suite struct ExploreFeedTests {
    private var profile: TasteProfile {
        var p = TasteProfile()
        p.genres = [878: 3, 53: 2, 18: 1, 35: -1]
        p.people[137427] = LearntTrait(id: 137427, name: "Denis Villeneuve", weight: 3, titles: 2, isMaker: true)
        p.keywords[4379] = LearntTrait(id: 4379, name: "time travel", weight: 2, titles: 2)
        return p
    }
    private let names = [878: "Science Fiction", 53: "Thriller", 18: "Drama", 35: "Comedy", 28: "Action", 9648: "Mystery", 16: "Animation"]

    @Test func aPersonalFeedOpensWithTrendingGemsAndYourBestGenre() {
        let plan = ExploreFeed.plan(profile: profile, genreNames: names, scope: nil, seed: 1)
        #expect(plan.prefix(3).map(\.id) == ["trending-taste", "gems", "acclaimed-878-movie"])
        #expect(plan.contains { $0.title == "From Denis Villeneuve" })
        #expect(plan.contains { $0.title == "Time travel" })
        #expect(plan.contains { $0.mood != nil })
        #expect(plan.count <= ExploreFeed.maximumRows)
        // Nothing planned twice, and no more than two rows about one genre.
        #expect(Set(plan.map(\.id)).count == plan.count)
        let perGenre = Dictionary(grouping: plan.compactMap(\.genre), by: { $0 }).mapValues(\.count)
        #expect(perGenre.values.allSatisfy { $0 <= RowVariety.perGenre })
        // Comedy, which you've turned down, gets no row of its own up top.
        #expect(!plan.contains { $0.genre == 35 })
    }

    @Test func showsOnlyLeaveOutFilmOnlyRows() {
        let plan = ExploreFeed.plan(profile: profile, genreNames: names, scope: .series, seed: 1)
        #expect(!plan.contains { $0.id.hasPrefix("person-") || $0.id == "short" })
        for spec in plan { if case .discover(let q) = spec.source { #expect(q.kind == .series) } }
    }

    @Test func withoutTasteItsTheSameForEveryone() {
        let a = ExploreFeed.plan(profile: nil, genreNames: names, scope: nil, seed: 1)
        #expect(a.prefix(4).map(\.id) == ["trending", "popular-movies", "popular-series", "top-rated"])
        #expect(a.allSatisfy { $0.reason == .none || $0.mood != nil })
        #expect(ExploreFeed.plan(profile: TasteProfile(), genreNames: names, scope: nil, seed: 1).first?.id == "trending")
    }

    @Test func theRowsSayWhy() {
        let p = profile
        let t = rated(1, genres: [878, 18], rating: 8.1, votes: 1500)
        func spec(_ r: ExploreRowSpec.Reason) -> ExploreRowSpec { ExploreRowSpec(id: "x", title: "x", source: .list(.trending), reason: r) }
        #expect(ExploreFeed.reason(for: t, in: spec(.taste), profile: p, genreNames: names) == "Because you like Sci-Fi")
        #expect(ExploreFeed.reason(for: t, in: spec(.hiddenGem), profile: p, genreNames: names) == "Hidden gem · 8.1")
        #expect(ExploreFeed.reason(for: t, in: spec(.person("Denis Villeneuve", maker: true)), profile: p, genreNames: names)?
            .hasPrefix("From Denis Villeneuve") == true)
        #expect(ExploreFeed.reason(for: t, in: spec(.none), profile: p, genreNames: names) == nil)
    }

    @Test func trendingNearYourTasteLeavesOutWhatDoesntFit() {
        let titles = [rated(1, genres: [35], rating: 7, votes: 100), rated(2, genres: [18], rating: 7, votes: 100),
                      rated(3, genres: [878], rating: 7, votes: 100), rated(4, genres: [99], rating: 7, votes: 100)]
        #expect(ExploreFeed.nearTaste(titles, profile: profile, now: now).map(\.key) == [.movie(tmdbID: 3), .movie(tmdbID: 2)])
    }
}

@Suite struct MoodAndDiscoverTests {
    @Test func moodsAreGenreKeywordAndLengthMixes() {
        let cosy = Mood.cosy.query(kind: .movie)!
        #expect(cosy.anyGenres == [35, 10749, 10751] && cosy.maxRuntime == 120 && cosy.withoutGenres.contains(27))
        #expect(Mood.allCases.count == 12)
        // Shows: TV's own genres, no length, and none for moods TV can't do.
        #expect(Mood.mindBending.query(kind: .series)?.anyGenres == [10765, 9648])
        #expect(Mood.epic.query(kind: .series)?.minRuntime == nil)
        #expect(Mood.spooky.query(kind: .series) == nil)
        #expect(Mood.shortSweet.query(kind: .series) == nil)
        var p = TasteProfile(); p.genres = [27: 5]
        #expect(Mood.nearTaste(p, seed: 3) == .spooky)
    }

    @Test func discoverAsksTMDBForEveryFilter() {
        let today = ISO8601DateFormatter().date(from: "2026-12-11T12:00:00Z")!
        let q = DiscoverQuery(kind: .movie, anyGenres: [878, 9648], withoutGenres: [27], keywordIDs: [4379, 11800],
                              minRating: 7, years: 2010...2019, maxRuntime: 99, language: "ko", sort: .rating)
        let p = q.tmdbParameters(today: today)
        #expect(p["with_genres"] == "878|9648")
        #expect(p["without_genres"] == "27")
        #expect(p["with_keywords"] == "4379|11800")
        #expect(p["vote_average.gte"] == "7.0")
        #expect(p["vote_count.gte"] == "\(DiscoverQuery.ratingSortVotes)")   // rated by enough people
        #expect(p["primary_release_date.gte"] == "2010-01-01" && p["primary_release_date.lte"] == "2019-12-31")
        #expect(p["with_runtime.lte"] == "99")
        #expect(p["with_original_language"] == "ko")
        #expect(p["sort_by"] == "vote_average.desc")
        let all = DiscoverQuery(kind: .series, allGenres: [35, 18], sort: .newest).tmdbParameters(today: today)
        #expect(all["with_genres"] == "35,18")
        #expect(all["sort_by"] == "first_air_date.desc" && all["first_air_date.lte"] == "2026-12-11")   // nothing not out yet
        #expect(all["vote_count.gte"] == nil)
        #expect(DiscoverQuery(kind: .movie, anyGenres: [18]).isSingleGenre)
        #expect(!DiscoverQuery(kind: .movie, anyGenres: [18], minRating: 7).isSingleGenre)
    }

    @Test func theSharedChipsNarrowSearchAndMakeDiscoverQueries() {
        var f = SearchFilter()
        #expect(!f.discovers)
        f.genre = 878; f.minRating = 7; f.years = 2010...2019; f.length = .short; f.sort = .rating
        #expect(f.discovers && f.narrowsTitles)
        let film = f.discoverQuery(kind: .movie)
        #expect(film.anyGenres == [878] && film.maxRuntime == 99 && film.sort == .rating && film.years == 2010...2019)
        let show = f.discoverQuery(kind: .series)
        #expect(show.anyGenres == [10765] && show.maxRuntime == nil)
        #expect(f.discoverSummary(genreNames: [:]) == "Sci-Fi · ★ 7+ · 2010s · Under 100 Minutes · by rating")
        let none = SearchAvailability()
        #expect(f.matches(rated(1, genres: [878], rating: 7.4, votes: 10, year: 2015), availability: none))
        #expect(!f.matches(rated(2, genres: [878], rating: 6.9, votes: 10, year: 2015), availability: none))   // under ★ 7
        #expect(!f.matches(rated(3, genres: [878], rating: 8, votes: 10, year: 2021), availability: none))     // outside the years
        #expect(f.matches(rated(4, genres: [10765], rating: 8, votes: 10, kind: .series, year: 2012), availability: none))  // TV's Sci-Fi
        #expect(SearchFilter.ratingTitle(7.5) == "★ 7.5+" && SearchFilter.yearsTitle(1999...2004) == "1999–2004")
    }

    @Test func sortByRatingOrNewest() {
        let a = rated(1, genres: [], rating: 6, votes: 10, year: 2001), b = rated(2, genres: [], rating: 8, votes: 10, year: 1990)
        var f = SearchFilter()
        #expect(f.sorted([a, b]).map(\.key) == [a.key, b.key])
        f.sort = .rating
        #expect(f.sorted([a, b]).map(\.key) == [b.key, a.key])
        f.sort = .newest
        #expect(f.sorted([b, a]).map(\.key) == [a.key, b.key])
    }
}

@Suite struct UnifiedSearchTests {
    private let plex = SearchSource(id: "plex-1", name: "Plex", kind: .server)
    private let torrentio = SearchSource(id: "torrentio", name: "Torrentio", kind: .addon)
    private let cinemeta = SearchSource(id: "cinemeta", name: "Cinemeta", kind: .addon)

    @Test func eachTitleOnceSayingWhereItPlays() {
        let dune = rated(438631, "Dune", genres: [878], rating: 7.8, votes: 9000, year: 2021)
        let plexDune = Title(key: MediaKey(rawValue: "plex:abc"), kind: .movie, name: "Dune",
                             releaseDate: dune.releaseDate)
        let merged = UnifiedSearch.merge([
            [SearchHit(title: dune, source: .tmdb, plays: false)],
            [SearchHit(title: plexDune, source: plex, plays: true, tmdbKey: dune.key)],
            [SearchHit(title: Title(key: MediaKey(rawValue: "tt1160419"), kind: .movie, name: "Dune", releaseDate: dune.releaseDate),
                       source: torrentio, plays: true),
             SearchHit(title: Title(key: MediaKey(rawValue: "tt0087182"), kind: .movie, name: "Dune",
                                    releaseDate: ISO8601DateFormatter().date(from: "1984-12-14T00:00:00Z")), source: cinemeta, plays: false)],
        ])
        #expect(merged.count == 2)   // 2021's three answers are one; 1984's Dune is another film
        #expect(merged[0].title.key == dune.key)   // TMDB's version leads
        #expect(merged[0].tags.map(\.text) == ["▶ Plex", "▶ Torrentio"])
        #expect(merged[1].tags.map(\.text) == ["Cinemeta"] && merged[1].tags.first?.plays == false)
    }

    @Test func namesMatchWhateverTheirAccentsAndPunctuation() {
        #expect(UnifiedSearch.normalized("Amélie") == UnifiedSearch.normalized("amelie"))
        #expect(UnifiedSearch.normalized("Spider-Man: No Way Home") == "spider man no way home")
        #expect(UnifiedSearch.matches(Title(key: .movie(tmdbID: 1), kind: .movie, name: "Spider-Man: No Way Home"), query: "no way spider"))
        #expect(!UnifiedSearch.matches(Title(key: .movie(tmdbID: 1), kind: .movie, name: "Dune"), query: "dune 2"))
        #expect(UnifiedSearch.asks(plex, chosen: nil) && !UnifiedSearch.asks(plex, chosen: ["torrentio"]))
    }
}
