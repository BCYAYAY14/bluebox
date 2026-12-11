import Domain
import Foundation

// Explore's endless feed (design/mockups-explore-2026-12-11.html, question 2
// A): mixed rows built from your strongest genres, people and keywords, four
// loaded at a time as you near the bottom. With the profile's Personal
// Recommendations off, or too little history, it's plain popular and genre
// rows, the same for everyone. Pure: `ExploreModel` loads what it plans.

/// One row Explore will load.
struct ExploreRowSpec: Hashable, Sendable, Identifiable {
    enum Source: Hashable, Sendable {
        case list(CatalogList)
        /// TMDB's trending, reordered by how well each fits your genres.
        case trendingNearTaste
        case discover(DiscoverQuery)
    }

    /// Why a title in this row is there, behind its ⓘ (question 6 B).
    enum Reason: Hashable, Sendable {
        case none
        /// Your best-matching genre.
        case taste
        case hiddenGem
        case acclaimed
        case person(String, maker: Bool)
        case keyword(String)
        case mood(String)
    }

    let id: String
    let title: String
    let source: Source
    /// The genre the row is about, so no more than two rows share one.
    var genre: Int?
    var reason: Reason = .none
    /// "See All" opens this mood's page rather than more of the row.
    var mood: Mood?
}

enum ExploreFeed {
    /// Rows loaded at a time.
    static let batch = 4
    /// Rows planned in all (the feed ends after these).
    static let maximumRows = 28

    /// The rows, in order. `scope` nil is All: discover rows take turns
    /// between films and shows (two films, one show).
    static func plan(profile: TasteProfile?, genreNames: [Int: String], scope: TitleKind?, seed: UInt64) -> [ExploreRowSpec] {
        if let profile, !profile.isEmpty {
            return personal(profile, names: genreNames, scope: scope, seed: seed)
        }
        return plain(names: genreNames, scope: scope, seed: seed)
    }

    // MARK: Personal

    private static func personal(_ p: TasteProfile, names: [Int: String], scope: TitleKind?, seed: UInt64) -> [ExploreRowSpec] {
        var kinds = KindCycle(scope: scope)
        let genres = p.topGenres.filter { names[$0] != nil || TopPicks.shortNames[$0] != nil }
        let people = p.topPeople
        let keywords = p.topKeywords
        func name(_ g: Int) -> String { TopPicks.shortNames[g] ?? names[g] ?? "" }
        var out: [ExploreRowSpec] = []

        // What every personal feed opens with.
        out.append(ExploreRowSpec(id: "trending-taste", title: "Trending Near Your Taste", source: .trendingNearTaste, reason: .taste))
        if !genres.isEmpty {
            let k = kinds.next()
            out.append(ExploreRowSpec(id: "gems", title: "Hidden Gems for You",
                                      source: .discover(hiddenGems(kind: k, genres: Array(genres.prefix(3)))), reason: .hiddenGem))
        }
        if let g = genres.first {
            let k = kinds.next()
            out.append(ExploreRowSpec(id: "acclaimed-\(g)-\(k)", title: "Acclaimed \(name(g))",
                                      source: .discover(acclaimed(kind: k, genre: g)), genre: g, reason: .acclaimed))
        }

        // Then a mix that changes a little each day.
        var mixed: [ExploreRowSpec] = []
        for person in people.prefix(3) where scope != .series {
            // TMDB's discover finds people in films only.
            mixed.append(ExploreRowSpec(id: "person-\(person.id)", title: person.isMaker ? "From \(person.name)" : "With \(person.name)",
                                        source: .discover(DiscoverQuery(kind: .movie, people: [person.id], sort: .popularity)),
                                        reason: .person(person.name, maker: person.isMaker)))
        }
        for keyword in keywords.prefix(3) {
            let k = kinds.next()
            mixed.append(ExploreRowSpec(id: "keyword-\(keyword.id)-\(k)", title: keyword.name.capitalizedFirst,
                                        source: .discover(DiscoverQuery(kind: k, keywordIDs: [keyword.id], minVotes: 50, sort: .popularity)),
                                        reason: .keyword(keyword.name)))
        }
        if genres.count >= 2 {
            let g = genres[1], k = kinds.next()
            let decade = [2010, 2000, 1990][Int(seed % 3)]
            mixed.append(ExploreRowSpec(id: "decade-\(g)-\(decade)-\(k)", title: "\(name(g)) from the \(decade)s",
                                        source: .discover(DiscoverQuery(kind: k, anyGenres: kindGenres([g], k), minRating: 7, minVotes: 500,
                                                                        years: decade...(decade + 9), sort: .rating)),
                                        genre: g, reason: .taste))
            let k2 = kinds.next()
            mixed.append(ExploreRowSpec(id: "acclaimed-\(g)-\(k2)", title: "Acclaimed \(name(g))",
                                        source: .discover(acclaimed(kind: k2, genre: g)), genre: g, reason: .acclaimed))
        }
        if scope != .series, !genres.isEmpty {
            mixed.append(ExploreRowSpec(id: "short", title: "Under 100 Minutes",
                                        source: .discover(DiscoverQuery(kind: .movie, anyGenres: Array(genres.prefix(3)), minRating: 7,
                                                                        maxRuntime: 99, sort: .popularity)),
                                        reason: .taste))
        }
        let mood = Mood.nearTaste(p, seed: seed)
        if let row = moodRow(mood, kind: scope ?? .movie) { mixed.append(row) }
        if genres.count >= 3 {
            let g = genres[2], k = kinds.next()
            mixed.append(ExploreRowSpec(id: "gems-\(g)-\(k)", title: "Hidden Gems in \(name(g))",
                                        source: .discover(hiddenGems(kind: k, genres: [g])), genre: g, reason: .hiddenGem))
        }
        out += DailySeed.shuffled(mixed, seed: seed, id: \.id)

        // Then the rest of your genres, then everyone's.
        // (Not genres you've turned down.)
        let everyones = GenreRowOrder.defaults.sorted().filter { (p.genres[$0] ?? 0) >= 0 }
        out += genreRows(genres.dropFirst(3) + everyones, names: names, kinds: &kinds, reason: .taste)
        return dedupe(out)
    }

    // MARK: Plain

    private static func plain(names: [Int: String], scope: TitleKind?, seed: UInt64) -> [ExploreRowSpec] {
        var kinds = KindCycle(scope: scope)
        var out: [ExploreRowSpec] = [ExploreRowSpec(id: "trending", title: "Trending This Week", source: .list(.trending))]
        if scope != .series { out.append(ExploreRowSpec(id: "popular-movies", title: "Popular Films", source: .list(.popularMovies))) }
        if scope != .movie { out.append(ExploreRowSpec(id: "popular-series", title: "Popular TV", source: .list(.popularSeries))) }
        if scope != .series { out.append(ExploreRowSpec(id: "top-rated", title: "Top Rated", source: .list(.topRated))) }
        let moods = DailySeed.shuffled(Mood.allCases, seed: seed, id: \.rawValue).prefix(3)
        out += moods.compactMap { moodRow($0, kind: scope ?? .movie) }
        let all = names.keys.filter { GenreRowOrder.movieGenres.contains($0) }.sorted()
        out += genreRows(GenreRowOrder.defaults.sorted() + all, names: names, kinds: &kinds, reason: .none)
        return dedupe(out)
    }

    // MARK: Pieces

    static func hiddenGems(kind: TitleKind, genres: [Int]) -> DiscoverQuery {
        DiscoverQuery(kind: kind, anyGenres: kindGenres(genres, kind), minRating: 7.4,
                      minVotes: QualityBar.gemMinVotes, maxVotes: QualityBar.gemMaxVotes, sort: .rating)
    }

    static func acclaimed(kind: TitleKind, genre: Int) -> DiscoverQuery {
        DiscoverQuery(kind: kind, anyGenres: kindGenres([genre], kind), minRating: 7.5, minVotes: 1000, sort: .rating)
    }

    static func moodRow(_ mood: Mood, kind: TitleKind) -> ExploreRowSpec? {
        guard let q = mood.query(kind: kind) else { return nil }
        return ExploreRowSpec(id: "mood-\(mood.rawValue)-\(q.kind)", title: mood.title, source: .discover(q),
                              reason: .mood(mood.title), mood: mood)
    }

    private static func genreRows<S: Sequence>(_ ids: S, names: [Int: String], kinds: inout KindCycle,
                                               reason: ExploreRowSpec.Reason) -> [ExploreRowSpec] where S.Element == Int {
        var out: [ExploreRowSpec] = []
        for g in ids {
            let k = kinds.next()
            let mapped = kindGenres([g], k)
            guard !mapped.isEmpty, let n = TopPicks.shortNames[g] ?? names[g] else { continue }
            out.append(ExploreRowSpec(id: "genre-\(g)-\(k)", title: "Popular \(n)",
                                      source: .discover(DiscoverQuery(kind: k, anyGenres: mapped, minVotes: 100, sort: .popularity)),
                                      genre: g, reason: reason))
        }
        return out
    }

    /// Film genres as they are for `kind` (TV has its own for a few).
    static func kindGenres(_ ids: [Int], _ kind: TitleKind) -> [Int] {
        guard kind == .movie else { return Mood.tvGenres(ids) }
        var out: [Int] = []
        for g in ids.flatMap({ GenreRowOrder.equivalents($0, kind: .movie) }) where GenreRowOrder.movieGenres.contains(g) && !out.contains(g) {
            out.append(g)
        }
        return out
    }

    /// Each row once (by ID), at most two about one genre, `maximumRows` in all.
    private static func dedupe(_ rows: [ExploreRowSpec]) -> [ExploreRowSpec] {
        var ids = Set<String>(), perGenre: [Int: Int] = [:], out: [ExploreRowSpec] = []
        for r in rows where ids.insert(r.id).inserted {
            if case .discover(let q) = r.source, q.anyGenres.isEmpty, q.allGenres.isEmpty, q.keywordIDs.isEmpty,
               q.keywordNames.isEmpty, q.people.isEmpty, q.maxRuntime == nil, q.minRuntime == nil { continue }  // would be everything
            if let g = r.genre {
                guard perGenre[g, default: 0] < RowVariety.perGenre else { continue }
                perGenre[g, default: 0] += 1
            }
            out.append(r)
            if out.count >= maximumRows { break }
        }
        return out
    }

    // MARK: Reasons

    /// What the ⓘ on a title says in this row (nil: no ⓘ).
    static func reason(for t: Title, in row: ExploreRowSpec, profile: TasteProfile?, genreNames: [Int: String]) -> String? {
        switch row.reason {
        case .none: return nil
        case .taste:
            guard let profile, let g = t.genreIDs.filter({ (profile.genres[$0] ?? 0) > 0 })
                .max(by: { (profile.genres[$0] ?? 0, -$0) < (profile.genres[$1] ?? 0, -$1) }) else { return nil }
            return TopPicks.reason(genre: g, names: genreNames)
        case .hiddenGem: return "Hidden gem · \(rating(t))"
        case .acclaimed: return "Acclaimed · \(rating(t))"
        case .person(let name, let maker): return maker ? "From \(name), whose films you watch" : "With \(name), whom you watch a lot"
        case .keyword(let name): return "About \(name), like what you watch"
        case .mood(let name): return "\(name) · \(rating(t))"
        }
    }

    private static func rating(_ t: Title) -> String { String(format: "%.1f", t.voteAverage ?? 0) }

    /// Trending, best fit first (ties keep TMDB's order): Σ genre affinity ÷ √genres.
    static func nearTaste(_ titles: [Title], profile: TasteProfile, now: Date) -> [Title] {
        titles.enumerated()
            .map { ($0.element, TopPicks.score($0.element, affinity: profile.genres, now: now).taste, $0.offset) }
            .filter { $0.1 > 0 }
            .sorted { ($0.1, -$0.2) > ($1.1, -$1.2) }
            .map(\.0)
    }
}

/// Films, films, a show, … for All; one kind otherwise.
private struct KindCycle {
    let scope: TitleKind?
    var i = 0
    init(scope: TitleKind?) { self.scope = scope }
    mutating func next() -> TitleKind {
        defer { i += 1 }
        return scope ?? (i % 3 == 2 ? .series : .movie)
    }
}

private extension String {
    /// "time travel" → "Time travel".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
