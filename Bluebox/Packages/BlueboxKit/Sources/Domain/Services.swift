import Foundation

public enum MetadataError: Error, Equatable, Sendable, LocalizedError {
    case missingCredentials
    case unauthorized
    case notFound
    case rateLimited(retryAfter: TimeInterval?)
    case offline
    case server(status: Int)
    case decoding(String)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials: "Add a TMDB read access token in Settings to browse the live catalog."
        case .unauthorized: "TMDB rejected the access token."
        case .notFound: "That title couldn't be found."
        case .rateLimited: "TMDB is busy. Trying again shortly."
        case .offline: "You're offline. Showing what's saved on this device."
        case .server(let s): "TMDB returned an error (\(s))."
        case .decoding: "TMDB returned data Bluebox couldn't read."
        case .transport(let d): "Network error: \(d)"
        }
    }
}

public enum CatalogList: String, Sendable, CaseIterable, Hashable {
    case trending, popularMovies, popularSeries, topRated
}

/// Metadata discovery. Separate from media availability by design.
public protocol MetadataProvider: Sendable {
    func list(_ list: CatalogList, page: Int) async throws -> Page<Title>
    func search(_ query: String, page: Int) async throws -> Page<Title>
    func discover(genre: Genre, kind: TitleKind, page: Int) async throws -> Page<Title>
    /// Explore's Discover and moods: titles matching every filter in `query`.
    func discover(_ query: DiscoverQuery, page: Int) async throws -> Page<Title>
    func genres() async throws -> [Genre]
    func detail(for key: MediaKey) async throws -> TitleDetail
    func season(_ number: Int, of seriesKey: MediaKey) async throws -> Season
    /// Converts an artwork reference into a fetchable URL for a target pixel width.
    func imageURL(for artwork: Artwork, width: Int) -> URL?
}

/// Library state the UI needs. Implementations must be safe to call from any task.
public protocol LibraryRepository: Sendable {
    func watchlist() async throws -> [Title]
    func isOnWatchlist(_ key: MediaKey) async throws -> Bool
    func setWatchlisted(_ title: Title, _ on: Bool) async throws
}

public protocol ProgressRepository: Sendable {
    func progress(for key: MediaKey) async throws -> WatchProgress?
    func progress(forSeries seriesKey: MediaKey) async throws -> [WatchProgress]
    /// Most recently updated in-progress items.
    func continueWatching(limit: Int) async throws -> [WatchProgress]
    /// Most recently updated records regardless of completion.
    func recent(limit: Int) async throws -> [WatchProgress]
    /// Stores progress, applying `ProgressMerge` against what is already saved.
    @discardableResult func save(_ progress: WatchProgress) async throws -> WatchProgress
    func delete(_ key: MediaKey) async throws
}

/// Caches titles so Continue Watching and the library can render offline.
public protocol TitleCache: Sendable {
    func store(_ titles: [Title]) async throws
    func title(for key: MediaKey) async throws -> Title?
}

public extension MetadataProvider {
    /// A catalogue without filtered discovery (Cinemeta, the sample): one
    /// genre's list when the query is one genre and nothing else, else nothing.
    func discover(_ query: DiscoverQuery, page: Int) async throws -> Page<Title> {
        guard query.isSingleGenre, let id = (query.anyGenres + query.allGenres).first else {
            return Page(items: [], page: 1, totalPages: 1)
        }
        return try await discover(genre: Genre(id: id, name: ""), kind: query.kind, page: page)
    }
}

/// What Explore asks TMDB's discover for: Discover's chips, a mood's mix,
/// a row like "Hidden Gems for You" or "With Florence Pugh". Hashable so a
/// query is its own cache key.
public struct DiscoverQuery: Hashable, Codable, Sendable {
    public enum Sort: String, Codable, Sendable, CaseIterable {
        case popularity, rating, newest
    }

    public var kind: TitleKind
    /// Any of these genres. Ignored when `allGenres` is set (TMDB takes one or the other).
    public var anyGenres: [Int]
    /// Every one of these genres.
    public var allGenres: [Int]
    public var withoutGenres: [Int]
    /// Any of these keywords.
    public var keywordIDs: [Int]
    /// Keywords by name, looked up before asking (moods are written this way).
    public var keywordNames: [String]
    /// Any of these people, in front of or behind the camera (films only on TMDB).
    public var people: [Int]
    public var minRating: Double?
    public var minVotes: Int?
    public var maxVotes: Int?
    public var years: ClosedRange<Int>?
    public var minRuntime: Int?
    public var maxRuntime: Int?
    /// The language it was made in, ISO 639-1.
    public var language: String?
    public var sort: Sort

    public init(kind: TitleKind, anyGenres: [Int] = [], allGenres: [Int] = [], withoutGenres: [Int] = [],
                keywordIDs: [Int] = [], keywordNames: [String] = [], people: [Int] = [],
                minRating: Double? = nil, minVotes: Int? = nil, maxVotes: Int? = nil, years: ClosedRange<Int>? = nil,
                minRuntime: Int? = nil, maxRuntime: Int? = nil, language: String? = nil, sort: Sort = .popularity) {
        self.kind = kind; self.anyGenres = anyGenres; self.allGenres = allGenres; self.withoutGenres = withoutGenres
        self.keywordIDs = keywordIDs; self.keywordNames = keywordNames; self.people = people
        self.minRating = minRating; self.minVotes = minVotes; self.maxVotes = maxVotes; self.years = years
        self.minRuntime = minRuntime; self.maxRuntime = maxRuntime; self.language = language; self.sort = sort
    }

    /// One genre and no other filter: what every catalogue can answer.
    public var isSingleGenre: Bool {
        var plain = DiscoverQuery(kind: kind, sort: sort)
        plain.anyGenres = anyGenres; plain.allGenres = allGenres
        return plain == self && (anyGenres + allGenres).count == 1 && sort == .popularity
    }

    /// Sorting by rating needs some votes, or titles rated 10 by three people lead.
    public static let ratingSortVotes = 200

    /// TMDB's discover parameters (without the page). Newest leaves out what
    /// isn't out yet; dates are films' release dates or shows' first airing.
    public func tmdbParameters(today: Date) -> [String: String] {
        var p: [String: String] = [:]
        let film = kind == .movie
        if !allGenres.isEmpty { p["with_genres"] = allGenres.map(String.init).joined(separator: ",") }
        else if !anyGenres.isEmpty { p["with_genres"] = anyGenres.map(String.init).joined(separator: "|") }
        if !withoutGenres.isEmpty { p["without_genres"] = withoutGenres.map(String.init).joined(separator: ",") }
        if !keywordIDs.isEmpty { p["with_keywords"] = keywordIDs.map(String.init).joined(separator: "|") }
        if !people.isEmpty, film { p["with_people"] = people.map(String.init).joined(separator: "|") }
        if let minRating { p["vote_average.gte"] = String(format: "%.1f", minRating) }
        let votes = minVotes ?? (sort == .rating || minRating != nil ? Self.ratingSortVotes : nil)
        if let votes { p["vote_count.gte"] = "\(votes)" }
        if let maxVotes { p["vote_count.lte"] = "\(maxVotes)" }
        let dateField = film ? "primary_release_date" : "first_air_date"
        if let years {
            p["\(dateField).gte"] = "\(years.lowerBound)-01-01"
            p["\(dateField).lte"] = "\(years.upperBound)-12-31"
        }
        if let minRuntime { p["with_runtime.gte"] = "\(minRuntime)" }
        if let maxRuntime { p["with_runtime.lte"] = "\(maxRuntime)" }
        if let language { p["with_original_language"] = language }
        switch sort {
        case .popularity: p["sort_by"] = "popularity.desc"
        case .rating: p["sort_by"] = "vote_average.desc"
        case .newest:
            p["sort_by"] = "\(dateField).desc"
            let f = DateFormatter()
            f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
            let todayString = f.string(from: today)
            if let lte = p["\(dateField).lte"] { p["\(dateField).lte"] = min(lte, todayString) }
            else { p["\(dateField).lte"] = todayString }
        }
        return p
    }
}
