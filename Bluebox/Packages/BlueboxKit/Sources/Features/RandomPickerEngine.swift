import Domain
import Foundation
import Persistence

// Feature 1.2: Random Picker ("What to Watch").
// Pure, testable Swift 6 selection engine with no-repeat session deck,
// profile maturity limits, and HiddenTitlesStore enforcement.

/// Where the Random Picker draws candidates from.
public enum RandomPickerSource: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case myList
    case readyToPlay
    case explore

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .myList: "My List"
        case .readyToPlay: "Ready to Play"
        case .explore: "Explore"
        }
    }

    public var systemImage: String {
        switch self {
        case .myList: "bookmark.fill"
        case .readyToPlay: "play.circle.fill"
        case .explore: "sparkles"
        }
    }
}

/// Content type filter for the Random Picker.
public enum RandomPickerType: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case all
    case movies
    case tvShows

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .tvShows: "TV Shows"
        }
    }

    public func matches(_ kind: TitleKind) -> Bool {
        switch self {
        case .all: true
        case .movies: kind == .movie
        case .tvShows: kind == .series
        }
    }

    public var discoverKinds: [TitleKind] {
        switch self {
        case .all: [.movie, .series]
        case .movies: [.movie]
        case .tvShows: [.series]
        }
    }
}

/// Active filter criteria for the Random Picker.
public struct RandomPickerFilter: Hashable, Sendable {
    public var source: RandomPickerSource
    public var type: RandomPickerType
    public var mood: Mood?
    /// Maximum runtime in minutes (applies to movies only; TV shows are unaffected).
    public var maxRuntimeMinutes: Int?
    /// Minimum TMDB vote average (e.g. 6.0, 7.0, 8.0).
    public var minRating: Double?
    public var hideWatched: Bool

    public static let runtimePresets: [Int] = [90, 120, 150]
    public static let ratingPresets: [Double] = [6, 7, 8]

    public init(
        source: RandomPickerSource = .myList,
        type: RandomPickerType = .all,
        mood: Mood? = nil,
        maxRuntimeMinutes: Int? = nil,
        minRating: Double? = nil,
        hideWatched: Bool = true
    ) {
        self.source = source
        self.type = type
        self.mood = mood
        self.maxRuntimeMinutes = maxRuntimeMinutes
        self.minRating = minRating
        self.hideWatched = hideWatched
    }

    public static func runtimeTitle(_ minutes: Int?) -> String {
        guard let minutes else { return "Any Length" }
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "≤ \(minutes)m" }
        if remainder == 0 { return "≤ \(hours)h" }
        return "≤ \(hours)h \(remainder)m"
    }

    public static func ratingTitle(_ rating: Double?) -> String {
        guard let rating else { return "★ Any" }
        return rating == rating.rounded() ? "★ \(Int(rating))+" : "★ \(String(format: "%.1f", rating))+"
    }
}

/// Profile guards and auxiliary metadata used during pure candidate filtering.
public struct RandomPickerContext: Sendable {
    /// Titles hidden via "Not Interested" (`HiddenTitlesStore`); always excluded.
    public var hiddenKeys: Set<MediaKey>
    /// Active profile maturity limit; always enforced when non-nil.
    public var contentFilter: ContentFilter?
    /// Known certifications keyed by `Title.key`.
    public var certifications: [MediaKey: String]
    /// Titles considered watched (excluded when `filter.hideWatched` is true).
    public var watchedKeys: Set<MediaKey>
    /// Known movie runtimes in minutes keyed by `Title.key`.
    public var runtimes: [MediaKey: Int]
    /// When true (Explore results returned from `discoverQueries(for:)`), titles
    /// without locally cached runtimes/keywords are trusted to match the query's
    /// mood and max-runtime criteria, while known runtimes and all guards still apply.
    public var assumeMoodAndRuntimeMatchedBySource: Bool

    public init(
        hiddenKeys: Set<MediaKey> = [],
        contentFilter: ContentFilter? = nil,
        certifications: [MediaKey: String] = [:],
        watchedKeys: Set<MediaKey> = [],
        runtimes: [MediaKey: Int] = [:],
        assumeMoodAndRuntimeMatchedBySource: Bool = false
    ) {
        self.hiddenKeys = hiddenKeys
        self.contentFilter = contentFilter
        self.certifications = certifications
        self.watchedKeys = watchedKeys
        self.runtimes = runtimes
        self.assumeMoodAndRuntimeMatchedBySource = assumeMoodAndRuntimeMatchedBySource
    }

    public init(
        hiddenTitles: HiddenTitlesStore,
        profileID: String,
        contentFilter: ContentFilter? = nil,
        certifications: [MediaKey: String] = [:],
        watchedKeys: Set<MediaKey> = [],
        runtimes: [MediaKey: Int] = [:],
        assumeMoodAndRuntimeMatchedBySource: Bool = false
    ) {
        self.init(
            hiddenKeys: hiddenTitles.keys(profileID: profileID),
            contentFilter: contentFilter,
            certifications: certifications,
            watchedKeys: watchedKeys,
            runtimes: runtimes,
            assumeMoodAndRuntimeMatchedBySource: assumeMoodAndRuntimeMatchedBySource
        )
    }
}

/// Result of drawing one pick from the session deck.
public struct RandomPickResult: Equatable, Sendable {
    public let pick: Title?
    /// Eligible titles still unseen in the current deck cycle after this pick.
    public let remainingCount: Int
    /// Total eligible titles matching the current filter and guards.
    public let totalCount: Int
    /// True when the deck had been exhausted and reset to start a fresh cycle.
    public let didResetDeck: Bool

    public init(pick: Title?, remainingCount: Int, totalCount: Int, didResetDeck: Bool) {
        self.pick = pick
        self.remainingCount = remainingCount
        self.totalCount = totalCount
        self.didResetDeck = didResetDeck
    }
}

/// Pure selection engine for Feature 1.2: Random Picker ("What to Watch").
///
/// Filters candidates by Type, Mood, Max Runtime (movies), Min Rating, and
/// Hide Watched while always enforcing profile maturity limits and
/// `HiddenTitlesStore`. Maintains a no-repeat session deck so "Pick Again"
/// cycles cleanly through every eligible title until exhausted, then resets.
public struct RandomPickerEngine: Sendable {
    /// Keys already drawn in the current session deck cycle.
    public private(set) var seenKeys: Set<MediaKey> = []
    /// Most recently picked title, used to avoid an immediate repeat across a deck reset.
    public private(set) var currentPick: Title?
    /// Number of times the deck has been exhausted and reset in this session.
    public private(set) var deckResetCount: Int = 0

    public init() {}

    /// Clears the no-repeat deck (e.g. when switching sources or starting fresh).
    public mutating func resetDeck() {
        seenKeys.removeAll()
        currentPick = nil
        deckResetCount = 0
    }

    /// Computes watched title keys from stored `WatchProgress` records.
    ///
    /// A movie counts as watched when completed; a series counts as watched when
    /// marked completed directly or when it reaches `TasteRules.seriesFinishedEpisodes`
    /// completed episodes.
    public static func watchedKeys(from records: [WatchProgress], policy: ProgressPolicy = .standard) -> Set<MediaKey> {
        var keys = Set<MediaKey>()
        for record in records where TasteRules.isFinished(record, policy: policy) {
            if record.key.isMovie || record.key.isSeries {
                keys.insert(record.key)
            }
        }
        for entry in TasteRules.watched(records, policy: policy) where entry.base >= 2 {
            keys.insert(entry.key)
        }
        return keys
    }

    /// Builds TMDB `DiscoverQuery` requests for the `.explore` source.
    public static func discoverQueries(for filter: RandomPickerFilter) -> [DiscoverQuery] {
        filter.type.discoverKinds.compactMap { kind in
            var query: DiscoverQuery
            if let mood = filter.mood {
                guard let moodQuery = mood.query(kind: kind) else { return nil }
                query = moodQuery
            } else {
                query = DiscoverQuery(kind: kind)
            }
            if let minRating = filter.minRating {
                query.minRating = max(query.minRating ?? 0, minRating)
            }
            if kind == .movie, let maxRuntime = filter.maxRuntimeMinutes {
                query.maxRuntime = query.maxRuntime.map { min($0, maxRuntime) } ?? maxRuntime
            }
            return query
        }
    }

    /// Returns all unique candidates that pass profile guards and the active filter.
    public static func eligible(
        from candidates: [Title],
        filter: RandomPickerFilter,
        context: RandomPickerContext
    ) -> [Title] {
        var seen = Set<MediaKey>()
        return candidates.filter { title in
            guard seen.insert(title.key).inserted else { return false }
            return matches(title, filter: filter, context: context)
        }
    }

    /// Evaluates whether a single title passes all guards and filter criteria.
    public static func matches(
        _ title: Title,
        filter: RandomPickerFilter,
        context: RandomPickerContext
    ) -> Bool {
        // 1. Always enforce HiddenTitlesStore.
        if context.hiddenKeys.contains(title.key) {
            return false
        }

        // 2. Always enforce profile maturity rating limits.
        if let contentFilter = context.contentFilter {
            let certification = context.certifications[title.key]
            guard contentFilter.allows(title, certification: certification) else {
                return false
            }
        }

        // 3. Type filter (All / Movies / TV Shows).
        guard filter.type.matches(title.kind) else {
            return false
        }

        // 4. Hide Watched.
        if filter.hideWatched, context.watchedKeys.contains(title.key) {
            return false
        }

        // 5. Min Rating.
        if let minRating = filter.minRating {
            guard let voteAverage = title.voteAverage, voteAverage >= minRating else {
                return false
            }
        }

        // 6. Max Runtime (movies only).
        if title.kind == .movie, let maxRuntime = filter.maxRuntimeMinutes {
            if let runtime = context.runtimes[title.key] {
                guard runtime <= maxRuntime else { return false }
            } else if !context.assumeMoodAndRuntimeMatchedBySource {
                return false
            }
        }

        // 7. Mood filter.
        if let mood = filter.mood {
            guard matchesMood(title, mood: mood, context: context) else {
                return false
            }
        }

        return true
    }

    /// Draws the next unseen eligible title from the session deck using `rng`.
    /// When every eligible title has been shown, the deck resets cleanly and starts
    /// a new cycle (avoiding an immediate back-to-back repeat when 2+ titles exist).
    public mutating func pickNext<R: RandomNumberGenerator>(
        from candidates: [Title],
        filter: RandomPickerFilter,
        context: RandomPickerContext,
        using rng: inout R
    ) -> RandomPickResult {
        let pool = Self.eligible(from: candidates, filter: filter, context: context)
        guard !pool.isEmpty else {
            currentPick = nil
            return RandomPickResult(pick: nil, remainingCount: 0, totalCount: 0, didResetDeck: false)
        }

        var unseen = pool.filter { !seenKeys.contains($0.key) }
        var didReset = false

        if unseen.isEmpty {
            seenKeys.removeAll()
            deckResetCount += 1
            didReset = true
            if pool.count > 1, let lastKey = currentPick?.key {
                unseen = pool.filter { $0.key != lastKey }
            } else {
                unseen = pool
            }
        }

        let chosen = unseen.randomElement(using: &rng) ?? unseen[0]
        seenKeys.insert(chosen.key)
        currentPick = chosen
        let remaining = pool.filter { !seenKeys.contains($0.key) }.count
        return RandomPickResult(
            pick: chosen,
            remainingCount: remaining,
            totalCount: pool.count,
            didResetDeck: didReset
        )
    }

    /// Draws the next unseen eligible title using the system random generator.
    public mutating func pickNext(
        from candidates: [Title],
        filter: RandomPickerFilter,
        context: RandomPickerContext
    ) -> RandomPickResult {
        var rng = SystemRandomNumberGenerator()
        return pickNext(from: candidates, filter: filter, context: context, using: &rng)
    }

    // MARK: - Mood matching

    private static func matchesMood(
        _ title: Title,
        mood: Mood,
        context: RandomPickerContext
    ) -> Bool {
        guard let query = mood.query(kind: title.kind) else {
            return false
        }
        if context.assumeMoodAndRuntimeMatchedBySource {
            // Even for Discover-sourced titles, still enforce known runtimes and excluded genres.
            if !query.withoutGenres.isEmpty, !Set(query.withoutGenres).isDisjoint(with: title.genreIDs) {
                return false
            }
            if title.kind == .movie, let runtime = context.runtimes[title.key] {
                if let minRuntime = query.minRuntime, runtime < minRuntime { return false }
                if let maxRuntime = query.maxRuntime, runtime > maxRuntime { return false }
            }
            return true
        }

        if !query.withoutGenres.isEmpty, !Set(query.withoutGenres).isDisjoint(with: title.genreIDs) {
            return false
        }
        if !query.allGenres.isEmpty, !query.allGenres.allSatisfy({ title.genreIDs.contains($0) }) {
            return false
        }
        if !query.anyGenres.isEmpty, Set(query.anyGenres).isDisjoint(with: title.genreIDs) {
            return false
        }
        if let minRating = query.minRating {
            guard let voteAverage = title.voteAverage, voteAverage >= minRating else {
                return false
            }
        }
        if title.kind == .movie, (query.minRuntime != nil || query.maxRuntime != nil) {
            guard let runtime = context.runtimes[title.key] else {
                return false
            }
            if let minRuntime = query.minRuntime, runtime < minRuntime { return false }
            if let maxRuntime = query.maxRuntime, runtime > maxRuntime { return false }
        }
        return true
    }
}
