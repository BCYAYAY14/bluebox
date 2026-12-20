import Domain
import Foundation
import Metadata

// 4-stage on-device Recommendation Engine (all pure, Swift 6 Sendable):
//   Stage 1: TasteSignals — watch progress, binge velocity, rewatches, My List saves,
//            unified thumbs + 0.5–5.0★ ratings, abandoned films, Not Interested.
//   Stage 2: TasteProfile & TFIDFWeights — TF-IDF genre/keyword weighting, era/decade,
//            original language, movie runtime sweet-spot, directors/creators, cast.
//   Stage 3: CandidatePool & CollaborativeSeeder — multi-channel candidate tagging
//            (catalog lists + TMDB /recommendations collaborative seeding).
//   Stage 4: RecommendationRanker — blended scoring, plain-English explainability,
//            and Maximal Marginal Relevance (MMR) diversity re-ranking.

// MARK: - Stage 1: Signal Ingestion

/// Pure signal ingestion layer turning raw library state into weighted, dated taste signals.
struct TasteSignals: Sendable {
    /// A My List (watchlist) save with an optional timestamp.
    struct WatchlistEntry: Hashable, Sendable {
        let key: MediaKey
        let addedAt: Date?

        init(key: MediaKey, addedAt: Date? = nil) {
            self.key = key
            self.addedAt = addedAt
        }
    }

    /// One extracted taste signal for a movie or series.
    struct Signal: Hashable, Sendable {
        enum Kind: String, Hashable, Sendable {
            case watched
            case rated
            case watchlist
            case notInterested
        }

        let key: MediaKey
        /// Pre-decay signal weight (positive = affinity, negative = aversion).
        let weight: Double
        /// Timestamp used for exponential recency decay, or nil for undated signals (Not Interested).
        let date: Date?
        /// Decay half-life for this signal.
        let halfLife: TimeInterval
        let kind: Kind
        let bingeBonus: Double
        let rewatchCount: Int
        /// True when the user explicitly loved or 4.5–5.0★ rated this title.
        let isLoved: Bool

        /// Weight after exponential recency decay at `now`.
        func decayedWeight(at now: Date) -> Double {
            guard let date, halfLife > 0 else { return weight }
            return weight * pow(0.5, max(0, now.timeIntervalSince(date)) / halfLife)
        }
    }

    /// Soft positive weight for saved-but-unwatched My List items.
    static let watchlistWeight: Double = 0.8
    /// My List saves decay more gently than active watches (90-day half-life).
    static let watchlistHalfLife: TimeInterval = 90 * 86_400

    /// Binge velocity parameters: 3+ completed episodes of a series within 48 hours.
    static let bingeWindow: TimeInterval = 48 * 3600
    static let bingeMinEpisodes: Int = 3
    static let maxBingeBonus: Double = 1.0

    /// Rewatch parameters: diminishing positive boost capped at +1.5.
    static let maxRewatchBonus: Double = 1.5
    static let implicitRewatchSeparation: TimeInterval = 24 * 3600

    let records: [WatchProgress]
    let ratings: [MediaKey: RatingEntry]
    let watchlist: [WatchlistEntry]
    let notInterested: Set<MediaKey>
    let rewatchCounts: [MediaKey: Int]

    init(
        records: [WatchProgress] = [],
        ratings: [MediaKey: RatingEntry] = [:],
        watchlist: [WatchlistEntry] = [],
        notInterested: Set<MediaKey> = [],
        rewatchCounts: [MediaKey: Int] = [:]
    ) {
        self.records = records
        self.ratings = ratings
        self.watchlist = watchlist
        self.notInterested = notInterested
        self.rewatchCounts = rewatchCounts
    }

    /// Smooth piecewise-linear mapping of fine-grained 0.5–5.0★ ratings
    /// (Letterboxd, Trakt, SIMKL) onto the taste weight scale:
    /// 5★ -> +3.0, 4★ -> +1.8, 3★ -> +0.4, 2★ -> -1.0, 1★ -> -2.2, 0.5★ -> -2.8.
    static func starWeight(_ stars: Double) -> Double {
        let s = min(max(stars, 0.5), 5.0)
        if s >= 4.0 {
            // 4.0 -> 1.8, 5.0 -> 3.0
            return 1.8 + (s - 4.0) * 1.2
        } else if s >= 3.0 {
            // 3.0 -> 0.4, 4.0 -> 1.8
            return 0.4 + (s - 3.0) * 1.4
        } else if s >= 2.0 {
            // 2.0 -> -1.0, 3.0 -> 0.4
            return -1.0 + (s - 2.0) * 1.4
        } else {
            // 1.0 -> -2.2, 2.0 -> -1.0 (0.5 -> -2.8)
            return -2.2 + (s - 1.0) * 1.2
        }
    }

    /// Computes a binge velocity bonus in `0...maxBingeBonus` for a series'
    /// completed episode timestamps.
    static func bingeBonus(completedDates: [Date]) -> Double {
        guard completedDates.count >= bingeMinEpisodes else { return 0 }
        let sorted = completedDates.sorted()
        var maxInWindow = 0
        var left = 0
        for right in 0..<sorted.count {
            while sorted[right].timeIntervalSince(sorted[left]) > bingeWindow {
                left += 1
            }
            maxInWindow = max(maxInWindow, right - left + 1)
        }
        guard maxInWindow >= bingeMinEpisodes else { return 0 }
        var minTripleSpan = bingeWindow
        for i in 0...(sorted.count - bingeMinEpisodes) {
            let span = sorted[i + bingeMinEpisodes - 1].timeIntervalSince(sorted[i])
            minTripleSpan = min(minTripleSpan, max(0, span))
        }
        let volumeBonus = 0.5 + min(0.35, Double(maxInWindow - bingeMinEpisodes) * 0.15)
        let speedRatio = max(0, (bingeWindow - minTripleSpan) / bingeWindow)
        let speedBonus = 0.15 * speedRatio
        return min(maxBingeBonus, volumeBonus + speedBonus)
    }

    /// Diminishing positive bonus for rewatches (1 -> +0.75, 2 -> +1.19, 3+ -> +1.5).
    static func rewatchBonus(count: Int) -> Double {
        guard count > 0 else { return 0 }
        return min(maxRewatchBonus, 0.75 * log2(Double(count + 1)))
    }

    /// Extracts all normalized signals across watch history, ratings, My List, and Not Interested.
    func extract(policy: ProgressPolicy = .standard, now: Date) -> [Signal] {
        struct Group {
            var latestDate: Date
            var completedEpisodes: [Date] = []
            var completedByKey: [MediaKey: [Date]] = [:]
            var pastQuarter = false
            var furthest = 0.0
        }

        var groups: [MediaKey: Group] = [:]
        for p in records {
            let key = p.key.seriesKey ?? p.key
            let done = TasteRules.isFinished(p, policy: policy)
            let quarter = done || (p.fraction ?? 0) >= 0.25
            var g = groups[key] ?? Group(latestDate: p.updatedAt)
            g.latestDate = max(g.latestDate, p.updatedAt)
            if done {
                g.completedEpisodes.append(p.updatedAt)
                g.completedByKey[p.key, default: []].append(p.updatedAt)
            }
            g.pastQuarter = g.pastQuarter || quarter
            g.furthest = max(g.furthest, done ? 1 : p.fraction ?? 0)
            groups[key] = g
        }

        var signals: [Signal] = []
        var seen = Set<MediaKey>()

        // 1. Watch progress + binge velocity + rewatches + abandoned films + ratings
        // Not Interested overrides watch/rating signals for the same key (at most 1 signal per MediaKey).
        for (key, g) in groups where !notInterested.contains(key) {
            seen.insert(key)
            let finished = key.isSeries ? g.completedEpisodes.count >= TasteRules.seriesFinishedEpisodes : !g.completedEpisodes.isEmpty
            var base: Double = finished ? 2 : g.pastQuarter ? 1 : 0
            if !finished, !key.isSeries, g.pastQuarter, g.furthest < TasteRules.abandonedBelow,
               now.timeIntervalSince(g.latestDate) >= TasteRules.abandonedAfter {
                base = TasteRules.abandonedBase
            }

            let binge = key.isSeries ? Self.bingeBonus(completedDates: g.completedEpisodes) : 0

            // Implicit rewatches from multiple separated completions of the same item + explicit rewatchCounts.
            var implicitRewatches = 0
            for (_, dates) in g.completedByKey where dates.count > 1 {
                let sorted = dates.sorted()
                var last = sorted[0]
                for d in sorted.dropFirst() where d.timeIntervalSince(last) >= Self.implicitRewatchSeparation {
                    implicitRewatches += 1
                    last = d
                }
            }
            let totalRewatches = max(implicitRewatches, 0) + max(rewatchCounts[key] ?? 0, 0)
            let rewatchBoost = Self.rewatchBonus(count: totalRewatches)

            let entry = ratings[key]
            var w = TasteRules.weight(base: base, entry: entry)
            // Apply binge velocity & rewatch boosts when the user didn't actively dislike/abandon the title.
            if w > 0 {
                w = min(4.0, w + binge + rewatchBoost)
            }
            let loved = Self.isLoved(entry: entry, rewatches: totalRewatches)
            if w != 0 {
                signals.append(Signal(
                    key: key, weight: w, date: g.latestDate, halfLife: TasteRules.halfLife,
                    kind: .watched, bingeBonus: binge, rewatchCount: totalRewatches, isLoved: loved
                ))
            }
        }

        // 2. Rated without watching
        for (key, entry) in ratings where !seen.contains(key) && !notInterested.contains(key) && (key.isMovie || key.isSeries) {
            seen.insert(key)
            let totalRewatches = max(rewatchCounts[key] ?? 0, 0)
            var w = TasteRules.weight(base: 0, entry: entry)
            if w > 0 && totalRewatches > 0 {
                w = min(4.0, w + Self.rewatchBonus(count: totalRewatches))
            }
            if w != 0 {
                signals.append(Signal(
                    key: key, weight: w, date: entry.date, halfLife: TasteRules.halfLife,
                    kind: .rated, bingeBonus: 0, rewatchCount: totalRewatches,
                    isLoved: Self.isLoved(entry: entry, rewatches: totalRewatches)
                ))
            }
        }

        // 3. My List (soft positive signal for saved-but-unwatched items)
        var seenWatchlist = Set<MediaKey>()
        for item in watchlist where !seen.contains(item.key) && !notInterested.contains(item.key)
            && (item.key.isMovie || item.key.isSeries) && seenWatchlist.insert(item.key).inserted {
            signals.append(Signal(
                key: item.key, weight: Self.watchlistWeight, date: item.addedAt ?? now,
                halfLife: Self.watchlistHalfLife, kind: .watchlist, bingeBonus: 0, rewatchCount: 0, isLoved: false
            ))
        }

        // 4. Not Interested (undecayed negative signal)
        for key in notInterested {
            signals.append(Signal(
                key: key, weight: TasteRules.notInterestedWeight, date: nil, halfLife: 0,
                kind: .notInterested, bingeBonus: 0, rewatchCount: 0, isLoved: false
            ))
        }

        return signals.sorted { ($0.date ?? .distantPast, $0.key.rawValue) > ($1.date ?? .distantPast, $1.key.rawValue) }
    }

    private static func isLoved(entry: RatingEntry?, rewatches: Int) -> Bool {
        if let stars = entry?.stars { return stars >= 4.5 }
        if let r = entry?.rating, RatingThumb(r) == .love { return true }
        return rewatches > 0 && (entry == nil || RatingThumb(entry?.rating) != .down)
    }

    /// Stage 1 -> Stage 2: builds a full `TasteProfile` from all ingested signals and title traits.
    func buildProfile(
        traits: [MediaKey: TitleTraits],
        policy: ProgressPolicy = .standard,
        now: Date
    ) -> TasteProfile {
        Self.buildProfile(from: extract(policy: policy, now: now), traits: traits, now: now)
    }

    /// Builds a `TasteProfile` directly from pre-extracted `Signal`s (shared by Stage 2 and leave-one-out weight learning).
    static func buildProfile(
        from extracted: [Signal],
        traits: [MediaKey: TitleTraits],
        now: Date
    ) -> TasteProfile {
        var profile = TasteProfile()
        var runtimeSamples: [(minutes: Double, weight: Double)] = []

        for signal in extracted {
            guard let t = traits[signal.key] else { continue }
            let v = signal.decayedWeight(at: now)
            guard v != 0 else { continue }

            for g in Set(t.genres) {
                profile.genres[g, default: 0] += v
            }

            // Not Interested only counts against genres (preserving TasteRules.profile behavior).
            if signal.kind == .notInterested { continue }

            for p in Set(t.people.map(\.id)) {
                let name = t.people.first { $0.id == p }?.name ?? ""
                let maker = t.people.contains { $0.id == p && ($0.role == "Director" || $0.role == "Creator") }
                var trait = profile.people[p] ?? LearntTrait(id: p, name: name, weight: 0, titles: 0, isMaker: maker)
                trait.weight += v
                if signal.weight > 0 { trait.titles += 1 }
                profile.people[p] = trait
            }

            for k in Set(t.keywords.map(\.id)) {
                let name = t.keywords.first { $0.id == k }?.name ?? ""
                var trait = profile.keywords[k] ?? LearntTrait(id: k, name: name, weight: 0, titles: 0)
                trait.weight += v
                if signal.weight > 0 { trait.titles += 1 }
                profile.keywords[k] = trait
            }

            if let date = t.releaseDate {
                let dec = TFIDFWeights.decade(of: date)
                profile.decades[dec, default: 0] += v
            }

            if let lang = t.originalLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lang.isEmpty {
                profile.languages[lang, default: 0] += v
            }

            if signal.key.isMovie, let runtime = t.runtimeMinutes, runtime > 0, v > 0 {
                runtimeSamples.append((Double(runtime), v))
            }
        }

        if runtimeSamples.count >= 2 {
            let totalWeight = runtimeSamples.reduce(0) { $0 + $1.weight }
            if totalWeight > 0 {
                let mean = runtimeSamples.reduce(0) { $0 + $1.minutes * $1.weight } / totalWeight
                let variance = runtimeSamples.reduce(0) { $0 + pow($1.minutes - mean, 2) * $1.weight } / totalWeight
                profile.runtimePreference = RuntimePreference(
                    meanMinutes: mean,
                    stdDevMinutes: max(20.0, variance.squareRoot()),
                    sampleCount: runtimeSamples.count
                )
            }
        }

        return profile
    }
}

// MARK: - Stage 2: TF-IDF Weighting & Era / Language / Runtime

/// Inverse document frequency weights computed against the candidate pool so ubiquitous genres
/// (Drama, Action, Comedy) don't drown out distinctive tastes (Mystery, Sci-Fi, Thriller).
struct TFIDFWeights: Equatable, Sendable {
    let genreIDF: [Int: Double]
    let keywordIDF: [Int: Double]

    static let empty = TFIDFWeights(genreIDF: [:], keywordIDF: [:])
    private static let gregorian = Calendar(identifier: .gregorian)

    /// Computes normalized smooth IDF weights against `candidates` and optional `traits`.
    /// Mean IDF across genres in the pool is normalized to `1.0` (clamped to `0.35...2.25`).
    static func compute(candidates: [Title], traits: [MediaKey: TitleTraits] = [:]) -> TFIDFWeights {
        guard !candidates.isEmpty else { return .empty }
        let n = Double(candidates.count)

        var genreDF: [Int: Int] = [:]
        var keywordDF: [Int: Int] = [:]
        var keywordDocs = 0

        for title in candidates {
            let gs = Set(title.genreIDs.isEmpty ? (traits[title.key]?.genres ?? []) : title.genreIDs)
            for g in gs { genreDF[g, default: 0] += 1 }
            if let kws = traits[title.key]?.keywords, !kws.isEmpty {
                keywordDocs += 1
                for k in Set(kws.map(\.id)) { keywordDF[k, default: 0] += 1 }
            }
        }

        let genreIDF = Self.normalizedIDF(df: genreDF, totalDocs: n)
        let keywordIDF = keywordDocs > 0 ? Self.normalizedIDF(df: keywordDF, totalDocs: Double(keywordDocs)) : [:]
        return TFIDFWeights(genreIDF: genreIDF, keywordIDF: keywordIDF)
    }

    private static func normalizedIDF(df: [Int: Int], totalDocs: Double) -> [Int: Double] {
        guard !df.isEmpty else { return [:] }
        var raw: [Int: Double] = [:]
        var sum = 0.0
        for (id, count) in df {
            // Smooth IDF: log((N + 1) / (df + 1)) + 1
            let v = log((totalDocs + 1.0) / (Double(count) + 1.0)) + 1.0
            raw[id] = v
            sum += v
        }
        let mean = max(sum / Double(df.count), 1e-6)
        return raw.mapValues { min(max($0 / mean, 0.35), 2.25) }
    }

    func genreWeight(_ id: Int) -> Double { genreIDF[id] ?? 1.0 }
    func keywordWeight(_ id: Int) -> Double { keywordIDF[id] ?? 1.0 }

    /// Genre affinity dictionary scaled by candidate-pool IDF.
    func weightedGenres(from profile: TasteProfile) -> [Int: Double] {
        var out: [Int: Double] = [:]
        for (id, value) in profile.genres {
            out[id] = value * genreWeight(id)
        }
        return out
    }

    static func decade(of date: Date) -> Int {
        let year = gregorian.component(.year, from: date)
        return (year / 10) * 10
    }
}

// MARK: - Stage 3: Multi-Channel Candidate Generation

/// Which catalog list a candidate came from.
enum CatalogChannel: String, Hashable, Sendable {
    case trending
    case popular
    case topRated
    case genreDiscover
    case other
}

/// Source channel that produced a recommendation candidate.
enum CandidateChannel: Hashable, Sendable {
    case catalog(CatalogChannel)
    /// Collaborative hit from TMDB `/recommendations` for a seed title the user watched/loved.
    case collaborative(seedKey: MediaKey, seedName: String, seedWeight: Double, loved: Bool)
}

/// A candidate title enriched with optional detail traits and every source channel that surfaced it.
struct CandidateItem: Hashable, Sendable {
    let title: Title
    var traits: TitleTraits?
    var channels: [CandidateChannel]

    init(title: Title, traits: TitleTraits? = nil, channels: [CandidateChannel] = []) {
        self.title = title
        self.traits = traits
        self.channels = channels
    }
}

/// Deduplicated multi-channel candidate pool.
struct CandidatePool: Sendable {
    private var order: [MediaKey] = []
    private(set) var items: [MediaKey: CandidateItem] = [:]

    init() {}

    var count: Int { order.count }
    var isEmpty: Bool { order.isEmpty }
    var allCandidates: [CandidateItem] { order.compactMap { items[$0] } }
    var allTitles: [Title] { order.compactMap { items[$0]?.title } }

    mutating func add(_ titles: [Title], channel: CandidateChannel, traits: [MediaKey: TitleTraits] = [:]) {
        for title in titles {
            if var existing = items[title.key] {
                if !existing.channels.contains(channel) {
                    existing.channels.append(channel)
                }
                if existing.traits == nil, let t = traits[title.key] {
                    existing.traits = t
                }
                items[title.key] = existing
            } else {
                order.append(title.key)
                items[title.key] = CandidateItem(title: title, traits: traits[title.key], channels: [channel])
            }
        }
    }

    mutating func addCollaborative(_ titles: [Title], from seed: Title, seedWeight: Double, loved: Bool,
                                   traits: [MediaKey: TitleTraits] = [:]) {
        add(titles, channel: .collaborative(seedKey: seed.key, seedName: seed.name, seedWeight: seedWeight, loved: loved),
            traits: traits)
    }
}

/// Cached, rate-limited collaborative candidate seeder using TMDB `/movie/{id}/recommendations`
/// and `/tv/{id}/recommendations`. Gracefully skips when Cinemeta-only or offline.
enum CollaborativeSeeder {
    struct Seed: Hashable, Sendable {
        let key: MediaKey
        let weight: Double
        let loved: Bool
    }

    /// Selects the user's top loved and recently finished titles as collaborative seeds.
    static func selectSeeds(from signals: [TasteSignals.Signal], limit: Int = 4, now: Date) -> [Seed] {
        signals
            .filter { ($0.kind == .watched || $0.kind == .rated) && $0.weight > 0 && ($0.key.isMovie || $0.key.isSeries) }
            .sorted { a, b in
                if a.isLoved != b.isLoved { return a.isLoved }
                let wa = a.decayedWeight(at: now), wb = b.decayedWeight(at: now)
                if abs(wa - wb) > 1e-6 { return wa > wb }
                return (a.date ?? .distantPast, a.key.rawValue) > (b.date ?? .distantPast, b.key.rawValue)
            }
            .prefix(limit)
            .map { Seed(key: $0.key, weight: $0.decayedWeight(at: now), loved: $0.isLoved) }
    }

    /// Fetches collaborative recommendations for `seeds` and adds them to `pool`.
    /// Uses `cached` entries first; for uncached seeds calls `MetadataExtras.recommendations(for:page:)`
    /// with gentle pacing, skipping gracefully when offline, rate-limited, or on Cinemeta/sample providers.
    /// Returns any newly fetched lists so callers can persist them in `PersonalHomeSnapshot`.
    @discardableResult
    static func seed(
        into pool: inout CandidatePool,
        seeds: [(title: Title, weight: Double, loved: Bool)],
        metadata: any MetadataProvider,
        cached: [MediaKey: [Title]] = [:],
        rateLimitDelay: Duration = .milliseconds(50)
    ) async -> [MediaKey: [Title]] {
        let extras = metadata as? any MetadataExtras
        var newlyFetched: [MediaKey: [Title]] = [:]
        var fetchedCount = 0

        for s in seeds {
            if let hit = cached[s.title.key] {
                pool.addCollaborative(hit, from: s.title, seedWeight: s.weight, loved: s.loved)
                continue
            }
            guard let extras else { continue }
            if fetchedCount > 0, rateLimitDelay > .zero {
                try? await Task.sleep(for: rateLimitDelay)
            }
            do {
                let page = try await extras.recommendations(for: s.title.key, page: 1)
                fetchedCount += 1
                if !page.items.isEmpty {
                    newlyFetched[s.title.key] = page.items
                    pool.addCollaborative(page.items, from: s.title, seedWeight: s.weight, loved: s.loved)
                }
            } catch {
                // Offline, rate-limited, Cinemeta-only, or missing title: skip gracefully.
                if let metaError = error as? MetadataError, metaError == .offline { break }
                if case .rateLimited? = error as? MetadataError { break }
            }
        }
        return newlyFetched
    }
}

// MARK: - Stage 4: Scoring, Explainability & MMR Diversity Re-ranking

/// Stage 4 ranker: blends collaborative boosts, TF-IDF genre/keyword affinity, people traits,
/// era/language/runtime match, Bayesian quality bar, freshness, and daily jitter, then applies
/// Maximal Marginal Relevance (MMR) re-ranking with franchise capping and 1-in-8 stretch picks.
enum RecommendationRanker {
    struct Config: Equatable, Sendable {
        /// MMR relevance vs. diversity trade-off (`1.0` = pure relevance, `0.0` = pure diversity).
        var mmrLambda: Double = 0.72
        var perFranchise: Int = TopPicks.perFranchise
        var stretchEvery: Int = TopPicks.stretchEvery
        var stretchRating: Double = TopPicks.stretchRating
        var collaborativeBaseBoost: Double = 1.25
        var collaborativeLovedBoost: Double = 1.85
        var collaborativeMultiSeedBonus: Double = 0.35
        var collaborativeMaxBoost: Double = 2.6
        var decadeMaxBonus: Double = 0.35
        var languageMaxBonus: Double = 0.40
        var runtimeMaxBonus: Double = 0.25
        /// Personalized (or default prior) feature weights from `TasteWeightLearner`.
        var weights: LearnedWeights = .defaultPrior

        init(
            mmrLambda: Double = 0.72,
            perFranchise: Int = TopPicks.perFranchise,
            stretchEvery: Int = TopPicks.stretchEvery,
            stretchRating: Double = TopPicks.stretchRating,
            weights: LearnedWeights = .defaultPrior
        ) {
            self.mmrLambda = mmrLambda
            self.perFranchise = perFranchise
            self.stretchEvery = stretchEvery
            self.stretchRating = stretchRating
            self.weights = weights
        }
    }

    struct ScoreBreakdown: Equatable, Sendable {
        let collaborative: Double
        let genreTaste: Double
        let traitScore: Double
        let eraBonus: Double
        let languageBonus: Double
        let runtimeBonus: Double
        let quality: Double
        let freshness: Double
        let jitter: Double
        let bestGenre: Int?
        let matchedPerson: LearntTrait?
        let bestCollaborativeSeedName: String?
        let bestCollaborativeSeedLoved: Bool

        var total: Double {
            collaborative + genreTaste + traitScore + eraBonus + languageBonus + runtimeBonus + quality + freshness + jitter
        }

        /// Whether this candidate has a positive taste or collaborative signal.
        var hasPositiveMatch: Bool {
            collaborative > 0 || genreTaste > 0 || traitScore > 0
        }
    }

    /// Scores one candidate against `profile` and candidate-pool `idf`.
    static func score(
        _ item: CandidateItem,
        profile: TasteProfile,
        idf: TFIDFWeights,
        now: Date,
        seed: UInt64? = nil,
        config: Config = Config()
    ) -> ScoreBreakdown {
        let title = item.title
        let traits = item.traits

        // 1. Collaborative boost
        var collabHits: [(name: String, weight: Double, loved: Bool)] = []
        for ch in item.channels {
            if case let .collaborative(_, seedName, seedWeight, loved) = ch {
                collabHits.append((seedName, seedWeight, loved))
            }
        }
        collabHits.sort { a, b in
            if a.loved != b.loved { return a.loved }
            return (a.weight, a.name) > (b.weight, b.name)
        }
        let bestCollab = collabHits.first
        let collaborative: Double
        if let best = bestCollab {
            let base = best.loved ? config.collaborativeLovedBoost : config.collaborativeBaseBoost
            let strengthScale = min(1.2, max(0.6, best.weight / 2.0))
            let extra = Double(max(0, collabHits.count - 1)) * config.collaborativeMultiSeedBonus
            collaborative = min(config.collaborativeMaxBoost, base * strengthScale + extra)
        } else {
            collaborative = 0
        }

        // 2. TF-IDF weighted genre taste (compressed with signed log1p so all features share compatible scales)
        let gs = Array(Set(title.genreIDs.isEmpty ? (traits?.genres ?? []) : title.genreIDs))
        let rawGenreSum: Double = gs.isEmpty ? 0 : gs.reduce(0.0) { acc, g in
            acc + (profile.genres[g] ?? 0) * idf.genreWeight(g)
        } / Double(gs.count).squareRoot()
        let compressedGenre = Self.signedLog1p(rawGenreSum)
        let genreTaste = compressedGenre * config.weights.genre

        let bestGenre = gs
            .filter { (profile.genres[$0] ?? 0) > 0 }
            .max { a, b in
                let wa = (profile.genres[a] ?? 0) * idf.genreWeight(a)
                let wb = (profile.genres[b] ?? 0) * idf.genreWeight(b)
                return (wa, -a) < (wb, -b)
            }

        // 3. People & TF-IDF weighted keywords trait score
        let rawTraitScore: Double
        var matchedPerson: LearntTrait?
        if let traits {
            let peopleSum = traits.people.reduce(0.0) { $0 + min(1.5, max(0, profile.people[$1.id]?.weight ?? 0)) }
            let keywordSum = traits.keywords.reduce(0.0) {
                $0 + min(1.5, max(0, (profile.keywords[$1.id]?.weight ?? 0) * idf.keywordWeight($1.id)))
            }
            rawTraitScore = min(3.0, peopleSum) + min(3.0, keywordSum) * 0.5
            matchedPerson = traits.people
                .compactMap { profile.people[$0.id] }
                .filter { $0.weight > 0 && $0.titles >= TasteProfile.minimumTitles }
                .max { a, b in
                    if a.isMaker != b.isMaker { return !a.isMaker }
                    return (a.weight, a.titles, -a.id) < (b.weight, b.titles, -b.id)
                }
        } else {
            rawTraitScore = 0
        }
        let traitScore = rawTraitScore * config.weights.traits

        // 4. Era / Decade affinity
        let eraBonus = Self.eraBonus(releaseDate: title.releaseDate ?? traits?.releaseDate, profile: profile, maxBonus: config.decadeMaxBonus) * config.weights.context

        // 5. Original language affinity
        let lang = title.originalLanguage ?? traits?.originalLanguage
        let languageBonus = Self.languageBonus(language: lang, profile: profile, maxBonus: config.languageMaxBonus) * config.weights.context

        // 6. Movie runtime sweet-spot
        let runtimeBonus: Double
        if title.kind == .movie, let mins = traits?.runtimeMinutes, let pref = profile.runtimePreference {
            let match = pref.affinity(for: mins)
            runtimeBonus = (match >= 0.2 ? match * config.runtimeMaxBonus : -0.1 * (1.0 - match)) * config.weights.context
        } else {
            runtimeBonus = 0
        }

        // 7. Bayesian quality bar + freshness + daily jitter
        let quality = config.weights.quality * ((QualityBar.weighted(title) ?? 6.0) - 6.0)
        var isNew = false
        if let d = title.releaseDate { isNew = d <= now && now.timeIntervalSince(d) <= 30 * 86_400 }
        let freshness = isNew ? config.weights.freshness : 0
        let jitter = seed.map { DailySeed.unit($0, title.key) * TopPicks.dailyJitter } ?? 0

        return ScoreBreakdown(
            collaborative: collaborative,
            genreTaste: genreTaste,
            traitScore: traitScore,
            eraBonus: eraBonus,
            languageBonus: languageBonus,
            runtimeBonus: runtimeBonus,
            quality: quality,
            freshness: freshness,
            jitter: jitter,
            bestGenre: bestGenre,
            matchedPerson: matchedPerson,
            bestCollaborativeSeedName: bestCollab?.name,
            bestCollaborativeSeedLoved: bestCollab?.loved ?? false
        )
    }

    private static func eraBonus(releaseDate: Date?, profile: TasteProfile, maxBonus: Double) -> Double {
        guard let date = releaseDate, !profile.decades.isEmpty else { return 0 }
        let totalPos = profile.decades.values.filter { $0 > 0 }.reduce(0, +)
        guard totalPos > 0 else { return 0 }
        let dec = TFIDFWeights.decade(of: date)
        let exact = profile.decades[dec] ?? 0
        let neighbor = 0.25 * ((profile.decades[dec - 10] ?? 0) + (profile.decades[dec + 10] ?? 0))
        let ratio = (exact + neighbor) / totalPos
        return min(maxBonus, max(-maxBonus * 0.5, ratio * maxBonus))
    }

    private static func languageBonus(language: String?, profile: TasteProfile, maxBonus: Double) -> Double {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, !profile.languages.isEmpty else { return 0 }
        let totalPos = profile.languages.values.filter { $0 > 0 }.reduce(0, +)
        guard totalPos > 0 else { return 0 }
        let weight = profile.languages[raw] ?? 0
        let ratio = weight / totalPos
        return min(maxBonus, max(-maxBonus * 0.5, ratio * maxBonus))
    }

    /// Plain-English explanation for why a candidate was picked.
    static func explain(
        _ item: CandidateItem,
        breakdown: ScoreBreakdown,
        genreNames: [Int: String]
    ) -> String {
        if let seedName = breakdown.bestCollaborativeSeedName, breakdown.collaborative > 0 {
            return breakdown.bestCollaborativeSeedLoved
                ? "Because you loved \(seedName)"
                : "Because you watched \(seedName)"
        }
        if let person = breakdown.matchedPerson {
            return person.isMaker ? "From \(person.name)" : "With \(person.name)"
        }
        if QualityBar.isHiddenGem(item.title) {
            return "Hidden gem · \(String(format: "%.1f", item.title.voteAverage ?? 0))"
        }
        if let genre = breakdown.bestGenre {
            return TopPicks.reason(genre: genre, names: genreNames)
        }
        return "Picked for you"
    }

    /// Smooth monotonic compression `sign(x) * log(1 + |x|)` keeping genre scores on the same scale as traits & quality.
    static func signedLog1p(_ x: Double) -> Double {
        guard x.isFinite else { return 0 }
        return x >= 0 ? log1p(x) : -log1p(-x)
    }

    /// Cosine similarity in `0...1` between two candidates' genre, people, keyword, and era feature vectors.
    static func cosineSimilarity(_ a: CandidateItem, _ b: CandidateItem, idf: TFIDFWeights) -> Double {
        let va = precomputedVector(for: a, idf: idf)
        let vb = precomputedVector(for: b, idf: idf)
        return cosineSimilarity(va, vb)
    }

    private enum FeatureKey: Hashable, Sendable {
        case genre(Int)
        case person(Int)
        case keyword(Int)
        case decade(Int)
    }

    private struct PrecomputedVector: Sendable {
        let features: [FeatureKey: Double]
        let norm: Double
    }

    private static func precomputedVector(for item: CandidateItem, idf: TFIDFWeights) -> PrecomputedVector {
        var vec: [FeatureKey: Double] = [:]
        let gs = item.title.genreIDs.isEmpty ? (item.traits?.genres ?? []) : item.title.genreIDs
        for g in Set(gs) {
            vec[.genre(g)] = idf.genreWeight(g)
        }
        if let traits = item.traits {
            for p in Set(traits.people.map(\.id)) {
                vec[.person(p)] = 1.2
            }
            for k in Set(traits.keywords.map(\.id)) {
                vec[.keyword(k)] = 0.6 * idf.keywordWeight(k)
            }
        }
        if let date = item.title.releaseDate ?? item.traits?.releaseDate {
            vec[.decade(TFIDFWeights.decade(of: date))] = 0.25
        }
        let norm = vec.values.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        return PrecomputedVector(features: vec, norm: norm)
    }

    private static func cosineSimilarity(_ a: PrecomputedVector, _ b: PrecomputedVector) -> Double {
        guard a.norm > 0, b.norm > 0 else { return 0 }
        let (smaller, larger) = a.features.count <= b.features.count ? (a.features, b.features) : (b.features, a.features)
        var dot = 0.0
        for (k, w) in smaller {
            if let wb = larger[k] { dot += w * wb }
        }
        guard dot > 0 else { return 0 }
        return min(1.0, dot / (a.norm * b.norm))
    }

    /// Ranks `pool` using blended scoring, MMR diversity re-ranking, franchise capping, and 1-in-8 stretch picks.
    static func rank(
        pool: CandidatePool,
        profile: TasteProfile,
        excluded: Set<MediaKey>,
        genreNames: [Int: String],
        now: Date,
        limit: Int = 20,
        minimumRating: Double? = nil,
        seed: UInt64? = nil,
        config: Config = Config()
    ) -> [ScoredPick] {
        let eligible = pool.allCandidates.filter { !excluded.contains($0.title.key) && QualityBar.passes($0.title, minimum: minimumRating) }
        guard !eligible.isEmpty, limit > 0 else { return [] }

        let traitsMap = Dictionary(eligible.compactMap { item in item.traits.map { (item.title.key, $0) } }, uniquingKeysWith: { a, _ in a })
        let idf = TFIDFWeights.compute(candidates: eligible.map(\.title), traits: traitsMap)

        struct ScoredCandidate {
            let item: CandidateItem
            let breakdown: ScoreBreakdown
            let relevance: Double
            let vector: PrecomputedVector
        }

        var scored: [ScoredCandidate] = []
        var stretches: [(CandidateItem, Double, PrecomputedVector)] = []

        for item in eligible {
            let b = score(item, profile: profile, idf: idf, now: now, seed: seed, config: config)
            let candidateGenres = item.title.genreIDs.isEmpty ? (item.traits?.genres ?? []) : item.title.genreIDs
            if b.hasPositiveMatch {
                scored.append(ScoredCandidate(
                    item: item,
                    breakdown: b,
                    relevance: b.total,
                    vector: precomputedVector(for: item, idf: idf)
                ))
            } else if b.genreTaste == 0,
                      !candidateGenres.contains(where: { (profile.genres[$0] ?? 0) < 0 }),
                      let q = QualityBar.weighted(item.title), q >= config.stretchRating {
                stretches.append((item, q + b.jitter, precomputedVector(for: item, idf: idf)))
            }
        }

        guard !scored.isEmpty else { return [] }

        // Sort descending by relevance (tie-break by title name for determinism).
        scored.sort { ($0.relevance, $1.item.title.name) > ($1.relevance, $0.item.title.name) }
        stretches.sort { ($0.1, $1.0.title.name) > ($1.1, $0.0.title.name) }

        let minRel = scored.last!.relevance
        let maxRel = scored.first!.relevance
        // Floor the span at 1.5 so near-tied pools aren't artificially stretched to [0, 1].
        let relSpan = max(maxRel - minRel, 1.5)
        let lambda = min(max(config.mmrLambda, 0.0), 1.0)

        var remaining = scored
        var selectedVectors: [PrecomputedVector] = []
        var perFranchise: [String: Int] = [:]
        var out: [ScoredPick] = []
        var stretchIterator = stretches.makeIterator()
        let initialScoredCount = scored.count

        func takeFranchise(_ title: Title) -> Bool {
            let f = TopPicks.franchise(title.name)
            guard perFranchise[f, default: 0] < config.perFranchise else { return false }
            perFranchise[f, default: 0] += 1
            return true
        }

        while out.count < limit && !remaining.isEmpty {
            // Every eighth pick is a stretch pick when there are enough regular picks.
            if config.stretchEvery > 0, out.count % config.stretchEvery == config.stretchEvery - 1,
               initialScoredCount >= config.stretchEvery {
                var placedStretch = false
                while let (st, sq, sv) = stretchIterator.next() {
                    guard takeFranchise(st.title) else { continue }
                    out.append(ScoredPick(title: st.title, score: sq, reason: TopPicks.stretchReason))
                    selectedVectors.append(sv)
                    placedStretch = true
                    break
                }
                if placedStretch, out.count >= limit { break }
            }

            // Pick the remaining candidate with the highest MMR objective that passes the franchise cap.
            var bestIndex: Int?
            var bestMMR = -Double.infinity

            for (idx, cand) in remaining.enumerated() {
                let f = TopPicks.franchise(cand.item.title.name)
                if perFranchise[f, default: 0] >= config.perFranchise { continue }

                let normRel = maxRel == minRel ? 1.0 : (cand.relevance - minRel) / relSpan
                let maxSim: Double
                if selectedVectors.isEmpty || lambda >= 1.0 {
                    maxSim = 0
                } else {
                    var highest = 0.0
                    for prev in selectedVectors {
                        let sim = cosineSimilarity(cand.vector, prev)
                        if sim > highest { highest = sim }
                    }
                    maxSim = highest
                }

                let mmr = lambda * normRel - (1.0 - lambda) * maxSim
                if bestIndex == nil || mmr > bestMMR + 1e-12
                    || (abs(mmr - bestMMR) <= 1e-12 && cand.relevance > remaining[bestIndex!].relevance) {
                    bestMMR = mmr
                    bestIndex = idx
                }
            }

            guard let chosenIndex = bestIndex else { break }
            let chosen = remaining.remove(at: chosenIndex)
            guard takeFranchise(chosen.item.title) else { continue }
            let reason = explain(chosen.item, breakdown: chosen.breakdown, genreNames: genreNames)
            out.append(ScoredPick(title: chosen.item.title, score: chosen.relevance, reason: reason))
            selectedVectors.append(chosen.vector)
        }

        return out
    }
}

// MARK: - Stage 4b: On-Device Weight Learner (Bayesian L2 Ridge)

/// Personalized feature weights for Stage 4 scoring.
/// Defaults to the hand-tuned prior `defaultPrior`, and stays clamped to safe non-negative bounds.
struct LearnedWeights: Equatable, Codable, Sendable {
    var genre: Double
    var traits: Double
    var context: Double
    var quality: Double
    var freshness: Double

    /// Hand-tuned default prior `w0`.
    static let defaultPrior = LearnedWeights(
        genre: 1.0,
        traits: 1.0,
        context: 1.0,
        quality: TopPicks.ratingWeight,
        freshness: TopPicks.newBonus
    )

    /// Safe multiplicative clamp bounds around `w0`: `[0.1 * w0, 2.5 * w0]`.
    static let minScale: Double = 0.1
    static let maxScale: Double = 2.5

    var asArray: [Double] { [genre, traits, context, quality, freshness] }

    init(genre: Double, traits: Double, context: Double, quality: Double, freshness: Double) {
        self.genre = genre
        self.traits = traits
        self.context = context
        self.quality = quality
        self.freshness = freshness
    }

    init(array: [Double]) {
        let p = Self.defaultPrior.asArray
        let v: (Int) -> Double = { idx in
            guard idx < array.count, array[idx].isFinite else { return p[idx] }
            return array[idx]
        }
        self.init(genre: v(0), traits: v(1), context: v(2), quality: v(3), freshness: v(4))
    }

    /// Clamps every weight to `[minScale * prior, maxScale * prior]` (strictly positive & bounded).
    func clamped(around prior: LearnedWeights = .defaultPrior) -> LearnedWeights {
        func bound(_ value: Double, base: Double) -> Double {
            let safeBase = max(base, 1e-6)
            let lo = safeBase * Self.minScale
            let hi = safeBase * Self.maxScale
            guard value.isFinite else { return safeBase }
            return min(max(value, lo), hi)
        }
        return LearnedWeights(
            genre: bound(genre, base: prior.genre),
            traits: bound(traits, base: prior.traits),
            context: bound(context, base: prior.context),
            quality: bound(quality, base: prior.quality),
            freshness: bound(freshness, base: prior.freshness)
        )
    }
}

/// Lightweight, 100% local Bayesian L2-regularized ridge learner for Stage 4 scoring weights.
///
/// Solves (with unregularized intercept `b`, eliminated via weighted-mean centering):
///   `min_{w, b}  sum_i alpha_i (x_i^T w + b - y_i)^2 + sum_j (lambda / w0_j^2) (w_j - w0_j)^2`
/// in closed form via 5×5 Cholesky decomposition (<0.05 ms, zero dependencies).
///
/// - Cold-start: returns `w0` unchanged when fewer than `minimumExamples` (10) valid labeled outcomes exist.
/// - Uniform-target guard: returns `w0` unchanged when weighted `Var(y) < minimumTargetVariance` (0.15)
///   so an all-positive user who rarely thumbs down never crushes their genre weight.
/// - Zero target leakage in O(N + M): builds full profile + runtime sufficient statistics once,
///   then subtracts title `i`'s exact contribution in O(1) per example (using consistent undecayed
///   weights across examples to avoid temporal decay skew).
/// - Safety: learned weights are clamped to `[0.1 * w0, 2.5 * w0]`.
enum TasteWeightLearner {
    static let minimumExamples: Int = 10
    static let maxExamples: Int = 80
    static let defaultLambda: Double = 12.0
    static let minimumTargetVariance: Double = 0.15
    static let exampleRecencyHalfLife: TimeInterval = 180 * 86_400

    struct Example: Equatable, Sendable {
        let key: MediaKey
        /// `[genreTaste, traitScore, contextScore, qualityDelta, isFresh]`
        let features: [Double]
        /// Observed user outcome weight (e.g. +3.0 loved, +2.0 finished, -0.5 abandoned, -2.0 disliked).
        let target: Double
        /// Sample weight in `(0, 1]`.
        let sampleWeight: Double
    }

    /// Builds leak-free training examples in O(N + M) using full sufficient statistics minus each title `i`.
    static func buildExamples(
        signals: [TasteSignals.Signal],
        titles: [MediaKey: Title],
        traits: [MediaKey: TitleTraits],
        now: Date,
        maxExamples: Int = maxExamples
    ) -> [Example] {
        // Watchlist-only saves are intent, not observed preference outcomes.
        let labeled = signals
            .filter { $0.kind != .watchlist && (traits[$0.key] != nil || titles[$0.key] != nil) }
            .prefix(maxExamples)
        guard !labeled.isEmpty else { return [] }

        // 1. Build full profile + runtime sufficient statistics ONCE in O(M) using consistent
        // undecayed weights (avoids temporal decay mismatch between older & newer examples).
        var fullGenres: [Int: Double] = [:]
        var fullPeople: [Int: LearntTrait] = [:]
        var fullKeywords: [Int: LearntTrait] = [:]
        var fullDecades: [Int: Double] = [:]
        var fullLanguages: [String: Double] = [:]
        var runtimeCount = 0
        var runtimeSumW = 0.0
        var runtimeSumWM = 0.0
        var runtimeSumWM2 = 0.0

        for sig in signals {
            guard let t = traits[sig.key] else { continue }
            let v = sig.weight
            guard v != 0, v.isFinite else { continue }

            for g in Set(t.genres) { fullGenres[g, default: 0] += v }
            if sig.kind == .notInterested { continue }

            for p in Set(t.people.map(\.id)) {
                let name = t.people.first { $0.id == p }?.name ?? ""
                let maker = t.people.contains { $0.id == p && ($0.role == "Director" || $0.role == "Creator") }
                var trait = fullPeople[p] ?? LearntTrait(id: p, name: name, weight: 0, titles: 0, isMaker: maker)
                trait.weight += v
                if v > 0 { trait.titles += 1 }
                fullPeople[p] = trait
            }
            for k in Set(t.keywords.map(\.id)) {
                let name = t.keywords.first { $0.id == k }?.name ?? ""
                var trait = fullKeywords[k] ?? LearntTrait(id: k, name: name, weight: 0, titles: 0)
                trait.weight += v
                if v > 0 { trait.titles += 1 }
                fullKeywords[k] = trait
            }
            if let date = t.releaseDate {
                fullDecades[TFIDFWeights.decade(of: date), default: 0] += v
            }
            if let lang = t.originalLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lang.isEmpty {
                fullLanguages[lang, default: 0] += v
            }
            if sig.key.isMovie, let mins = t.runtimeMinutes, mins > 0, v > 0 {
                let m = Double(mins)
                runtimeCount += 1
                runtimeSumW += v
                runtimeSumWM += v * m
                runtimeSumWM2 += v * m * m
            }
        }

        // Unsupervised IDF over the observed title pool (depends only on genre/keyword corpus, never targets).
        let corpusTitles: [Title] = labeled.compactMap { sig in
            if let t = titles[sig.key] { return t }
            if let tr = traits[sig.key] {
                return Title(
                    key: sig.key,
                    kind: sig.key.isSeries ? .series : .movie,
                    name: sig.key.rawValue,
                    releaseDate: tr.releaseDate,
                    genreIDs: tr.genres,
                    originalLanguage: tr.originalLanguage
                )
            }
            return nil
        }
        let idf = TFIDFWeights.compute(candidates: corpusTitles, traits: traits)
        let unitConfig = RecommendationRanker.Config(
            weights: LearnedWeights(genre: 1.0, traits: 1.0, context: 1.0, quality: 1.0, freshness: 1.0)
        )

        var examples: [Example] = []
        examples.reserveCapacity(labeled.count)

        // 2. For each labeled example, form its exact leave-one-out profile in O(|traits(sig)|).
        for sig in labeled {
            let title = titles[sig.key] ?? Title(
                key: sig.key,
                kind: sig.key.isSeries ? .series : .movie,
                name: sig.key.rawValue,
                releaseDate: traits[sig.key]?.releaseDate,
                genreIDs: traits[sig.key]?.genres ?? [],
                originalLanguage: traits[sig.key]?.originalLanguage
            )
            let sigTraits = traits[sig.key]
            let v = sig.weight.isFinite ? sig.weight : 0.0
            let contributedToTraits = sigTraits != nil && v != 0 && sig.kind != .notInterested

            var looProfile = TasteProfile()
            // Only populate the genres, people, and keywords touched by `sig` (with `sig` subtracted).
            let gs = Set(title.genreIDs.isEmpty ? (sigTraits?.genres ?? []) : title.genreIDs)
            let sigGenreSet = Set(sigTraits?.genres ?? [])
            for g in gs {
                let sub = (sigGenreSet.contains(g) && v != 0) ? v : 0
                let rem = (fullGenres[g] ?? 0) - sub
                if abs(rem) > 1e-12 { looProfile.genres[g] = rem }
            }

            if let sigTraits {
                for p in Set(sigTraits.people.map(\.id)) {
                    if var trait = fullPeople[p] {
                        if contributedToTraits {
                            trait.weight -= v
                            if v > 0 { trait.titles = max(0, trait.titles - 1) }
                        }
                        if trait.titles > 0 || abs(trait.weight) > 1e-12 {
                            looProfile.people[p] = trait
                        }
                    }
                }
                for k in Set(sigTraits.keywords.map(\.id)) {
                    if var trait = fullKeywords[k] {
                        if contributedToTraits {
                            trait.weight -= v
                            if v > 0 { trait.titles = max(0, trait.titles - 1) }
                        }
                        if trait.titles > 0 || abs(trait.weight) > 1e-12 {
                            looProfile.keywords[k] = trait
                        }
                    }
                }
            }

            // Decades & languages are tiny maps (<= 15 entries); subtract `sig`'s own bucket in O(1).
            var looDecades = fullDecades
            if contributedToTraits, let date = sigTraits?.releaseDate {
                let dec = TFIDFWeights.decade(of: date)
                let rem = (looDecades[dec] ?? 0) - v
                looDecades[dec] = abs(rem) > 1e-12 ? rem : nil
            }
            looProfile.decades = looDecades

            var looLanguages = fullLanguages
            if contributedToTraits,
               let lang = sigTraits?.originalLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !lang.isEmpty {
                let rem = (looLanguages[lang] ?? 0) - v
                looLanguages[lang] = abs(rem) > 1e-12 ? rem : nil
            }
            looProfile.languages = looLanguages

            // Exact O(1) LOO runtime sufficient statistics.
            var rCount = runtimeCount
            var rSumW = runtimeSumW
            var rSumWM = runtimeSumWM
            var rSumWM2 = runtimeSumWM2
            if contributedToTraits, sig.key.isMovie, let mins = sigTraits?.runtimeMinutes, mins > 0, v > 0 {
                let m = Double(mins)
                rCount -= 1
                rSumW -= v
                rSumWM -= v * m
                rSumWM2 -= v * m * m
            }
            if rCount >= 2, rSumW > 1e-9 {
                let mean = rSumWM / rSumW
                let variance = max(0.0, (rSumWM2 / rSumW) - mean * mean)
                looProfile.runtimePreference = RuntimePreference(
                    meanMinutes: mean,
                    stdDevMinutes: max(20.0, variance.squareRoot()),
                    sampleCount: rCount
                )
            }

            let item = CandidateItem(title: title, traits: sigTraits, channels: [])
            let evalDate = sig.date ?? now
            let b = RecommendationRanker.score(item, profile: looProfile, idf: idf, now: evalDate, seed: nil, config: unitConfig)

            let rawFeatures = [
                b.genreTaste,
                b.traitScore,
                b.eraBonus + b.languageBonus + b.runtimeBonus,
                b.quality,
                b.freshness,
            ].map { $0.isFinite ? $0 : 0.0 }

            let alpha: Double = if let d = sig.date {
                max(0.25, pow(0.5, max(0, now.timeIntervalSince(d)) / exampleRecencyHalfLife))
            } else {
                0.5
            }
            examples.append(Example(key: sig.key, features: rawFeatures, target: v, sampleWeight: alpha))
        }

        return examples
    }

    /// Fits Bayesian L2-regularized weights anchored at `prior` (`w0`) with an unregularized intercept
    /// (weighted-mean-centered) and relative prior regularization `lambda / w0_j^2`.
    /// Returns `prior` unchanged if fewer than `minimumExamples` valid examples exist or weighted `Var(y) < 0.15`.
    static func fit(
        examples: [Example],
        prior: LearnedWeights = .defaultPrior,
        lambda: Double = defaultLambda
    ) -> LearnedWeights {
        let w0 = prior.asArray
        let d = w0.count
        guard lambda > 0, lambda.isFinite else { return prior }

        // Edge case 7: count only valid (finite, positive-weight) examples toward minimumExamples.
        let valid = examples.filter { ex in
            ex.features.count == d
                && ex.sampleWeight > 0 && ex.sampleWeight.isFinite
                && ex.target.isFinite
                && ex.features.allSatisfy(\.isFinite)
        }
        guard valid.count >= minimumExamples else { return prior }

        // Compute weighted means for exact unregularized intercept elimination.
        let totalAlpha = valid.reduce(0.0) { $0 + $1.sampleWeight }
        guard totalAlpha > 1e-12 else { return prior }

        var meanX = Array(repeating: 0.0, count: d)
        var meanY = 0.0
        for ex in valid {
            let a = ex.sampleWeight
            meanY += a * ex.target
            for j in 0..<d { meanX[j] += a * ex.features[j] }
        }
        meanY /= totalAlpha
        for j in 0..<d { meanX[j] /= totalAlpha }

        // Target variance guard: uniform all-positive users stay cleanly at prior `w0`.
        let weightedVarY = valid.reduce(0.0) { acc, ex in
            let dy = ex.target - meanY
            return acc + ex.sampleWeight * dy * dy
        } / totalAlpha
        guard weightedVarY >= minimumTargetVariance else { return prior }

        // Relative prior regularization: (X_c^T A X_c + diag(lambda / w0_j^2)) delta = X_c^T A (y_c - X_c w0)
        var m = Array(repeating: Array(repeating: 0.0, count: d), count: d)
        var rhs = Array(repeating: 0.0, count: d)
        for j in 0..<d {
            let w0j = max(abs(w0[j]), 1e-3)
            m[j][j] = lambda / (w0j * w0j)
        }

        for ex in valid {
            let a = ex.sampleWeight
            var xc = Array(repeating: 0.0, count: d)
            var priorPred = 0.0
            for j in 0..<d {
                let v = ex.features[j] - meanX[j]
                xc[j] = v
                priorPred += v * w0[j]
            }
            let residual = (ex.target - meanY) - priorPred

            for i in 0..<d {
                let ax = a * xc[i]
                rhs[i] += ax * residual
                for j in i..<d {
                    m[i][j] += ax * xc[j]
                }
            }
        }
        for i in 0..<d {
            for j in 0..<i { m[i][j] = m[j][i] }
        }

        guard let delta = solveSPD(m, rhs: rhs) else { return prior }
        let raw = zip(w0, delta).map(+)
        return LearnedWeights(array: raw).clamped(around: prior)
    }

    /// End-to-end convenience: extracts leave-one-out examples and fits bounded Bayesian ridge weights.
    static func learn(
        signals: [TasteSignals.Signal],
        titles: [MediaKey: Title],
        traits: [MediaKey: TitleTraits],
        now: Date,
        prior: LearnedWeights = .defaultPrior,
        lambda: Double = defaultLambda
    ) -> LearnedWeights {
        let examples = buildExamples(signals: signals, titles: titles, traits: traits, now: now)
        return fit(examples: examples, prior: prior, lambda: lambda)
    }

    /// Exact Cholesky solver for a symmetric positive-definite linear system `A x = rhs`.
    private static func solveSPD(_ matrix: [[Double]], rhs: [Double]) -> [Double]? {
        let d = rhs.count
        guard d > 0, matrix.count == d, matrix.allSatisfy({ $0.count == d }) else { return nil }
        var l = Array(repeating: Array(repeating: 0.0, count: d), count: d)

        for i in 0..<d {
            for j in 0...i {
                var sum = matrix[i][j]
                for k in 0..<j { sum -= l[i][k] * l[j][k] }
                if i == j {
                    guard sum > 1e-12, sum.isFinite else { return nil }
                    l[i][j] = sum.squareRoot()
                } else {
                    l[i][j] = sum / l[j][j]
                }
            }
        }

        // Forward substitution: L z = rhs
        var z = Array(repeating: 0.0, count: d)
        for i in 0..<d {
            var sum = rhs[i]
            for k in 0..<i { sum -= l[i][k] * z[k] }
            let val = sum / l[i][i]
            guard val.isFinite else { return nil }
            z[i] = val
        }

        // Back substitution: L^T x = z
        var x = Array(repeating: 0.0, count: d)
        for i in stride(from: d - 1, through: 0, by: -1) {
            var sum = z[i]
            for k in (i + 1)..<d { sum -= l[k][i] * x[k] }
            let val = sum / l[i][i]
            guard val.isFinite else { return nil }
            x[i] = val
        }

        return x
    }
}
