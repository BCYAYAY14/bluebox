import Domain
import Foundation

/// Explore's and Home's moods (design/mockups-explore-2026-12-11.html,
/// question 5 C: twelve). Each is a mix of TMDB genres, keywords, length and
/// a rating floor, asked of TMDB's discover.
public enum Mood: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case cosy, laugh, mindBending, edgeOfSeat, feelGood, tearjerker, epic, darkGritty, spooky, trueStory, dateNight, shortSweet

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .cosy: "Cosy"
        case .laugh: "Laugh"
        case .mindBending: "Mind-bending"
        case .edgeOfSeat: "Edge of Seat"
        case .feelGood: "Feel-good"
        case .tearjerker: "Tearjerker"
        case .epic: "Epic"
        case .darkGritty: "Dark & Gritty"
        case .spooky: "Spooky"
        case .trueStory: "True Story"
        case .dateNight: "Date Night"
        case .shortSweet: "Short & Sweet"
        }
    }

    var systemImage: String {
        switch self {
        case .cosy: "cup.and.saucer.fill"
        case .laugh: "face.smiling.inverse"
        case .mindBending: "hurricane"
        case .edgeOfSeat: "bolt.fill"
        case .feelGood: "sun.max.fill"
        case .tearjerker: "drop.fill"
        case .epic: "mountain.2.fill"
        case .darkGritty: "moon.fill"
        case .spooky: "eye.fill"
        case .trueStory: "text.book.closed.fill"
        case .dateNight: "heart.fill"
        case .shortSweet: "timer"
        }
    }

    /// What it means, under the mood page's title.
    var summary: String {
        switch self {
        case .cosy: "Warm comedies, romances and family films, under two hours. Nothing scary."
        case .laugh: "Comedies, rated well."
        case .mindBending: "Science fiction and mysteries that play with time, memory and reality."
        case .edgeOfSeat: "Thrillers and action that don't let go."
        case .feelGood: "Comedies, family films and music, rated 7 or more."
        case .tearjerker: "Dramas about love and loss."
        case .epic: "Adventures, fantasies and histories over two hours and twenty minutes."
        case .darkGritty: "Crime and noir, rated 7 or more."
        case .spooky: "Horror, rated well."
        case .trueStory: "Based on real people and events."
        case .dateNight: "Romantic comedies."
        case .shortSweet: "Well-rated films under 95 minutes."
        }
    }

    /// The genres a mood is about, for picking ones near your taste.
    var genres: [Int] {
        guard let q = query(kind: .movie) else { return [] }
        return q.allGenres + q.anyGenres
    }

    /// The mood as a TMDB discover query. Shows use TMDB's TV genres (Sci-Fi
    /// & Fantasy, Action & Adventure) and no length (it's per episode there);
    /// nil for shows when none of its genres exist on TV (Spooky: no Horror)
    /// or it's only about length (Short & Sweet).
    func query(kind: TitleKind, sort: DiscoverQuery.Sort = .popularity) -> DiscoverQuery? {
        var q: DiscoverQuery
        switch self {
        case .cosy:
            q = DiscoverQuery(kind: kind, anyGenres: [35, 10749, 10751], withoutGenres: [27, 53, 80, 10752],
                              minRating: 6.5, maxRuntime: 120)
        case .laugh:
            q = DiscoverQuery(kind: kind, anyGenres: [35], withoutGenres: [27, 10752], minRating: 6.8)
        case .mindBending:
            q = DiscoverQuery(kind: kind, anyGenres: [878, 9648],
                              keywordNames: ["time travel", "twist ending", "parallel world", "alternate reality", "memory loss", "dream"],
                              minRating: 6.8)
        case .edgeOfSeat:
            q = DiscoverQuery(kind: kind, anyGenres: [53, 28], withoutGenres: [35, 16, 10751], minRating: 6.6)
        case .feelGood:
            q = DiscoverQuery(kind: kind, anyGenres: [35, 10751, 10402], withoutGenres: [27, 53, 80], minRating: 7)
        case .tearjerker:
            q = DiscoverQuery(kind: kind, allGenres: [18],
                              keywordNames: ["tearjerker", "grief", "terminal illness", "loss of loved one"], minRating: 6.8)
        case .epic:
            q = DiscoverQuery(kind: kind, anyGenres: [12, 14, 36, 10752], minRating: 7, minRuntime: 140)
        case .darkGritty:
            q = DiscoverQuery(kind: kind, anyGenres: [80], withoutGenres: [35, 16, 10751], minRating: 7)
        case .spooky:
            q = DiscoverQuery(kind: kind, anyGenres: [27], minRating: 6.2)
        case .trueStory:
            q = DiscoverQuery(kind: kind, keywordNames: ["based on true story", "biography", "based on real events"], minRating: 6.8)
        case .dateNight:
            q = DiscoverQuery(kind: kind, allGenres: [35, 10749], minRating: 6.5)
        case .shortSweet:
            q = DiscoverQuery(kind: kind, withoutGenres: [27], minRating: 7, maxRuntime: 95)
        }
        q.sort = sort
        if kind == .series {
            let hadGenres = !(q.anyGenres + q.allGenres).isEmpty
            if self == .shortSweet { return nil }
            q.anyGenres = Self.tvGenres(q.anyGenres)
            q.allGenres = Self.tvGenres(q.allGenres)
            q.withoutGenres = Self.tvGenres(q.withoutGenres)
            q.minRuntime = nil
            q.maxRuntime = nil
            if hadGenres, (q.anyGenres + q.allGenres).isEmpty { return nil }
        }
        return q
    }

    /// TMDB's TV genres for film genres (Sci-Fi & Fantasy for Science Fiction…);
    /// ones TV hasn't (Romance, Horror, Thriller, Music, History) are dropped.
    static func tvGenres(_ ids: [Int]) -> [Int] {
        var out: [Int] = []
        for id in ids {
            for g in GenreRowOrder.equivalents(id, kind: .series) where GenreRowOrder.tvGenres.contains(g) && !out.contains(g) {
                out.append(g)
            }
        }
        return out
    }

    /// The mood that best fits your taste today: the moods sharing your top
    /// genres, one picked by the day's seed (Explore's mood row).
    static func nearTaste(_ profile: TasteProfile, seed: UInt64) -> Mood {
        let top = Set(profile.topGenres.prefix(4))
        let fitting = allCases.filter { !Set($0.genres).isDisjoint(with: top) }
        let pool = fitting.isEmpty ? allCases : fitting
        return pool[Int(seed % UInt64(pool.count))]
    }
}
