import Domain
@testable import Features
import Foundation
import Persistence
import Testing

private struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

private func makeMovie(
    _ id: Int,
    _ name: String,
    genres: [Int] = [35],
    rating: Double? = 7.5
) -> Title {
    Title(
        key: .movie(tmdbID: id),
        kind: .movie,
        name: name,
        genreIDs: genres,
        voteAverage: rating
    )
}

private func makeShow(
    _ id: Int,
    _ name: String,
    genres: [Int] = [35],
    rating: Double? = 7.5
) -> Title {
    Title(
        key: .series(tmdbID: id),
        kind: .series,
        name: name,
        genreIDs: genres,
        voteAverage: rating
    )
}

@Suite struct RandomPickerTests {

    // MARK: - Type Filter

    @Test func filtersByType() {
        let m1 = makeMovie(1, "Movie One")
        let s1 = makeShow(2, "Show One")
        let m2 = makeMovie(3, "Movie Two")
        let candidates = [m1, s1, m2]

        let all = RandomPickerEngine.eligible(from: candidates, filter: RandomPickerFilter(type: .all, hideWatched: false), context: .init())
        #expect(all.map(\.key) == [m1.key, s1.key, m2.key])

        let movies = RandomPickerEngine.eligible(from: candidates, filter: RandomPickerFilter(type: .movies, hideWatched: false), context: .init())
        #expect(movies.map(\.key) == [m1.key, m2.key])

        let shows = RandomPickerEngine.eligible(from: candidates, filter: RandomPickerFilter(type: .tvShows, hideWatched: false), context: .init())
        #expect(shows.map(\.key) == [s1.key])
    }

    // MARK: - Min Rating Filter

    @Test func filtersByMinRating() {
        let low = makeMovie(1, "Low", rating: 5.9)
        let exact = makeMovie(2, "Exact", rating: 7.0)
        let high = makeMovie(3, "High", rating: 8.4)
        let unrated = makeMovie(4, "No Score", rating: nil)
        let candidates = [low, exact, high, unrated]

        let sevenPlus = RandomPickerEngine.eligible(
            from: candidates,
            filter: RandomPickerFilter(minRating: 7.0, hideWatched: false),
            context: .init()
        )
        #expect(sevenPlus.map(\.key) == [exact.key, high.key])

        let eightPlus = RandomPickerEngine.eligible(
            from: candidates,
            filter: RandomPickerFilter(minRating: 8.0, hideWatched: false),
            context: .init()
        )
        #expect(eightPlus.map(\.key) == [high.key])
    }

    // MARK: - Max Runtime Filter (Movies Only)

    @Test func filtersByMaxRuntimeForMoviesOnly() {
        let shortMovie = makeMovie(1, "Short Film")
        let mediumMovie = makeMovie(2, "Medium Film")
        let longMovie = makeMovie(3, "Long Film")
        let unknownMovie = makeMovie(4, "Unknown Length")
        let tvShow = makeShow(5, "TV Series")
        let candidates = [shortMovie, mediumMovie, longMovie, unknownMovie, tvShow]

        let ctx = RandomPickerContext(runtimes: [
            shortMovie.key: 88,
            mediumMovie.key: 120,
            longMovie.key: 165,
        ])

        let underTwoHours = RandomPickerEngine.eligible(
            from: candidates,
            filter: RandomPickerFilter(type: .all, maxRuntimeMinutes: 120, hideWatched: false),
            context: ctx
        )
        // TV shows are never excluded by movie max runtime; unknown-runtime movies are excluded locally.
        #expect(underTwoHours.map(\.key) == [shortMovie.key, mediumMovie.key, tvShow.key])

        let moviesOnlyUnder90 = RandomPickerEngine.eligible(
            from: candidates,
            filter: RandomPickerFilter(type: .movies, maxRuntimeMinutes: 90, hideWatched: false),
            context: ctx
        )
        #expect(moviesOnlyUnder90.map(\.key) == [shortMovie.key])
    }

    // MARK: - Mood Filter

    @Test func filtersByMoodCriteriaAndTVCompatibility() {
        let cosyComedy = makeMovie(1, "Warm Comedy", genres: [35, 10749], rating: 7.2)
        let scaryComedy = makeMovie(2, "Horror Comedy", genres: [35, 27], rating: 7.5)
        let longComedy = makeMovie(3, "Long Comedy", genres: [35], rating: 7.5)
        let romCom = makeMovie(4, "Date Night Film", genres: [35, 10749], rating: 6.8)
        let plainComedy = makeMovie(5, "Plain Comedy", genres: [35], rating: 7.1)
        let horrorMovie = makeMovie(6, "Spooky Film", genres: [27], rating: 7.0)
        let comedyShow = makeShow(7, "Comedy Show", genres: [35], rating: 7.8)

        let ctx = RandomPickerContext(runtimes: [
            cosyComedy.key: 105,
            scaryComedy.key: 95,
            longComedy.key: 145,
            romCom.key: 110,
            plainComedy.key: 89,
            horrorMovie.key: 100,
        ])

        // Cosy: comedy/romance/family, without horror (27), rating >= 6.5, runtime <= 120 (movies).
        let cosy = RandomPickerEngine.eligible(
            from: [cosyComedy, scaryComedy, longComedy, horrorMovie, comedyShow],
            filter: RandomPickerFilter(mood: .cosy, hideWatched: false),
            context: ctx
        )
        #expect(cosy.map(\.key) == [cosyComedy.key, comedyShow.key])

        // Date Night requires BOTH comedy (35) and romance (10749) via allGenres.
        let dateNight = RandomPickerEngine.eligible(
            from: [romCom, plainComedy],
            filter: RandomPickerFilter(mood: .dateNight, hideWatched: false),
            context: ctx
        )
        #expect(dateNight.map(\.key) == [romCom.key])

        // Short & Sweet is movie-only (<= 95m, rating >= 7, no horror): TV shows don't match.
        let shortSweet = RandomPickerEngine.eligible(
            from: [plainComedy, cosyComedy, horrorMovie, comedyShow],
            filter: RandomPickerFilter(mood: .shortSweet, hideWatched: false),
            context: ctx
        )
        #expect(shortSweet.map(\.key) == [plainComedy.key])

        // Spooky has no TV genre equivalent: TV shows don't match.
        let spooky = RandomPickerEngine.eligible(
            from: [horrorMovie, comedyShow],
            filter: RandomPickerFilter(mood: .spooky, hideWatched: false),
            context: ctx
        )
        #expect(spooky.map(\.key) == [horrorMovie.key])
    }

    // MARK: - Hide Watched & Watched Keys

    @Test func hideWatchedExcludesFinishedTitles() {
        let now = Date()
        let watchedMovie = makeMovie(1, "Seen Movie")
        let inProgressMovie = makeMovie(2, "Halfway Movie")
        let unwatchedMovie = makeMovie(3, "Fresh Movie")
        let finishedShow = makeShow(4, "Finished Show")
        let startedShow = makeShow(5, "Started Show")

        let records: [WatchProgress] = [
            WatchProgress(key: watchedMovie.key, position: 6000, duration: 6000, isCompleted: true, updatedAt: now),
            WatchProgress(key: inProgressMovie.key, position: 1800, duration: 6000, isCompleted: false, updatedAt: now),
            WatchProgress(key: finishedShow.key.episode(season: 1, episode: 1)!, position: 2400, duration: 2400, isCompleted: true, updatedAt: now),
            WatchProgress(key: finishedShow.key.episode(season: 1, episode: 2)!, position: 2400, duration: 2400, isCompleted: true, updatedAt: now),
            WatchProgress(key: finishedShow.key.episode(season: 1, episode: 3)!, position: 2400, duration: 2400, isCompleted: true, updatedAt: now),
            WatchProgress(key: startedShow.key.episode(season: 1, episode: 1)!, position: 2400, duration: 2400, isCompleted: true, updatedAt: now),
        ]

        let watched = RandomPickerEngine.watchedKeys(from: records)
        #expect(watched.contains(watchedMovie.key))
        #expect(!watched.contains(inProgressMovie.key))
        #expect(watched.contains(finishedShow.key))
        #expect(!watched.contains(startedShow.key))

        let candidates = [watchedMovie, inProgressMovie, unwatchedMovie, finishedShow, startedShow]
        let ctx = RandomPickerContext(watchedKeys: watched)

        let hiding = RandomPickerEngine.eligible(
            from: candidates,
            filter: RandomPickerFilter(hideWatched: true),
            context: ctx
        )
        #expect(hiding.map(\.key) == [inProgressMovie.key, unwatchedMovie.key, startedShow.key])

        let showingAll = RandomPickerEngine.eligible(
            from: candidates,
            filter: RandomPickerFilter(hideWatched: false),
            context: ctx
        )
        #expect(showingAll.count == 5)
    }

    // MARK: - Profile Maturity Rating Guard

    @Test func alwaysRespectsProfileMaturityLimits() {
        let gMovie = makeMovie(1, "Family Adventure", genres: [10751, 16])
        let pg13Movie = makeMovie(2, "Teen Sci-Fi", genres: [878])
        let rMovie = makeMovie(3, "Rated R Thriller", genres: [53])
        let unratedDrama = makeMovie(4, "Unrated Drama", genres: [18])
        let unratedFamily = makeMovie(5, "Unrated Cartoon", genres: [16])
        let candidates = [gMovie, pg13Movie, rMovie, unratedDrama, unratedFamily]

        let certs: [MediaKey: String] = [
            gMovie.key: "G",
            pg13Movie.key: "PG-13",
            rMovie.key: "R",
        ]

        // Teen profile (13+): G, PG-13, and unrated allowed; R blocked.
        let teenProfile = Profile(id: "teen", name: "Teen", updatedAt: .now, maturity: .age13, isKids: false)
        let teenCtx = RandomPickerContext(contentFilter: teenProfile.contentFilter, certifications: certs)
        let teenEligible = RandomPickerEngine.eligible(
            from: candidates,
            filter: RandomPickerFilter(hideWatched: false),
            context: teenCtx
        )
        #expect(teenEligible.map(\.key) == [gMovie.key, pg13Movie.key, unratedDrama.key, unratedFamily.key])

        // Kids profile (7+, familyOnlyWhenUnrated): only G and unrated Family/Animation allowed.
        let kidsProfile = Profile(id: "kids", name: "Kids", updatedAt: .now, maturity: .age7, isKids: true)
        let kidsCtx = RandomPickerContext(contentFilter: kidsProfile.contentFilter, certifications: certs)
        let kidsEligible = RandomPickerEngine.eligible(
            from: candidates,
            filter: RandomPickerFilter(hideWatched: false),
            context: kidsCtx
        )
        #expect(kidsEligible.map(\.key) == [gMovie.key, unratedFamily.key])
    }

    // MARK: - HiddenTitlesStore Guard

    @Test func alwaysRespectsHiddenTitlesStorePerProfile() {
        let suite = UserDefaults(suiteName: "randomPicker.hidden.\(UUID().uuidString)")!
        let prefs = PreferencesStore(defaults: suite)
        let store = HiddenTitlesStore(prefs: prefs)

        let a = makeMovie(1, "Alpha")
        let b = makeMovie(2, "Beta")
        let c = makeMovie(3, "Gamma")
        store.hide(b, profileID: "alex")

        // Profile "alex" must never receive hidden title B.
        let alexCtx = RandomPickerContext(hiddenTitles: store, profileID: "alex")
        let alexEligible = RandomPickerEngine.eligible(
            from: [a, b, c],
            filter: RandomPickerFilter(hideWatched: false),
            context: alexCtx
        )
        #expect(alexEligible.map(\.key) == [a.key, c.key])

        // Profile "sam" is unaffected by "alex"'s hidden list.
        let samCtx = RandomPickerContext(hiddenTitles: store, profileID: "sam")
        let samEligible = RandomPickerEngine.eligible(
            from: [a, b, c],
            filter: RandomPickerFilter(hideWatched: false),
            context: samCtx
        )
        #expect(samEligible.map(\.key) == [a.key, b.key, c.key])

        // Unhiding restores B for "alex".
        store.unhide(b.key, profileID: "alex")
        let restoredCtx = RandomPickerContext(hiddenTitles: store, profileID: "alex")
        let restoredEligible = RandomPickerEngine.eligible(
            from: [a, b, c],
            filter: RandomPickerFilter(hideWatched: false),
            context: restoredCtx
        )
        #expect(restoredEligible.map(\.key) == [a.key, b.key, c.key])
    }

    // MARK: - No-Repeat Session Deck & Exhaustion

    @Test func noRepeatDeckCyclesCleanlyAndResetsOnExhaustion() {
        let candidates = [
            makeMovie(1, "One"),
            makeMovie(2, "Two"),
            makeMovie(3, "Three"),
            makeMovie(4, "Four"),
        ]
        let filter = RandomPickerFilter(hideWatched: false)
        let ctx = RandomPickerContext()
        var engine = RandomPickerEngine()
        var rng = SeededRNG(seed: 42)

        // First full cycle: 4 unique picks, zero repeats, no reset yet.
        var firstCycle: [MediaKey] = []
        for step in 0..<4 {
            let result = engine.pickNext(from: candidates, filter: filter, context: ctx, using: &rng)
            #expect(result.pick != nil)
            #expect(result.totalCount == 4)
            #expect(result.remainingCount == 3 - step)
            #expect(!result.didResetDeck)
            firstCycle.append(result.pick!.key)
        }
        #expect(Set(firstCycle).count == 4)
        #expect(engine.deckResetCount == 0)

        // Fifth pick: deck is exhausted, resets cleanly, and avoids repeating the 4th pick back-to-back.
        let afterReset = engine.pickNext(from: candidates, filter: filter, context: ctx, using: &rng)
        #expect(afterReset.didResetDeck)
        #expect(afterReset.totalCount == 4)
        #expect(afterReset.remainingCount == 3)
        #expect(engine.deckResetCount == 1)
        #expect(afterReset.pick?.key != firstCycle.last)

        // Complete the rest of the second cycle: still all 4 unique items with zero repeats.
        var secondCycle: [MediaKey] = [afterReset.pick!.key]
        for step in 1..<4 {
            let result = engine.pickNext(from: candidates, filter: filter, context: ctx, using: &rng)
            #expect(!result.didResetDeck)
            #expect(result.remainingCount == 3 - step)
            secondCycle.append(result.pick!.key)
        }
        #expect(Set(secondCycle).count == 4)
        #expect(engine.deckResetCount == 1)
    }

    @Test func singleItemAndEmptyPoolEdgeCases() {
        let solo = makeMovie(1, "Solo")
        let filter = RandomPickerFilter(hideWatched: false)
        var engine = RandomPickerEngine()
        var rng = SeededRNG(seed: 7)

        let empty = engine.pickNext(from: [], filter: filter, context: .init(), using: &rng)
        #expect(empty == RandomPickResult(pick: nil, remainingCount: 0, totalCount: 0, didResetDeck: false))

        // Duplicate candidates are deduplicated.
        let first = engine.pickNext(from: [solo, solo], filter: filter, context: .init(), using: &rng)
        #expect(first.pick == solo)
        #expect(first.totalCount == 1)
        #expect(first.remainingCount == 0)
        #expect(!first.didResetDeck)

        let second = engine.pickNext(from: [solo], filter: filter, context: .init(), using: &rng)
        #expect(second.pick == solo)
        #expect(second.didResetDeck)
        #expect(engine.deckResetCount == 1)

        engine.resetDeck()
        #expect(engine.seenKeys.isEmpty)
        #expect(engine.currentPick == nil)
        #expect(engine.deckResetCount == 0)
    }

    // MARK: - Explore Discover Queries

    @Test func discoverQueriesApplyTypeMoodRuntimeAndRating() {
        let movieFilter = RandomPickerFilter(
            source: .explore,
            type: .movies,
            mood: .cosy,
            maxRuntimeMinutes: 90,
            minRating: 8.0
        )
        let movieQueries = RandomPickerEngine.discoverQueries(for: movieFilter)
        #expect(movieQueries.count == 1)
        #expect(movieQueries[0].kind == .movie)
        // Takes the stricter rating (8.0 vs cosy's 6.5) and stricter runtime (90 vs cosy's 120).
        #expect(movieQueries[0].minRating == 8.0)
        #expect(movieQueries[0].maxRuntime == 90)

        let tvFilter = RandomPickerFilter(
            source: .explore,
            type: .tvShows,
            mood: .cosy,
            maxRuntimeMinutes: 90,
            minRating: 7.0
        )
        let tvQueries = RandomPickerEngine.discoverQueries(for: tvFilter)
        #expect(tvQueries.count == 1)
        #expect(tvQueries[0].kind == .series)
        #expect(tvQueries[0].maxRuntime == nil)
        #expect(tvQueries[0].minRating == 7.0)

        // Spooky has no TV query, so .all produces only the movie query.
        let spookyAll = RandomPickerEngine.discoverQueries(for: RandomPickerFilter(source: .explore, type: .all, mood: .spooky))
        #expect(spookyAll.map(\.kind) == [.movie])
    }
}
