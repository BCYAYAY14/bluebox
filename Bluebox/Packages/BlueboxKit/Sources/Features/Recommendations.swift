import Domain
import Foundation

// Smarter picks (design/mockups-explore-2026-12-11.html, "How picks are worked
// out"): a rating weighed by how many voted, taste learnt from directors,
// actors and keywords as well as genres, a daily reshuffle of near-ties, a
// few stretch picks, and no title or theme repeated down a page. All pure,
// all on the device (tested in HomePersonalizationTests).

// MARK: - Quality bar

enum QualityBar {
    /// What an unknown title is assumed to be worth…
    static let prior = 6.5
    /// …and how many votes that assumption counts as.
    static let priorVotes = 500.0

    /// TMDB's average pulled towards 6.5 by 500 votes' weight: a 9.0 from 40
    /// votes is about 6.7, an 8.1 from 12,000 stays about 8.0. Without a vote
    /// count (Cinemeta, older saved titles) the average is taken as it is.
    static func weighted(_ t: Title) -> Double? {
        guard let average = t.voteAverage else { return nil }
        guard let votes = t.voteCount else { return average }
        let n = Double(max(0, votes))
        return (average * n + prior * priorVotes) / (n + priorVotes)
    }

    /// Settings › Features › Minimum Rating for Picks: nil or 0 is Any.
    /// A title without a rating doesn't pass a minimum.
    static func passes(_ t: Title, minimum: Double?) -> Bool {
        guard let minimum, minimum > 0 else { return true }
        return (weighted(t) ?? 0) >= minimum
    }

    static let gemRating = 7.3
    static let gemMaxVotes = 2000
    static let gemMinVotes = 100

    /// Well liked by the few who've seen it: 7.3+ after weighting, 100–2,000 votes.
    static func isHiddenGem(_ t: Title) -> Bool {
        guard let votes = t.voteCount, (gemMinVotes..<gemMaxVotes).contains(votes) else { return false }
        return (weighted(t) ?? 0) >= gemRating
    }
}

// MARK: - Taste beyond genres

/// What taste reads from a title page you've opened: its genres, director,
/// first three actors, keywords, release date, original language, and runtime.
struct TitleTraits: Hashable, Sendable {
    var genres: [Int]
    var people: [CreditPerson]
    var keywords: [Keyword]
    var releaseDate: Date?
    var originalLanguage: String?
    var runtimeMinutes: Int?

    init(
        genres: [Int],
        people: [CreditPerson] = [],
        keywords: [Keyword] = [],
        releaseDate: Date? = nil,
        originalLanguage: String? = nil,
        runtimeMinutes: Int? = nil
    ) {
        self.genres = genres
        self.people = people
        self.keywords = keywords
        self.releaseDate = releaseDate
        self.originalLanguage = originalLanguage
        self.runtimeMinutes = runtimeMinutes
    }

    /// Lightweight traits from a catalog `Title` (without needing a detail fetch).
    init(_ title: Title) {
        self.init(
            genres: title.genreIDs,
            releaseDate: title.releaseDate,
            originalLanguage: title.originalLanguage
        )
    }

    /// Directors (and a show's creators) and the top three billed actors.
    init(_ detail: TitleDetail) {
        let makers = detail.crew.filter { $0.role == "Director" || $0.role == "Creator" }
        var seen = Set<Int>()
        let people = (makers + detail.cast.prefix(3)).filter { seen.insert($0.id).inserted }
        self.init(
            genres: detail.title.genreIDs,
            people: people,
            keywords: Array((detail.keywords ?? []).prefix(12)),
            releaseDate: detail.title.releaseDate,
            originalLanguage: detail.originalLanguage ?? detail.title.originalLanguage,
            runtimeMinutes: detail.title.kind == .movie ? detail.runtimeMinutes : nil
        )
    }
}

/// Weighted movie runtime sweet-spot learnt from finished/liked films.
struct RuntimePreference: Equatable, Sendable {
    let meanMinutes: Double
    let stdDevMinutes: Double
    let sampleCount: Int

    /// Gaussian match in `0...1` around `meanMinutes` (stdDev floored at 20 minutes).
    func affinity(for runtimeMinutes: Int) -> Double {
        let sigma = max(20.0, stdDevMinutes)
        let z = (Double(runtimeMinutes) - meanMinutes) / sigma
        return exp(-0.5 * z * z)
    }
}

/// A learnt person or keyword: its name (for "With Florence Pugh"), how much
/// it counts, and in how many of your titles it turned up.
struct LearntTrait: Hashable, Sendable {
    let id: Int
    let name: String
    var weight: Double
    var titles: Int
    /// A director or creator rather than an actor ("From …" rather than "With …").
    var isMaker = false
}

struct TasteProfile: Equatable, Sendable {
    var genres: [Int: Double] = [:]
    var people: [Int: LearntTrait] = [:]
    var keywords: [Int: LearntTrait] = [:]
    /// Era / decade affinity keyed by decade start year (e.g. 1990, 2000, 2010, 2020).
    var decades: [Int: Double] = [:]
    /// Original language affinity keyed by lowercase ISO 639-1 code (e.g. "ko", "ja", "en").
    var languages: [String: Double] = [:]
    /// Movie runtime sweet-spot (nil until at least 2 positive movie runtimes are observed).
    var runtimePreference: RuntimePreference? = nil

    var isEmpty: Bool { genres.values.allSatisfy { $0 <= 0 } }

    /// Genres you like, strongest first.
    var topGenres: [Int] {
        genres.filter { $0.value > 0 }.sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }.map(\.key)
    }

    /// Decades you like, strongest first.
    var topDecades: [Int] {
        decades.filter { $0.value > 0 }.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map(\.key)
    }

    /// Original languages you like, strongest first.
    var topLanguages: [String] {
        languages.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    /// People and keywords count once they've turned up in two of your
    /// titles that count for you (one film's whole cast isn't a taste).
    static let minimumTitles = 2

    var topPeople: [LearntTrait] { Self.strongest(people) }
    var topKeywords: [LearntTrait] { Self.strongest(keywords) }

    private static func strongest(_ traits: [Int: LearntTrait]) -> [LearntTrait] {
        traits.values.filter { $0.weight > 0 && $0.titles >= minimumTitles }
            .sorted { ($0.weight, $0.titles, -$0.id) > ($1.weight, $1.titles, -$1.id) }
    }
}

extension TasteRules {
    /// Stopped between 25% and 60% and left for 14 days: given up on. It
    /// counts a little against its genres instead of for them.
    static let abandonedAfter: TimeInterval = 14 * 86_400
    static let abandonedBelow = 0.6
    static let abandonedBase = -0.5
    /// Not Interested counts this much against each of the title's genres.
    static let notInterestedWeight = -1.0

    /// Genres, people and keywords, each the sum over your titles of weight ×
    /// decay (`affinity`'s rule). Not Interested counts −1 against a title's
    /// genres, without decay (there's no date for it).
    static func profile(watched: [WatchedTitle], ratings: [MediaKey: RatingEntry], traits: [MediaKey: TitleTraits],
                        notInterested: Set<MediaKey> = [], now: Date) -> TasteProfile {
        var out = TasteProfile()
        out.genres = affinity(watched: watched, ratings: ratings, genres: traits.mapValues(\.genres), now: now)
        for key in notInterested {
            for g in Set(traits[key]?.genres ?? []) { out.genres[g, default: 0] += notInterestedWeight }
        }
        var seen = Set<MediaKey>()
        var runtimeSamples: [(minutes: Double, weight: Double)] = []
        func add(_ key: MediaKey, weight w: Double, date: Date) {
            guard w != 0, let t = traits[key] else { return }
            let v = w * decay(since: date, now: now)
            for p in Set(t.people.map(\.id)) {
                let name = t.people.first { $0.id == p }?.name ?? ""
                let maker = t.people.contains { $0.id == p && ($0.role == "Director" || $0.role == "Creator") }
                var trait = out.people[p] ?? LearntTrait(id: p, name: name, weight: 0, titles: 0, isMaker: maker)
                trait.weight += v
                if w > 0 { trait.titles += 1 }
                out.people[p] = trait
            }
            for k in Set(t.keywords.map(\.id)) {
                let name = t.keywords.first { $0.id == k }?.name ?? ""
                var trait = out.keywords[k] ?? LearntTrait(id: k, name: name, weight: 0, titles: 0)
                trait.weight += v
                if w > 0 { trait.titles += 1 }
                out.keywords[k] = trait
            }
            if let date = t.releaseDate {
                out.decades[TFIDFWeights.decade(of: date), default: 0] += v
            }
            if let lang = t.originalLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lang.isEmpty {
                out.languages[lang, default: 0] += v
            }
            if key.isMovie, let mins = t.runtimeMinutes, mins > 0, v > 0 {
                runtimeSamples.append((Double(mins), v))
            }
        }
        for w in watched {
            seen.insert(w.key)
            add(w.key, weight: weight(base: w.base, entry: ratings[w.key]), date: w.lastWatched)
        }
        for (key, r) in ratings where !seen.contains(key) && (key.isMovie || key.isSeries) {
            add(key, weight: weight(base: 0, entry: r), date: r.date)
        }
        if runtimeSamples.count >= 2 {
            let totalWeight = runtimeSamples.reduce(0) { $0 + $1.weight }
            if totalWeight > 0 {
                let mean = runtimeSamples.reduce(0) { $0 + $1.minutes * $1.weight } / totalWeight
                let variance = runtimeSamples.reduce(0) { $0 + pow($1.minutes - mean, 2) * $1.weight } / totalWeight
                out.runtimePreference = RuntimePreference(
                    meanMinutes: mean,
                    stdDevMinutes: max(20.0, variance.squareRoot()),
                    sampleCount: runtimeSamples.count
                )
            }
        }
        return out
    }

    /// How well a title you haven't seen fits what you've learnt about
    /// people and keywords (genres are `TopPicks.score`'s): each match capped
    /// at 1.5, so one actor can't swamp it, and the people at 3 together.
    static func traitScore(_ t: TitleTraits, profile: TasteProfile) -> Double {
        let people = t.people.reduce(0) { $0 + min(1.5, max(0, profile.people[$1.id]?.weight ?? 0)) }
        let keywords = t.keywords.reduce(0) { $0 + min(1.5, max(0, profile.keywords[$1.id]?.weight ?? 0)) }
        return min(3, people) + min(3, keywords) * 0.5
    }
}

// MARK: - Freshness

/// A number that's the same all day for one profile and different tomorrow:
/// near-ties reshuffle daily without the best picks moving.
enum DailySeed {
    static func make(profileID: String, now: Date, calendar: Calendar = .current) -> UInt64 {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        var h = HomeHistory.FNV()
        h.add(profileID); h.add("\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)")
        return h.value
    }

    /// 0..<1 for this title on this day.
    static func unit(_ seed: UInt64, _ key: MediaKey) -> Double {
        var h = HomeHistory.FNV(value: seed)
        h.add(key.rawValue)
        return Double(h.value % 10_000) / 10_000
    }

    /// Shuffles `items` deterministically for the day (Explore's row order).
    static func shuffled<T>(_ items: [T], seed: UInt64, id: (T) -> String) -> [T] {
        items.map { item -> (T, UInt64) in
            var h = HomeHistory.FNV(value: seed)
            h.add(id(item))
            return (item, h.value)
        }
        .sorted { $0.1 < $1.1 }.map(\.0)
    }
}

// MARK: - Variety down a page

enum RowVariety {
    /// A row needs at least this many titles left to stay.
    static let minimumTitles = 4
    /// No more than this many rows about one genre.
    static let perGenre = 2

    /// Takes titles already shown higher up out of each row (so nothing
    /// appears twice on a page), drops rows left too short, and keeps at most
    /// two rows about one genre. `shown` carries on across batches.
    static func unique<Row>(_ rows: [Row], shown: inout Set<MediaKey>, genresUsed: inout [Int: Int],
                            titles: WritableKeyPath<Row, [Title]>, genre: (Row) -> Int?) -> [Row] {
        var out: [Row] = []
        for var row in rows {
            if let g = genre(row), genresUsed[g, default: 0] >= perGenre { continue }
            row[keyPath: titles] = row[keyPath: titles].filter { !shown.contains($0.key) }
            guard row[keyPath: titles].count >= minimumTitles else { continue }
            shown.formUnion(row[keyPath: titles].map(\.key))
            if let g = genre(row) { genresUsed[g, default: 0] += 1 }
            out.append(row)
        }
        return out
    }
}
