import Domain
@testable import Features
import Foundation
import Metadata
import Testing
import TestingSupport

private let refNow = ISO8601DateFormatter().date(from: "2026-10-29T12:00:00Z")!
private let oneDay: TimeInterval = 86_400
private let oneHour: TimeInterval = 3600

private func makeDate(year: Int, month: Int = 6, day: Int = 1) -> Date {
    var c = DateComponents()
    c.year = year; c.month = month; c.day = day; c.hour = 12
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    return cal.date(from: c)!
}

private func film(
    _ id: Int,
    _ name: String? = nil,
    genres: [Int],
    rating: Double? = 7.5,
    votes: Int? = 4000,
    year: Int? = 2022,
    lang: String? = "en"
) -> Title {
    Title(
        key: .movie(tmdbID: id),
        kind: .movie,
        name: name ?? "Film \(id)",
        releaseDate: year.map { makeDate(year: $0) },
        genreIDs: genres,
        voteAverage: rating,
        voteCount: votes,
        originalLanguage: lang
    )
}

private func completed(_ key: MediaKey, hoursAgo: Double) -> WatchProgress {
    WatchProgress(
        key: key,
        position: 3600,
        duration: 3600,
        isCompleted: true,
        updatedAt: refNow.addingTimeInterval(-hoursAgo * oneHour)
    )
}

private func partial(_ key: MediaKey, _ fraction: Double, daysAgo: Double) -> WatchProgress {
    WatchProgress(
        key: key,
        position: 3600 * fraction,
        duration: 3600,
        updatedAt: refNow.addingTimeInterval(-daysAgo * oneDay)
    )
}

// MARK: - Stage 1: Signal Ingestion

@Suite struct RecommendationEngineStage1Tests {
    @Test func fineGrainedStarRatingsMapSmoothlyOntoWeightScale() {
        #expect(abs(TasteSignals.starWeight(5.0) - 3.0) < 1e-9)
        #expect(abs(TasteSignals.starWeight(4.5) - 2.4) < 1e-9)
        #expect(abs(TasteSignals.starWeight(4.0) - 1.8) < 1e-9)
        #expect(abs(TasteSignals.starWeight(3.5) - 1.1) < 1e-9)
        #expect(abs(TasteSignals.starWeight(3.0) - 0.4) < 1e-9)
        #expect(abs(TasteSignals.starWeight(2.5) - (-0.3)) < 1e-9)
        #expect(abs(TasteSignals.starWeight(2.0) - (-1.0)) < 1e-9)
        #expect(abs(TasteSignals.starWeight(1.0) - (-2.2)) < 1e-9)
        #expect(abs(TasteSignals.starWeight(0.5) - (-2.8)) < 1e-9)
        // Clamping out-of-range inputs
        #expect(TasteSignals.starWeight(6.0) == TasteSignals.starWeight(5.0))
        #expect(TasteSignals.starWeight(0.0) == TasteSignals.starWeight(0.5))

        // RatingEntry(stars:date:) integrates directly into TasteRules.weight and TasteSignals
        let lovedKey = MediaKey.movie(tmdbID: 1)
        let dislikedKey = MediaKey.movie(tmdbID: 2)
        let ratings: [MediaKey: RatingEntry] = [
            lovedKey: RatingEntry(stars: 5.0, date: refNow),
            dislikedKey: RatingEntry(stars: 1.5, date: refNow),
        ]
        #expect(abs(TasteRules.weight(base: 2, entry: ratings[lovedKey]) - 3.0) < 1e-9)
        #expect(abs(TasteRules.weight(base: 2, entry: ratings[dislikedKey]) - (-1.6)) < 1e-9)

        let signals = TasteSignals(ratings: ratings).extract(now: refNow)
        #expect(signals.first { $0.key == lovedKey }?.isLoved == true)
        #expect(signals.first { $0.key == dislikedKey }?.isLoved == false)
    }

    @Test func bingeVelocityBoostsRapidSeriesConsumption() {
        let bingedShow = MediaKey.series(tmdbID: 10)
        let pacedShow = MediaKey.series(tmdbID: 20)

        // 4 episodes finished within 8 hours -> clear binge
        let bingedRecords = (1...4).map { ep in
            completed(bingedShow.episode(season: 1, episode: ep)!, hoursAgo: Double(10 - ep * 2))
        }
        // 4 episodes finished 10 days apart -> steady pace, not a binge
        let pacedRecords = (1...4).map { ep in
            completed(pacedShow.episode(season: 1, episode: ep)!, hoursAgo: Double((4 - ep) * 10 * 24) + 2)
        }

        let signals = TasteSignals(records: bingedRecords + pacedRecords).extract(now: refNow)
        let binged = signals.first { $0.key == bingedShow }
        let paced = signals.first { $0.key == pacedShow }

        #expect(binged != nil && paced != nil)
        #expect((binged?.bingeBonus ?? 0) > 0.5)
        #expect((paced?.bingeBonus ?? 0) == 0)
        #expect((binged?.weight ?? 0) > (paced?.weight ?? 0))
    }

    @Test func rewatchesBoostAffinityAndMarkTitleLoved() {
        let rewatched = MediaKey.movie(tmdbID: 5)
        let once = MediaKey.movie(tmdbID: 6)
        let records = [
            completed(rewatched, hoursAgo: 2),
            completed(once, hoursAgo: 2),
        ]
        let signals = TasteSignals(records: records, rewatchCounts: [rewatched: 2]).extract(now: refNow)
        let rw = signals.first { $0.key == rewatched }!
        let single = signals.first { $0.key == once }!

        #expect(rw.rewatchCount == 2)
        #expect(rw.isLoved == true)
        #expect(rw.weight > single.weight)
        #expect(abs((rw.weight - single.weight) - TasteSignals.rewatchBonus(count: 2)) < 1e-9)
    }

    @Test func myListSavesProvideSoftPositiveSignalWithoutDoubleCounting() {
        let savedUnwatched = MediaKey.movie(tmdbID: 1)
        let savedAndWatched = MediaKey.movie(tmdbID: 2)
        let savedAndHidden = MediaKey.movie(tmdbID: 3)

        let signals = TasteSignals(
            records: [completed(savedAndWatched, hoursAgo: 4)],
            watchlist: [
                .init(key: savedUnwatched, addedAt: refNow),
                .init(key: savedAndWatched, addedAt: refNow),
                .init(key: savedAndHidden, addedAt: refNow),
            ],
            notInterested: [savedAndHidden]
        ).extract(now: refNow)

        let unwatchedSig = signals.first { $0.key == savedUnwatched }
        #expect(unwatchedSig?.kind == .watchlist)
        #expect(unwatchedSig?.weight == TasteSignals.watchlistWeight)
        // Watched title isn't duplicated as a watchlist signal
        #expect(signals.filter { $0.key == savedAndWatched }.count == 1)
        // Not Interested suppresses watchlist signal
        #expect(signals.filter { $0.key == savedAndHidden && $0.kind == .watchlist }.isEmpty)
        #expect(signals.first { $0.key == savedAndHidden }?.kind == .notInterested)

        // Abandoned movie remains negative
        let abandoned = MediaKey.movie(tmdbID: 99)
        let abSignals = TasteSignals(records: [partial(abandoned, 0.4, daysAgo: 20)]).extract(now: refNow)
        #expect(abSignals.first { $0.key == abandoned }?.weight == TasteRules.abandonedBase)
    }
}

// MARK: - Stage 2: TF-IDF, Era, Language & Runtime

@Suite struct RecommendationEngineStage2Tests {
    @Test func tfidfDownWeightsUbiquitousGenresInFavorOfDistinctiveOnes() {
        // Candidate pool: 8 of 10 titles have Drama (18), only 2 have Mystery (9648).
        var candidates: [Title] = (1...8).map { film($0, "Drama \($0)", genres: [18], rating: 7.5) }
        candidates.append(film(9, "Pure Mystery", genres: [9648], rating: 7.5))
        candidates.append(film(10, "Mystery Noir", genres: [9648, 53], rating: 7.5))

        let idf = TFIDFWeights.compute(candidates: candidates)
        #expect(idf.genreWeight(9648) > idf.genreWeight(18))

        // User has identical raw affinity for Drama (18) and Mystery (9648).
        var profile = TasteProfile()
        profile.genres = [18: 2.0, 9648: 2.0]

        var pool = CandidatePool()
        pool.add(candidates, channel: .catalog(.trending))
        let ranked = RecommendationRanker.rank(
            pool: pool,
            profile: profile,
            excluded: [],
            genreNames: [18: "Drama", 9648: "Mystery", 53: "Thriller"],
            now: refNow,
            limit: 5
        )
        // Distinctive Mystery should beat ubiquitous Drama at #1.
        #expect(ranked.first?.title.key == .movie(tmdbID: 9))
        #expect(ranked.first?.reason == "Because you like Mystery")
    }

    @Test func eraLanguageAndRuntimeAffinityShapeProfileAndScoring() {
        let k1 = MediaKey.movie(tmdbID: 1), k2 = MediaKey.movie(tmdbID: 2), k3 = MediaKey.movie(tmdbID: 3)
        let traits: [MediaKey: TitleTraits] = [
            k1: TitleTraits(genres: [53], releaseDate: makeDate(year: 1995), originalLanguage: "ko", runtimeMinutes: 118),
            k2: TitleTraits(genres: [53], releaseDate: makeDate(year: 1998), originalLanguage: "ko", runtimeMinutes: 124),
            k3: TitleTraits(genres: [53], releaseDate: makeDate(year: 1993), originalLanguage: "ko", runtimeMinutes: 115),
        ]
        let signals = TasteSignals(
            records: [completed(k1, hoursAgo: 10), completed(k2, hoursAgo: 20), completed(k3, hoursAgo: 30)]
        )
        let profile = signals.buildProfile(traits: traits, now: refNow)

        #expect(profile.topDecades.first == 1990)
        #expect(profile.topLanguages.first == "ko")
        #expect(profile.runtimePreference != nil)
        #expect(abs((profile.runtimePreference?.meanMinutes ?? 0) - 119.0) < 2.0)

        // Two otherwise identical Thrillers: one 1990s Korean ~120m, one 2024 English 190m.
        let match = film(100, "90s Korean Thriller", genres: [53], rating: 7.5, year: 1997, lang: "ko")
        let mismatch = film(101, "Long Modern Thriller", genres: [53], rating: 7.5, year: 2024, lang: "en")
        let candTraits: [MediaKey: TitleTraits] = [
            match.key: TitleTraits(genres: [53], releaseDate: match.releaseDate, originalLanguage: "ko", runtimeMinutes: 120),
            mismatch.key: TitleTraits(genres: [53], releaseDate: mismatch.releaseDate, originalLanguage: "en", runtimeMinutes: 190),
        ]

        var pool = CandidatePool()
        pool.add([mismatch, match], channel: .catalog(.popular), traits: candTraits)

        let idf = TFIDFWeights.compute(candidates: [mismatch, match], traits: candTraits)
        let matchScore = RecommendationRanker.score(pool.items[match.key]!, profile: profile, idf: idf, now: refNow)
        let mismatchScore = RecommendationRanker.score(pool.items[mismatch.key]!, profile: profile, idf: idf, now: refNow)

        #expect(matchScore.eraBonus > mismatchScore.eraBonus)
        #expect(matchScore.languageBonus > mismatchScore.languageBonus)
        #expect(matchScore.runtimeBonus > mismatchScore.runtimeBonus)
        #expect(matchScore.total > mismatchScore.total)
    }
}

// MARK: - Stage 3: Collaborative Seeding & Multi-Channel Pool

@Suite struct RecommendationEngineStage3Tests {
    private static func tmdbRecPage(_ ids: [Int], tv: Bool = false) -> FixtureHTTPClient.Reply {
        let results: [[String: Any]] = ids.map { id in
            var obj: [String: Any] = [
                "id": id,
                "overview": "",
                "genre_ids": [878],
                "vote_average": 7.8,
                "vote_count": 3000,
                "original_language": "en",
            ]
            if tv {
                obj["name"] = "Rec Show \(id)"
                obj["first_air_date"] = "2023-01-01"
                obj["media_type"] = "tv"
            } else {
                obj["title"] = "Rec Film \(id)"
                obj["release_date"] = "2023-01-01"
                obj["media_type"] = "movie"
            }
            return obj
        }
        let body = try! JSONSerialization.data(withJSONObject: ["page": 1, "results": results, "total_pages": 1])
        return .init(body: body)
    }

    @Test func tmdbRecommendationsEndpointFetchesMovieAndTVAndCaches() async throws {
        let http = FixtureHTTPClient()
        http.on("movie/693134/recommendations", Self.tmdbRecPage([501, 502]))
        http.on("tv/95396/recommendations", Self.tmdbRecPage([601, 602], tv: true))

        let tmdb = TMDBService(credential: .apiKey("0123456789abcdef0123456789abcdef"), http: http)
        let cached = CachedMetadataProvider(tmdb)

        let moviePage = try await cached.recommendations(for: .movie(tmdbID: 693134), page: 1)
        #expect(moviePage.items.map(\.key) == [.movie(tmdbID: 501), .movie(tmdbID: 502)])
        #expect(moviePage.items.first?.originalLanguage == "en")

        let tvPage = try await cached.recommendations(for: .series(tmdbID: 95396), page: 1)
        #expect(tvPage.items.map(\.key) == [.series(tmdbID: 601), .series(tmdbID: 602)])

        let countAfterFirst = http.requests.count
        #expect(countAfterFirst == 2)

        // Second call hits memory cache without another HTTP request.
        let moviePageCached = try await cached.recommendations(for: .movie(tmdbID: 693134), page: 1)
        #expect(moviePageCached == moviePage)
        #expect(http.requests.count == countAfterFirst)

        // Cinemeta-only provider gracefully skips collaborative recommendations.
        let cinemetaCached = CachedMetadataProvider(CinemetaMetadataProvider(http: http))
        let empty = try await cinemetaCached.recommendations(for: .movie(tmdbID: 693134), page: 1)
        #expect(empty.items.isEmpty)
        #expect(http.requests.count == countAfterFirst)
    }

    @Test func collaborativeSeedingBoostsAndExplainsLovedSeed() async {
        let dune = film(693134, "Dune: Part Two", genres: [878, 12], rating: 8.3)
        let collabHit = film(201, "Blade Runner 2049", genres: [878], rating: 7.6)
        let plainCatalog = film(202, "Generic Sci-Fi", genres: [878], rating: 7.8)

        var pool = CandidatePool()
        pool.add([plainCatalog, collabHit], channel: .catalog(.trending))

        // Seed via CollaborativeSeeder using pre-cached collaborative list (0 network calls).
        let fetched = await CollaborativeSeeder.seed(
            into: &pool,
            seeds: [(title: dune, weight: 3.0, loved: true)],
            metadata: SampleMetadataProvider(),
            cached: [dune.key: [collabHit]],
            rateLimitDelay: .zero
        )
        #expect(fetched.isEmpty)

        var profile = TasteProfile()
        profile.genres = [878: 2.0]

        let ranked = RecommendationRanker.rank(
            pool: pool,
            profile: profile,
            excluded: [dune.key],
            genreNames: [878: "Science Fiction"],
            now: refNow
        )

        #expect(ranked.first?.title.key == collabHit.key)
        #expect(ranked.first?.reason == "Because you loved Dune: Part Two")
    }
}

// MARK: - Stage 4: Scoring, Explainability & MMR Diversity Re-ranking

@Suite struct RecommendationEngineStage4Tests {
    @Test func mmrDiversityRerankingSpreadsGenresWhileRespectingFranchiseCapAndStretch() {
        var profile = TasteProfile()
        profile.genres = [878: 3.0, 9648: 2.75, 53: 2.7]

        // Balanced genre document frequencies (4 each) so IDF is equal across the three genres,
        // isolating MMR's diversity effect from TF-IDF.
        let scifi1 = film(1, "Star Drift", genres: [878], rating: 8.0)
        let scifi2 = film(2, "Star Drift 2", genres: [878], rating: 8.0)
        let scifi3 = film(3, "Star Drift 3", genres: [878], rating: 8.0) // blocked by franchise cap (2)
        let scifi4 = film(4, "Nebula Echo", genres: [878], rating: 7.95)
        let mysteries = [
            film(5, "Glass Clue", genres: [9648], rating: 7.9),
            film(6, "Silent Witness", genres: [9648], rating: 7.4),
            film(7, "Locked Room", genres: [9648], rating: 7.3),
            film(8, "Paper Trail", genres: [9648], rating: 7.2),
        ]
        let thrillers = [
            film(9, "Night Wire", genres: [53], rating: 7.85),
            film(10, "Cold Pursuit", genres: [53], rating: 7.4),
            film(11, "Shadow Run", genres: [53], rating: 7.3),
            film(12, "Dead Drop", genres: [53], rating: 7.2),
        ]

        var pool = CandidatePool()
        pool.add([scifi1, scifi2, scifi3, scifi4] + mysteries + thrillers, channel: .catalog(.popular))

        let names = [878: "Science Fiction", 9648: "Mystery", 53: "Thriller"]

        // Pure relevance (lambda = 1.0): Sci-Fi fills the top 3 slots (minus Star Drift 3 via franchise cap).
        let pureRel = RecommendationRanker.rank(
            pool: pool, profile: profile, excluded: [], genreNames: names, now: refNow,
            config: .init(mmrLambda: 1.0)
        )
        #expect(pureRel.prefix(3).allSatisfy { $0.title.genreIDs == [878] })
        #expect(pureRel.filter { TopPicks.franchise($0.title.name) == "star drift" }.count == 2)

        // MMR diversity (lambda = 0.65): after picking a Sci-Fi title, Mystery & Thriller jump into top 3 ahead of Sci-Fi clones.
        let diverse = RecommendationRanker.rank(
            pool: pool, profile: profile, excluded: [], genreNames: names, now: refNow,
            config: .init(mmrLambda: 0.65)
        )
        #expect(diverse.filter { TopPicks.franchise($0.title.name) == "star drift" }.count == 2)
        let top3Genres = Set(diverse.prefix(3).flatMap(\.title.genreIDs))
        #expect(top3Genres.count == 3)
    }

    @Test func explainabilityProducesClearHonestReasonsAndStretchPick() {
        let villeneuve = CreditPerson(id: 137427, name: "Denis Villeneuve", role: "Director")
        var profile = TasteProfile()
        profile.genres = [878: 2.0, 9648: 2.0]
        profile.people[villeneuve.id] = LearntTrait(id: villeneuve.id, name: "Denis Villeneuve", weight: 3.0, titles: 2, isMaker: true)

        let byDirector = film(1, "Incendies Followup", genres: [878], rating: 7.8, votes: 5000)
        let hiddenGem = film(2, "Primer", genres: [878], rating: 8.1, votes: 1200)
        let mystery = film(3, "Knives", genres: [9648], rating: 7.6, votes: 8000)
        let extraNames = ["Alpha Orbit", "Beta Horizon", "Gamma Pulse", "Delta Void", "Epsilon Gate", "Zeta Core", "Eta Spark"]
        let extras = extraNames.enumerated().map { idx, name in film(10 + idx, name, genres: [878], rating: 7.2, votes: 4000) }
        let stretch = film(99, "Free Solo", genres: [99], rating: 8.4, votes: 6000)

        var pool = CandidatePool()
        pool.add([byDirector, hiddenGem, mystery] + extras + [stretch], channel: .catalog(.trending), traits: [
            byDirector.key: TitleTraits(genres: [878], people: [villeneuve]),
        ])

        let picks = RecommendationRanker.rank(
            pool: pool,
            profile: profile,
            excluded: [],
            genreNames: [878: "Science Fiction", 9648: "Mystery", 99: "Documentary"],
            now: refNow,
            limit: 10
        )

        #expect(picks.first { $0.title.key == byDirector.key }?.reason == "From Denis Villeneuve")
        #expect(picks.first { $0.title.key == hiddenGem.key }?.reason == "Hidden gem · 8.1")
        #expect(picks.first { $0.title.key == mystery.key }?.reason == "Because you like Mystery")
        #expect(picks.count >= 8)
        #expect(picks[7].title.key == stretch.key)
        #expect(picks[7].reason == "Something different")
    }
}

// MARK: - Stage 4b: On-Device Weight Learner Tests

@Suite struct TasteWeightLearnerTests {
    @Test func coldStartUnderTenTitlesStaysAnchoredToDefaultPrior() {
        var records: [WatchProgress] = []
        var titles: [MediaKey: Title] = [:]
        var traits: [MediaKey: TitleTraits] = [:]

        for i in 1...9 {
            let t = film(i, "Film \(i)", genres: [878], rating: 8.5, votes: 10_000)
            titles[t.key] = t
            traits[t.key] = TitleTraits(genres: [878], releaseDate: t.releaseDate, originalLanguage: "en", runtimeMinutes: 120)
            records.append(completed(t.key, hoursAgo: Double(i * 12)))
        }

        let signals = TasteSignals(records: records).extract(now: refNow)
        let learned = TasteWeightLearner.learn(signals: signals, titles: titles, traits: traits, now: refNow)
        #expect(learned == LearnedWeights.defaultPrior)
    }

    @Test func leaveOneOutPreventsTargetLeakage() throws {
        // One unique film with a unique genre (999) and unique director (77777),
        // alongside 3 Sci-Fi films by another director.
        let uniqueDir = CreditPerson(id: 77777, name: "Unique Auteur", role: "Director")
        let otherDir = CreditPerson(id: 88888, name: "Other Director", role: "Director")

        let uniqueFilm = film(1, "One-Off", genres: [999], rating: 8.0, votes: 5000, year: 1975, lang: "fr")
        let others = (2...4).map { film($0, "SciFi \($0)", genres: [878], rating: 7.5, votes: 5000, year: 2022, lang: "en") }

        var titles: [MediaKey: Title] = [uniqueFilm.key: uniqueFilm]
        var traits: [MediaKey: TitleTraits] = [
            uniqueFilm.key: TitleTraits(
                genres: [999],
                people: [uniqueDir],
                keywords: [Keyword(id: 555, name: "unique")],
                releaseDate: uniqueFilm.releaseDate,
                originalLanguage: "fr",
                runtimeMinutes: 150
            ),
        ]
        var records = [completed(uniqueFilm.key, hoursAgo: 2)]
        for (idx, f) in others.enumerated() {
            titles[f.key] = f
            traits[f.key] = TitleTraits(genres: [878], people: [otherDir], releaseDate: f.releaseDate, originalLanguage: "en", runtimeMinutes: 110)
            records.append(completed(f.key, hoursAgo: Double((idx + 2) * 12)))
        }

        let signals = TasteSignals(records: records).extract(now: refNow)
        let examples = TasteWeightLearner.buildExamples(signals: signals, titles: titles, traits: traits, now: refNow)

        let uniqueEx = try #require(examples.first { $0.key == uniqueFilm.key })
        // Because of strict leave-one-out, uniqueFilm's own genre (999), director (77777),
        // keyword (555), decade (1970s), and language ("fr") MUST NOT leak into its features.
        #expect(uniqueEx.features[0] == 0)   // genreTaste
        #expect(uniqueEx.features[1] == 0)   // traitScore
        #expect(uniqueEx.features[2] <= 0)   // era/language/runtime (no positive match from itself)

        // Meanwhile, one of the 3 Sci-Fi films by otherDir DOES see the other 2 films in its LOO profile.
        let otherEx = examples.first { $0.key == others[0].key }!
        #expect(otherEx.features[0] > 0)      // genuine genre match from the other 2 films
        #expect(otherEx.features[1] > 0)      // genuine director match from the other 2 films
    }

    @Test func syntheticDirectorAndQualityLoverShiftsWeightsAwayFromGenre() {
        // Synthetic user with 36 labeled films across diverse genres:
        // - 12 loved (5★) films by favorite directors (moderate rating 6.6 -> director drives the love)
        // - 12 loved (5★) acclaimed films (rating 8.9, random directors -> quality drives the love)
        // - 12 disliked (1★) low-rated films (rating 4.5, random directors) in the exact same genres
        let favDir1 = CreditPerson(id: 1001, name: "Denis Villeneuve", role: "Director")
        let favDir2 = CreditPerson(id: 1002, name: "Bong Joon-ho", role: "Director")
        let genresCycle = [18, 28, 35, 53, 878, 9648]

        var records: [WatchProgress] = []
        var ratings: [MediaKey: RatingEntry] = [:]
        var titles: [MediaKey: Title] = [:]
        var traits: [MediaKey: TitleTraits] = [:]

        for i in 1...12 {
            let g = genresCycle[i % genresCycle.count]
            let dir = i % 2 == 0 ? favDir1 : favDir2
            let t = film(i, "Auteur \(i)", genres: [g], rating: 6.6, votes: 15_000, year: 2020, lang: "en")
            titles[t.key] = t
            traits[t.key] = TitleTraits(genres: [g], people: [dir], releaseDate: t.releaseDate, originalLanguage: "en", runtimeMinutes: 130)
            records.append(completed(t.key, hoursAgo: Double(i * 24)))
            ratings[t.key] = RatingEntry(stars: 5.0, date: refNow.addingTimeInterval(-Double(i) * oneDay))
        }

        for i in 13...24 {
            let g = genresCycle[i % genresCycle.count]
            let randomDir = CreditPerson(id: 5000 + i, name: "Acclaimed \(i)", role: "Director")
            let t = film(i, "Acclaimed \(i)", genres: [g], rating: 8.9, votes: 20_000, year: 2020, lang: "en")
            titles[t.key] = t
            traits[t.key] = TitleTraits(genres: [g], people: [randomDir], releaseDate: t.releaseDate, originalLanguage: "en", runtimeMinutes: 130)
            records.append(completed(t.key, hoursAgo: Double(i * 24)))
            ratings[t.key] = RatingEntry(stars: 5.0, date: refNow.addingTimeInterval(-Double(i) * oneDay))
        }

        for i in 25...36 {
            let g = genresCycle[i % genresCycle.count]
            let randomDir = CreditPerson(id: 9000 + i, name: "Random \(i)", role: "Director")
            let t = film(i, "Dud \(i)", genres: [g], rating: 4.5, votes: 8000, year: 2020, lang: "en")
            titles[t.key] = t
            traits[t.key] = TitleTraits(genres: [g], people: [randomDir], releaseDate: t.releaseDate, originalLanguage: "en", runtimeMinutes: 130)
            records.append(completed(t.key, hoursAgo: Double(i * 24)))
            ratings[t.key] = RatingEntry(stars: 1.0, date: refNow.addingTimeInterval(-Double(i) * oneDay))
        }

        let signals = TasteSignals(records: records, ratings: ratings).extract(now: refNow)
        let learned = TasteWeightLearner.learn(signals: signals, titles: titles, traits: traits, now: refNow)
        let prior = LearnedWeights.defaultPrior

        // Learned weights should boost traits (director) and quality (rating), and reduce relative reliance on genre.
        #expect(learned.traits > prior.traits)
        #expect(learned.quality > prior.quality)
        #expect(learned.genre < prior.genre)
        #expect((learned.traits / prior.traits) > (learned.genre / prior.genre))
        #expect((learned.quality / prior.quality) > (learned.genre / prior.genre))
    }

    @Test func weightsStayWithinSafeNonNegativeBoundsOnAdversarialInputs() {
        let prior = LearnedWeights.defaultPrior
        // Adversarial examples trying to drive weights negative or to +infinity, plus NaN/Inf noise.
        var adversarial: [TasteWeightLearner.Example] = []
        for i in 1...25 {
            adversarial.append(.init(
                key: .movie(tmdbID: i),
                features: [10.0, -5.0, 20.0, 10.0, 1.0],
                target: -100.0,
                sampleWeight: 1.0
            ))
        }
        adversarial.append(.init(
            key: .movie(tmdbID: 999),
            features: [.nan, .infinity, -.infinity, 0, 1],
            target: .nan,
            sampleWeight: 1.0
        ))

        let learned = TasteWeightLearner.fit(examples: adversarial, prior: prior, lambda: 1.0)
        for (w, base) in zip(learned.asArray, prior.asArray) {
            #expect(w.isFinite)
            #expect(w >= base * LearnedWeights.minScale - 1e-12)
            #expect(w <= base * LearnedWeights.maxScale + 1e-12)
            #expect(w > 0)
        }
    }
}

// MARK: - Reviewer Audit Regression Tests (C1–C4 & Edge Cases 5–10)

@Suite struct RecommendationAuditRegressionTests {
    @Test func allPositiveSciFiFanDoesNotCrushGenreWeight() {
        // Realistic all-positive user: 32 finished Sci-Fi movies, rarely thumbs down.
        var records: [WatchProgress] = []
        var titles: [MediaKey: Title] = [:]
        var traits: [MediaKey: TitleTraits] = [:]

        for i in 1...32 {
            let t = film(i, "SciFi \(i)", genres: [878], rating: 7.4 + Double(i % 5) * 0.2, votes: 8000, year: 2020, lang: "en")
            titles[t.key] = t
            traits[t.key] = TitleTraits(genres: [878], releaseDate: t.releaseDate, originalLanguage: "en", runtimeMinutes: 120)
            records.append(completed(t.key, hoursAgo: Double(i * 24)))
        }

        let signals = TasteSignals(records: records).extract(now: refNow)
        let learned = TasteWeightLearner.learn(signals: signals, titles: titles, traits: traits, now: refNow)

        // With target variance guard + unregularized intercept, genre weight stays cleanly at prior (never crushed to 0.1).
        #expect(learned == LearnedWeights.defaultPrior)
        #expect(learned.genre == LearnedWeights.defaultPrior.genre)
    }

    @Test func invalidExamplesDoNotCountTowardMinimumExamples() {
        var mixed: [TasteWeightLearner.Example] = []
        // 8 valid examples (< 10 minimum) + 5 invalid (NaN / zero-weight / wrong length)
        for i in 1...8 {
            mixed.append(.init(key: .movie(tmdbID: i), features: [1, 2, 0, 2, 0], target: i % 2 == 0 ? 3.0 : -2.0, sampleWeight: 1.0))
        }
        mixed.append(.init(key: .movie(tmdbID: 100), features: [.nan, 0, 0, 0, 0], target: 3.0, sampleWeight: 1.0))
        mixed.append(.init(key: .movie(tmdbID: 101), features: [1, 0, 0, 0, 0], target: .infinity, sampleWeight: 1.0))
        mixed.append(.init(key: .movie(tmdbID: 102), features: [1, 0, 0, 0, 0], target: 3.0, sampleWeight: 0.0))
        mixed.append(.init(key: .movie(tmdbID: 103), features: [1, 0], target: 3.0, sampleWeight: 1.0))
        mixed.append(.init(key: .movie(tmdbID: 104), features: [1, 0, 0, 0, 0], target: 3.0, sampleWeight: -1.0))

        let learned = TasteWeightLearner.fit(examples: mixed)
        #expect(learned == LearnedWeights.defaultPrior)
    }

    @Test func notInterestedDeduplicatesWatchedSignal() {
        let key = MediaKey.movie(tmdbID: 42)
        let signals = TasteSignals(
            records: [completed(key, hoursAgo: 4)],
            ratings: [key: RatingEntry(stars: 5.0, date: refNow)],
            notInterested: [key]
        ).extract(now: refNow)

        let matching = signals.filter { $0.key == key }
        #expect(matching.count == 1)
        #expect(matching.first?.kind == .notInterested)
        #expect(matching.first?.weight == TasteRules.notInterestedWeight)
    }

    @Test func fingerprintChangesOnWatchlistNotInterestedAndContentFilter() {
        let base = HomeHistory(records: [completed(.movie(tmdbID: 1), hoursAgo: 10)], ratings: [:])
        let withWatchlist = HomeHistory(
            records: base.records,
            ratings: [:],
            watchlist: [.init(key: .movie(tmdbID: 2))]
        )
        let withHidden = HomeHistory(
            records: base.records,
            ratings: [:],
            notInterested: [.movie(tmdbID: 3)]
        )
        let fpBase = base.fingerprint(.all, contentFilter: nil)
        #expect(fpBase != withWatchlist.fingerprint(.all, contentFilter: nil))
        #expect(fpBase != withHidden.fingerprint(.all, contentFilter: nil))
        #expect(fpBase != base.fingerprint(.all, contentFilter: ContentFilter(maximum: .age7)))
    }

    @Test func cachedRecommendationsInvalidateWhenContentFilterChanges() {
        var snap = PersonalHomeSnapshot()
        let seed = MediaKey.movie(tmdbID: 10)
        snap.recommendations[seed.rawValue] = .init(fetchedAt: refNow, titles: [film(11, genres: [878])], filterKey: "none")

        #expect(snap.freshRecommendations(for: seed, filterKey: "none", now: refNow)?.count == 1)
        // Switching to a stricter maturity filter invalidates recommendations cached under "none".
        #expect(snap.freshRecommendations(for: seed, filterKey: "pg13", now: refNow) == nil)
    }

    @Test func stretchPickChecksTraitsGenresForNegativeGenreExclusion() {
        var profile = TasteProfile()
        profile.genres = [878: 2.0, 27: -2.0] // Likes Sci-Fi, dislikes Horror (27)

        let extraNames = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta"]
        let scifi = extraNames.enumerated().map { idx, name in film(10 + idx, name, genres: [878], rating: 7.5, votes: 4000) }
        // Candidate with empty title.genreIDs but Horror (27) in its TitleTraits: MUST NOT become a stretch pick.
        let hiddenHorror = Title(key: .movie(tmdbID: 90), kind: .movie, name: "Creepy", genreIDs: [], voteAverage: 8.8, voteCount: 5000)
        let safeDoc = film(91, "Ocean World", genres: [99], rating: 8.3, votes: 5000)

        var pool = CandidatePool()
        pool.add(scifi + [hiddenHorror, safeDoc], channel: .catalog(.popular), traits: [
            hiddenHorror.key: TitleTraits(genres: [27]),
        ])

        let picks = RecommendationRanker.rank(
            pool: pool,
            profile: profile,
            excluded: [],
            genreNames: [878: "Science Fiction", 99: "Documentary"],
            now: refNow,
            limit: 10
        )

        #expect(!picks.contains { $0.title.key == hiddenHorror.key })
        #expect(picks.count >= 8)
        #expect(picks[7].title.key == safeDoc.key)
        #expect(picks[7].reason == TopPicks.stretchReason)
    }
}
