import Domain
import Foundation

// MARK: - Models

/// Which standard Letterboxd export CSV a row came from.
public enum LetterboxdCSVKind: String, Sendable, Hashable, CaseIterable {
    case watched
    case watchlist
    case ratings
    case diary
}

/// One row parsed from a Letterboxd CSV export (`watched.csv`, `watchlist.csv`,
/// `ratings.csv`, or `diary.csv`).
public struct LetterboxdCSVRow: Equatable, Sendable {
    public let kind: LetterboxdCSVKind
    public let title: String
    public let year: Int?
    /// `Watched Date` for diary rows (falling back to `Date`), or `Date` for all other CSVs.
    public let date: Date?
    /// Raw Letterboxd star rating (`0.5`–`5.0`), when present.
    public let starRating: Double?
    /// Converted 1–10 integer rating for Bluebox, when `starRating` is valid.
    public var tenPointRating: Int? { starRating.flatMap(LetterboxdRating.toTenPointScale) }
    public let rewatch: Bool
    public let letterboxdURI: String?

    public init(
        kind: LetterboxdCSVKind,
        title: String,
        year: Int? = nil,
        date: Date? = nil,
        starRating: Double? = nil,
        rewatch: Bool = false,
        letterboxdURI: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.year = year
        self.date = date
        self.starRating = starRating
        self.rewatch = rewatch
        self.letterboxdURI = letterboxdURI
    }
}

/// Parsed contents of a Letterboxd CSV or ZIP export.
public struct LetterboxdExport: Equatable, Sendable {
    public var watched: [LetterboxdCSVRow] = []
    public var watchlist: [LetterboxdCSVRow] = []
    public var ratings: [LetterboxdCSVRow] = []
    public var diary: [LetterboxdCSVRow] = []

    public init(
        watched: [LetterboxdCSVRow] = [],
        watchlist: [LetterboxdCSVRow] = [],
        ratings: [LetterboxdCSVRow] = [],
        diary: [LetterboxdCSVRow] = []
    ) {
        self.watched = watched
        self.watchlist = watchlist
        self.ratings = ratings
        self.diary = diary
    }

    public var isEmpty: Bool {
        watched.isEmpty && watchlist.isEmpty && ratings.isEmpty && diary.isEmpty
    }

    public var totalRowCount: Int {
        watched.count + watchlist.count + ratings.count + diary.count
    }

    /// Deduplicates films across `watched`, `watchlist`, `ratings`, and `diary`
    /// so each unique film is matched against TMDB once.
    public func consolidatedFilms() -> [LetterboxdFilm] {
        var byKey: [String: LetterboxdFilm] = [:]
        var order: [String] = []

        func filmKey(title: String, year: Int?, uri: String?) -> String {
            if let uri = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !uri.isEmpty {
                return "uri:\(uri.lowercased())"
            }
            return "ty:\(LetterboxdMatcher.normalizeTitle(title))|\(year.map(String.init) ?? "")"
        }

        func upsert(_ row: LetterboxdCSVRow) {
            let k = filmKey(title: row.title, year: row.year, uri: row.letterboxdURI)
            var film: LetterboxdFilm
            if let existing = byKey[k] {
                film = existing
            } else {
                film = LetterboxdFilm(title: row.title, year: row.year, letterboxdURI: row.letterboxdURI)
                order.append(k)
            }
            if film.year == nil, let y = row.year { film.year = y }
            if film.letterboxdURI == nil, let u = row.letterboxdURI { film.letterboxdURI = u }

            switch row.kind {
            case .watched, .diary:
                film.isWatched = true
                if let d = row.date {
                    if let current = film.watchedDate {
                        if d > current { film.watchedDate = d }
                    } else {
                        film.watchedDate = d
                    }
                }
                if let r = row.tenPointRating {
                    let ratingDate = row.date ?? .distantPast
                    if film.rating == nil || ratingDate >= (film.ratingDate ?? .distantPast) {
                        film.rating = r
                        film.ratingDate = row.date
                    }
                }
            case .watchlist:
                film.isWatchlisted = true
                if let d = row.date {
                    if let current = film.watchlistedDate {
                        if d > current { film.watchlistedDate = d }
                    } else {
                        film.watchlistedDate = d
                    }
                }
            case .ratings:
                if let r = row.tenPointRating {
                    let ratingDate = row.date ?? .distantPast
                    if film.rating == nil || ratingDate >= (film.ratingDate ?? .distantPast) {
                        film.rating = r
                        film.ratingDate = row.date
                    }
                }
            }
            byKey[k] = film
        }

        for row in watched { upsert(row) }
        for row in diary { upsert(row) }
        for row in ratings { upsert(row) }
        for row in watchlist { upsert(row) }

        return order.compactMap { byKey[$0] }
    }
}

/// One film parsed from a Letterboxd Diary RSS feed (`https://letterboxd.com/<username>/rss/`).
public struct LetterboxdRSSItem: Equatable, Sendable {
    public let filmTitle: String
    public let filmYear: Int?
    public let watchedDate: Date?
    /// Raw Letterboxd star rating (`0.5`–`5.0`), when present.
    public let memberRating: Double?
    /// Converted 1–10 integer rating for Bluebox, when `memberRating` is valid.
    public var tenPointRating: Int? { memberRating.flatMap(LetterboxdRating.toTenPointScale) }
    public let tmdbMovieID: Int?
    public let rewatch: Bool
    public let link: String?

    public init(
        filmTitle: String,
        filmYear: Int? = nil,
        watchedDate: Date? = nil,
        memberRating: Double? = nil,
        tmdbMovieID: Int? = nil,
        rewatch: Bool = false,
        link: String? = nil
    ) {
        self.filmTitle = filmTitle
        self.filmYear = filmYear
        self.watchedDate = watchedDate
        self.memberRating = memberRating
        self.tmdbMovieID = tmdbMovieID
        self.rewatch = rewatch
        self.link = link
    }

    public func asFilm() -> LetterboxdFilm {
        LetterboxdFilm(
            title: filmTitle,
            year: filmYear,
            letterboxdURI: link,
            tmdbMovieID: tmdbMovieID,
            isWatched: true,
            watchedDate: watchedDate,
            isWatchlisted: false,
            watchlistedDate: nil,
            rating: tenPointRating,
            ratingDate: watchedDate
        )
    }
}

/// Consolidated film ready for TMDB matching and library merge.
public struct LetterboxdFilm: Equatable, Sendable, Identifiable {
    public var id: String {
        if let tmdbMovieID { return "tmdb:\(tmdbMovieID)" }
        if let uri = letterboxdURI, !uri.isEmpty { return uri }
        return "\(LetterboxdMatcher.normalizeTitle(title)):\(year.map(String.init) ?? "")"
    }

    public var title: String
    public var year: Int?
    public var letterboxdURI: String?
    public var tmdbMovieID: Int?
    public var isWatched: Bool
    public var watchedDate: Date?
    public var isWatchlisted: Bool
    public var watchlistedDate: Date?
    /// 1–10 rating scale.
    public var rating: Int?
    public var ratingDate: Date?

    public init(
        title: String,
        year: Int? = nil,
        letterboxdURI: String? = nil,
        tmdbMovieID: Int? = nil,
        isWatched: Bool = false,
        watchedDate: Date? = nil,
        isWatchlisted: Bool = false,
        watchlistedDate: Date? = nil,
        rating: Int? = nil,
        ratingDate: Date? = nil
    ) {
        self.title = title
        self.year = year
        self.letterboxdURI = letterboxdURI
        self.tmdbMovieID = tmdbMovieID
        self.isWatched = isWatched
        self.watchedDate = watchedDate
        self.isWatchlisted = isWatchlisted
        self.watchlistedDate = watchlistedDate
        self.rating = rating
        self.ratingDate = ratingDate
    }
}

/// A film matched to a Bluebox `Title` / `MediaKey`.
public struct LetterboxdResolvedFilm: Equatable, Sendable {
    public let film: LetterboxdFilm
    public let title: Title

    public var key: MediaKey { title.key }

    public init(film: LetterboxdFilm, title: Title) {
        self.film = film
        self.title = title
    }
}

/// A film that could not be matched to a TMDB catalog entry.
public struct LetterboxdUnmatchedFilm: Equatable, Sendable, Identifiable {
    public var id: String { "\(title)|\(year.map(String.init) ?? "")" }
    public let title: String
    public let year: Int?
    public let reason: String

    public init(title: String, year: Int?, reason: String) {
        self.title = title
        self.year = year
        self.reason = reason
    }
}

/// Progress snapshot emitted during TMDB matching.
public struct LetterboxdMatchProgress: Equatable, Sendable {
    public let completed: Int
    public let total: Int
    public let currentTitle: String

    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(completed) / Double(total), 0), 1)
    }

    public init(completed: Int, total: Int, currentTitle: String) {
        self.completed = completed
        self.total = total
        self.currentTitle = currentTitle
    }
}

/// Errors thrown while parsing exports or fetching Diary RSS.
public enum LetterboxdError: Error, LocalizedError, Equatable, Sendable {
    case invalidUTF8
    case emptyExport
    case unsupportedArchive
    case invalidUsername
    case rssNotFound(String)
    case rssHTTPStatus(Int)
    case rssMalformedXML(String)
    case offline
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            "The file couldn't be read as UTF-8 text."
        case .emptyExport:
            "No Letterboxd rows were found in this file."
        case .unsupportedArchive:
            "This ZIP archive doesn't contain any Letterboxd CSV files (watched.csv, watchlist.csv, ratings.csv, or diary.csv)."
        case .invalidUsername:
            "Enter a valid Letterboxd username."
        case .rssNotFound(let user):
            "Couldn't find a public Letterboxd RSS feed for \"\(user)\"."
        case .rssHTTPStatus(let code):
            "Letterboxd returned HTTP \(code)."
        case .rssMalformedXML(let detail):
            "Couldn't read the Letterboxd RSS feed: \(detail)"
        case .offline:
            "You appear to be offline."
        case .transport(let detail):
            "Network error: \(detail)"
        }
    }
}

// MARK: - Rating Conversion

public enum LetterboxdRating {
    /// Converts a Letterboxd star rating (`0.5`–`5.0`) to Bluebox's `1`–`10` integer scale.
    /// Returns `nil` for out-of-range or non-finite values.
    public static func toTenPointScale(_ stars: Double) -> Int? {
        guard stars.isFinite, stars >= 0.5, stars <= 5.0 else { return nil }
        return min(max(Int((stars * 2.0).rounded()), 1), 10)
    }
}

// MARK: - RFC 4180 CSV Parser

public enum LetterboxdCSV {
    /// Parses RFC 4180 CSV text into rows of field strings.
    /// Supports quoted fields, escaped quotes (`""`), embedded commas/newlines,
    /// UTF-8 BOM, Unicode, and CRLF/LF/CR line endings.
    public static func parseRows(_ text: String) -> [[String]] {
        var input = text
        if input.unicodeScalars.first == "\u{FEFF}" {
            input.unicodeScalars.removeFirst()
        }
        guard !input.isEmpty else { return [] }

        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false

        var i = input.startIndex
        let end = input.endIndex

        while i < end {
            let ch = input[i]
            if inQuotes {
                if ch == "\"" {
                    let next = input.index(after: i)
                    if next < end, input[next] == "\"" {
                        field.append("\"")
                        i = input.index(after: next)
                    } else {
                        inQuotes = false
                        i = next
                    }
                } else {
                    field.append(ch)
                    i = input.index(after: i)
                }
            } else {
                if ch == "\"" && field.isEmpty {
                    inQuotes = true
                    i = input.index(after: i)
                } else if ch == "," {
                    row.append(field)
                    field = ""
                    i = input.index(after: i)
                } else if ch == "\r\n" || ch == "\r" || ch == "\n" {
                    row.append(field)
                    field = ""
                    if !(row.count == 1 && row[0].isEmpty) {
                        rows.append(row)
                    }
                    row = []
                    i = input.index(after: i)
                } else {
                    field.append(ch)
                    i = input.index(after: i)
                }
            }
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            if !(row.count == 1 && row[0].isEmpty) {
                rows.append(row)
            }
        }

        return rows
    }

    /// Parses one Letterboxd CSV file (e.g. `watched.csv`, `watchlist.csv`, `ratings.csv`, `diary.csv`).
    public static func parse(_ text: String, kind: LetterboxdCSVKind) -> [LetterboxdCSVRow] {
        let rows = parseRows(text)
        guard let headerRow = rows.first else { return [] }

        var columns: [String: Int] = [:]
        for (idx, raw) in headerRow.enumerated() {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty, columns[key] == nil {
                columns[key] = idx
            }
        }

        guard let nameIdx = columns["name"] else { return [] }
        let dateIdx = columns["date"]
        let yearIdx = columns["year"]
        let uriIdx = columns["letterboxd uri"]
        let ratingIdx = columns["rating"]
        let rewatchIdx = columns["rewatch"]
        let watchedDateIdx = columns["watched date"]

        func cell(_ row: [String], _ idx: Int?) -> String? {
            guard let idx, idx < row.count else { return nil }
            let trimmed = row[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        var out: [LetterboxdCSVRow] = []
        out.reserveCapacity(max(0, rows.count - 1))

        for row in rows.dropFirst() {
            guard let title = cell(row, nameIdx) else { continue }
            let year = cell(row, yearIdx).flatMap(Int.init)
            let uri = cell(row, uriIdx)
            let starRating = cell(row, ratingIdx).flatMap(Double.init)
            let rewatch = cell(row, rewatchIdx)?.lowercased() == "yes"

            let primaryDateStr: String? = if kind == .diary {
                cell(row, watchedDateIdx) ?? cell(row, dateIdx)
            } else {
                cell(row, dateIdx)
            }
            let date = primaryDateStr.flatMap(LetterboxdDate.parseYMD)

            out.append(LetterboxdCSVRow(
                kind: kind,
                title: title,
                year: year,
                date: date,
                starRating: starRating,
                rewatch: rewatch,
                letterboxdURI: uri
            ))
        }
        return out
    }

    /// Infers which Letterboxd CSV kind a file represents from its filename and/or header row.
    public static func detectKind(fileName: String?, text: String) -> LetterboxdCSVKind? {
        if let name = fileName?.lowercased() {
            let base = (name as NSString).lastPathComponent
            if base == "watched.csv" || base.contains("watched") { return .watched }
            if base == "watchlist.csv" || base.contains("watchlist") { return .watchlist }
            if base == "ratings.csv" || base.contains("rating") { return .ratings }
            if base == "diary.csv" || base.contains("diary") { return .diary }
        }
        guard let header = parseRows(text).first?.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }) else {
            return nil
        }
        if header.contains("watched date") { return .diary }
        if header.contains("rating") { return .ratings }
        if header.contains("name") { return .watched }
        return nil
    }
}

// MARK: - Date Helpers

enum LetterboxdDate {
    /// Parses `YYYY-MM-DD` in UTC at noon so local timezone conversions keep the same calendar day.
    static func parseYMD(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else { return nil }
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        return comps.date
    }

    /// Parses RFC 2822 RSS `pubDate` strings (e.g. `Mon, 12 Jan 2026 14:30:00 +1300`).
    static func parseRFC2822(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }
}

// MARK: - Title + Year Matcher

public enum LetterboxdMatcher {
    /// Normalizes a film title for fuzzy equality (diacritic-insensitive, lowercased,
    /// standardized punctuation and whitespace).
    public static func normalizeTitle(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(scalars)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Picks the best TMDB candidate for a Letterboxd `title` + optional `year`.
    /// Disambiguates remakes and same-title films by release year, preferring movies.
    public static func bestMatch(title: String, year: Int?, candidates: [Title]) -> Title? {
        guard !candidates.isEmpty else { return nil }
        let target = normalizeTitle(title)
        guard !target.isEmpty else { return nil }

        struct Scored {
            let title: Title
            let score: Int
            let votes: Int
        }

        var scored: [Scored] = []
        for candidate in candidates {
            let candName = normalizeTitle(candidate.name)
            let exactTitle = candName == target
            let containsTitle = !exactTitle && (candName.contains(target) || target.contains(candName))
            guard exactTitle || containsTitle else { continue }

            var score = 0
            // Strongly prefer movies since Letterboxd primarily indexes films.
            if candidate.kind == .movie { score += 500 }

            if exactTitle {
                score += 400
            } else {
                // Penalize partial title matches proportionally to length difference.
                let diff = abs(candName.count - target.count)
                score += max(50, 200 - diff * 10)
            }

            if let year {
                if let candYear = candidate.year {
                    let delta = abs(candYear - year)
                    if delta == 0 {
                        score += 600
                    } else if delta == 1 {
                        // Festival premiere vs theatrical release year often differs by 1.
                        score += 350
                    } else if delta == 2 && exactTitle {
                        score += 50
                    } else {
                        // Wrong remake / different era: reject.
                        continue
                    }
                } else if exactTitle {
                    score += 20
                } else {
                    continue
                }
            }

            scored.append(Scored(title: candidate, score: score, votes: candidate.voteCount ?? 0))
        }

        // Require a reasonable minimum confidence so unrelated partials don't false-match.
        return scored
            .filter { $0.score >= 450 }
            .max { a, b in
                if a.score != b.score { return a.score < b.score }
                return a.votes < b.votes
            }?
            .title
    }
}

// MARK: - Idempotent Merge Planner

/// Pure, testable merge plan computed from resolved Letterboxd films against
/// the current local library state. Running the same import twice produces an
/// empty plan on the second run.
public enum LetterboxdMerge {
    public struct ExistingRating: Equatable, Sendable {
        public let rating: Int?
        public let updatedAt: Date

        public init(rating: Int?, updatedAt: Date) {
            self.rating = rating
            self.updatedAt = updatedAt
        }
    }

    public struct RatingUpdate: Equatable, Sendable {
        public let rating: Int
        public let date: Date

        public init(rating: Int, date: Date) {
            self.rating = rating
            self.date = date
        }
    }

    public struct Plan: Equatable, Sendable {
        public var watchedToAdd: [MediaKey: Date] = [:]
        public var watchlistToAdd: [Title] = []
        public var ratingsToSet: [MediaKey: RatingUpdate] = [:]
        public var titlesToCache: [Title] = []
        /// Number of films that were matched but already had all of their state in the library.
        public var alreadyPresentCount: Int = 0

        public var totalChanges: Int {
            watchedToAdd.count + watchlistToAdd.count + ratingsToSet.count
        }

        public var isEmpty: Bool { totalChanges == 0 }

        public init(
            watchedToAdd: [MediaKey: Date] = [:],
            watchlistToAdd: [Title] = [],
            ratingsToSet: [MediaKey: RatingUpdate] = [:],
            titlesToCache: [Title] = [],
            alreadyPresentCount: Int = 0
        ) {
            self.watchedToAdd = watchedToAdd
            self.watchlistToAdd = watchlistToAdd
            self.ratingsToSet = ratingsToSet
            self.titlesToCache = titlesToCache
            self.alreadyPresentCount = alreadyPresentCount
        }
    }

    public static func plan(
        resolved: [LetterboxdResolvedFilm],
        existingWatched: Set<MediaKey>,
        existingWatchlist: Set<MediaKey>,
        existingRatings: [MediaKey: ExistingRating],
        now: Date = .now
    ) -> Plan {
        var plan = Plan()
        var plannedWatched = existingWatched
        var plannedWatchlist = existingWatchlist
        var plannedRatings = existingRatings
        var cachedKeys = Set<MediaKey>()

        for item in resolved {
            let key = item.key
            let film = item.film
            var changedThisFilm = false

            if film.isWatched && !plannedWatched.contains(key) {
                plan.watchedToAdd[key] = film.watchedDate ?? now
                plannedWatched.insert(key)
                changedThisFilm = true
            }

            if film.isWatchlisted && !plannedWatchlist.contains(key) {
                plan.watchlistToAdd.append(item.title)
                plannedWatchlist.insert(key)
                changedThisFilm = true
            }

            if let incomingRating = film.rating {
                let incomingDate = film.ratingDate ?? film.watchedDate ?? now
                let existing = plannedRatings[key]
                let shouldApply: Bool
                if let existing {
                    if existing.rating == incomingRating {
                        shouldApply = false
                    } else if existing.rating != nil && existing.updatedAt > incomingDate {
                        // Local rating is strictly newer than the imported rating; keep local.
                        shouldApply = false
                    } else {
                        shouldApply = true
                    }
                } else {
                    shouldApply = true
                }
                if shouldApply {
                    plan.ratingsToSet[key] = RatingUpdate(rating: incomingRating, date: incomingDate)
                    plannedRatings[key] = ExistingRating(rating: incomingRating, updatedAt: incomingDate)
                    changedThisFilm = true
                }
            }

            if changedThisFilm {
                if cachedKeys.insert(key).inserted {
                    plan.titlesToCache.append(item.title)
                }
            } else {
                plan.alreadyPresentCount += 1
            }
        }

        return plan
    }
}

// MARK: - Letterboxd Client

/// Parses Letterboxd CSV/ZIP exports, fetches and parses Diary RSS feeds,
/// and performs rate-limited concurrent TMDB matching.
public struct LetterboxdClient: Sendable {
    private let http: any HTTPClient
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        http: any HTTPClient = URLSessionHTTPClient(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.http = http
        self.sleep = sleep
    }

    // MARK: Export Parsing (CSV & ZIP)

    /// Parses either a single Letterboxd CSV file or a `.zip` export archive.
    public static func parseExport(data: Data, fileName: String? = nil) throws -> LetterboxdExport {
        if ZipArchive.isZip(data) || fileName?.lowercased().hasSuffix(".zip") == true {
            return try parseZipArchive(data)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw LetterboxdError.invalidUTF8
        }
        guard let kind = LetterboxdCSV.detectKind(fileName: fileName, text: text) else {
            throw LetterboxdError.emptyExport
        }
        let rows = LetterboxdCSV.parse(text, kind: kind)
        guard !rows.isEmpty else { throw LetterboxdError.emptyExport }
        var export = LetterboxdExport()
        switch kind {
        case .watched: export.watched = rows
        case .watchlist: export.watchlist = rows
        case .ratings: export.ratings = rows
        case .diary: export.diary = rows
        }
        return export
    }

    /// Extracts standard Letterboxd CSV files from a ZIP export using `ZipArchive`.
    /// Ignores macOS metadata (`__MACOSX`) and subdirectories like `deleted/`, `orphaned/`, `lists/`, and `likes/`.
    public static func parseZipArchive(_ data: Data) throws -> LetterboxdExport {
        let entries = ZipArchive.entries(data)
        guard !entries.isEmpty else { throw LetterboxdError.unsupportedArchive }

        var export = LetterboxdExport()
        var foundAnyCSV = false

        for entry in entries {
            guard let kind = standardCSVKind(forZipPath: entry.path) else { continue }
            guard let text = String(data: entry.data, encoding: .utf8) else { continue }
            foundAnyCSV = true
            let rows = LetterboxdCSV.parse(text, kind: kind)
            switch kind {
            case .watched: export.watched.append(contentsOf: rows)
            case .watchlist: export.watchlist.append(contentsOf: rows)
            case .ratings: export.ratings.append(contentsOf: rows)
            case .diary: export.diary.append(contentsOf: rows)
            }
        }

        guard foundAnyCSV else { throw LetterboxdError.unsupportedArchive }
        guard !export.isEmpty else { throw LetterboxdError.emptyExport }
        return export
    }

    private static func standardCSVKind(forZipPath path: String) -> LetterboxdCSVKind? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/").map(String.init)
        guard let fileName = components.last?.lowercased() else { return nil }
        // Ignore macOS resource forks and Letterboxd archive subfolders (deleted/, orphaned/, lists/, likes/).
        let ignoredFolders: Set<String> = ["__macosx", "deleted", "orphaned", "lists", "likes"]
        for dir in components.dropLast() {
            if ignoredFolders.contains(dir.lowercased()) { return nil }
        }
        // Must be at archive root or one export folder deep (e.g. letterboxd-user-2026/watched.csv).
        guard components.count <= 2 else { return nil }

        switch fileName {
        case "watched.csv": return .watched
        case "watchlist.csv": return .watchlist
        case "ratings.csv": return .ratings
        case "diary.csv": return .diary
        default: return nil
        }
    }

    // MARK: Diary RSS

    /// Normalizes a user-entered Letterboxd username or profile URL to the bare handle.
    public static func normalizeUsername(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("@") { s.removeFirst() }
        if let url = URL(string: s), let host = url.host?.lowercased(), host.contains("letterboxd.com") {
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if let first = parts.first { s = first }
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !s.isEmpty, s.count <= 64 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return s
    }

    /// Builds the Diary RSS URL (`https://letterboxd.com/<username>/rss/`).
    public static func diaryRSSURL(for username: String) -> URL? {
        guard let clean = normalizeUsername(username) else { return nil }
        return URL(string: "https://letterboxd.com/\(clean)/rss/")
    }

    /// Fetches and parses a user's Letterboxd Diary RSS feed.
    /// Note: Letterboxd only exposes Diary/Watched activity via RSS (not Watchlist).
    public func fetchDiaryRSS(username: String) async throws -> [LetterboxdRSSItem] {
        guard let clean = Self.normalizeUsername(username),
              let url = Self.diaryRSSURL(for: clean) else {
            throw LetterboxdError.invalidUsername
        }
        var request = URLRequest(url: url)
        request.setValue("application/rss+xml, application/xml;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.send(request)
        } catch let e as URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                throw LetterboxdError.offline
            case .cancelled:
                throw CancellationError()
            default:
                throw LetterboxdError.transport(e.localizedDescription)
            }
        }

        switch response.statusCode {
        case 200..<300:
            return try Self.parseDiaryRSS(data)
        case 404:
            throw LetterboxdError.rssNotFound(clean)
        default:
            throw LetterboxdError.rssHTTPStatus(response.statusCode)
        }
    }

    /// Parses Letterboxd Diary RSS XML data using `XMLParser`.
    public static func parseDiaryRSS(_ data: Data) throws -> [LetterboxdRSSItem] {
        let delegate = RSSParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "Unknown XML error"
            throw LetterboxdError.rssMalformedXML(reason)
        }
        return delegate.items
    }

    // MARK: Rate-Limited Concurrent TMDB Resolution

    public struct ResolutionResult: Equatable, Sendable {
        public let matched: [LetterboxdResolvedFilm]
        public let unmatched: [LetterboxdUnmatchedFilm]

        public init(matched: [LetterboxdResolvedFilm], unmatched: [LetterboxdUnmatchedFilm]) {
            self.matched = matched
            self.unmatched = unmatched
        }
    }

    /// Resolves consolidated Letterboxd films to Bluebox `Title` / `MediaKey` entries
    /// using bounded concurrency and polite rate limiting. Supports task cancellation.
    public func resolve(
        films: [LetterboxdFilm],
        using metadata: any MetadataProvider,
        concurrency: Int = 4,
        delayBetweenRequests: Duration = .milliseconds(120),
        onProgress: (@Sendable (LetterboxdMatchProgress) async -> Void)? = nil
    ) async throws -> ResolutionResult {
        guard !films.isEmpty else { return ResolutionResult(matched: [], unmatched: []) }
        let limit = max(1, concurrency)
        let total = films.count
        let delay = delayBetweenRequests

        let slots: [ResolutionSlot] = try await withThrowingTaskGroup(of: (Int, ResolutionSlot).self) { group in
            var results = [ResolutionSlot?](repeating: nil, count: total)
            var next = 0
            var completed = 0

            func enqueue(_ index: Int) {
                let film = films[index]
                let shouldThrottle = index >= limit && delay > .zero
                group.addTask {
                    try Task.checkCancellation()
                    if shouldThrottle {
                        try await self.sleep(delay)
                        try Task.checkCancellation()
                    }
                    let slot = try await self.resolveOne(film, using: metadata)
                    return (index, slot)
                }
            }

            for _ in 0..<min(limit, total) {
                enqueue(next)
                next += 1
            }

            while let (idx, slot) = try await group.next() {
                try Task.checkCancellation()
                results[idx] = slot
                completed += 1
                if let onProgress {
                    await onProgress(LetterboxdMatchProgress(
                        completed: completed,
                        total: total,
                        currentTitle: films[idx].title
                    ))
                }
                if next < total {
                    enqueue(next)
                    next += 1
                }
            }

            return results.compactMap { $0 }
        }

        var matched: [LetterboxdResolvedFilm] = []
        var unmatched: [LetterboxdUnmatchedFilm] = []
        for slot in slots {
            switch slot {
            case .matched(let r): matched.append(r)
            case .unmatched(let u): unmatched.append(u)
            }
        }
        return ResolutionResult(matched: matched, unmatched: unmatched)
    }

    private func resolveOne(_ film: LetterboxdFilm, using metadata: any MetadataProvider) async throws -> ResolutionSlot {
        try Task.checkCancellation()

        // Fast path: Diary RSS includes `tmdb:movieId` directly.
        if let tmdbID = film.tmdbMovieID {
            let key = MediaKey.movie(tmdbID: tmdbID)
            if let detail = try? await metadata.detail(for: key) {
                return .matched(LetterboxdResolvedFilm(film: film, title: detail.title))
            }
            let releaseDate = film.year.flatMap { LetterboxdDate.parseYMD("\($0)-01-01") }
            let fallback = Title(key: key, kind: .movie, name: film.title, releaseDate: releaseDate)
            return .matched(LetterboxdResolvedFilm(film: film, title: fallback))
        }

        do {
            let page = try await metadata.search(film.title, page: 1)
            if let hit = LetterboxdMatcher.bestMatch(title: film.title, year: film.year, candidates: page.items) {
                return .matched(LetterboxdResolvedFilm(film: film, title: hit))
            }
            return .unmatched(LetterboxdUnmatchedFilm(
                title: film.title,
                year: film.year,
                reason: "No matching film found on TMDB"
            ))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return .unmatched(LetterboxdUnmatchedFilm(title: film.title, year: film.year, reason: reason))
        }
    }

    private enum ResolutionSlot: Sendable {
        case matched(LetterboxdResolvedFilm)
        case unmatched(LetterboxdUnmatchedFilm)
    }
}

// MARK: - RSS XMLParser Delegate

private final class RSSParserDelegate: NSObject, XMLParserDelegate {
    var items: [LetterboxdRSSItem] = []

    private var inItem = false
    private var currentElement = ""
    private var buffer = ""

    private var filmTitle: String?
    private var filmYear: Int?
    private var watchedDate: Date?
    private var pubDate: Date?
    private var memberRating: Double?
    private var tmdbMovieID: Int?
    private var rewatch = false
    private var link: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = elementName.lowercased()
        if name == "item" {
            inItem = true
            filmTitle = nil
            filmYear = nil
            watchedDate = nil
            pubDate = nil
            memberRating = nil
            tmdbMovieID = nil
            rewatch = false
            link = nil
        } else if inItem {
            currentElement = name
            buffer = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem, !currentElement.isEmpty else { return }
        buffer.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard inItem, !currentElement.isEmpty, let text = String(data: CDATABlock, encoding: .utf8) else { return }
        buffer.append(text)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = elementName.lowercased()
        if name == "item" {
            if let title = filmTitle, !title.isEmpty {
                items.append(LetterboxdRSSItem(
                    filmTitle: title,
                    filmYear: filmYear,
                    watchedDate: watchedDate ?? pubDate,
                    memberRating: memberRating,
                    tmdbMovieID: tmdbMovieID,
                    rewatch: rewatch,
                    link: link
                ))
            }
            inItem = false
            currentElement = ""
            buffer = ""
            return
        }

        guard inItem, name == currentElement else { return }
        let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty {
            switch name {
            case "letterboxd:filmtitle":
                filmTitle = value
            case "letterboxd:filmyear":
                filmYear = Int(value)
            case "letterboxd:watcheddate":
                watchedDate = LetterboxdDate.parseYMD(value)
            case "letterboxd:memberrating":
                memberRating = Double(value)
            case "letterboxd:rewatch":
                rewatch = value.lowercased() == "yes"
            case "tmdb:movieid":
                tmdbMovieID = Int(value)
            case "link":
                link = value
            case "pubdate":
                pubDate = LetterboxdDate.parseRFC2822(value)
            default:
                break
            }
        }
        currentElement = ""
        buffer = ""
    }
}
