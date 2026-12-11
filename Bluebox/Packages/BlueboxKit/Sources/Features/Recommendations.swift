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
/// first three actors and keywords.
struct TitleTraits: Hashable, Sendable {
    var genres: [Int]
    var people: [CreditPerson]
    var keywords: [Keyword]

    init(genres: [Int], people: [CreditPerson] = [], keywords: [Keyword] = []) {
        self.genres = genres; self.people = people; self.keywords = keywords
    }

    /// Directors (and a show's creators) and the top three billed actors.
    init(_ detail: TitleDetail) {
        let makers = detail.crew.filter { $0.role == "Director" || $0.role == "Creator" }
        var seen = Set<Int>()
        let people = (makers + detail.cast.prefix(3)).filter { seen.insert($0.id).inserted }
        self.init(genres: detail.title.genreIDs, people: people, keywords: Array((detail.keywords ?? []).prefix(12)))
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

    var isEmpty: Bool { genres.values.allSatisfy { $0 <= 0 } }

    /// Genres you like, strongest first.
    var topGenres: [Int] {
        genres.filter { $0.value > 0 }.sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }.map(\.key)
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
        }
        for w in watched {
            seen.insert(w.key)
            add(w.key, weight: weight(base: w.base, rating: ratings[w.key]?.rating), date: w.lastWatched)
        }
        for (key, r) in ratings where !seen.contains(key) && (key.isMovie || key.isSeries) {
            add(key, weight: weight(base: 0, rating: r.rating), date: r.date)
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
