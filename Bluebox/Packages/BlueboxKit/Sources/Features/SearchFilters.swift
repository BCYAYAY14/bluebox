import Addons
import DesignSystem
import Domain
import Foundation
import SwiftUI

// MARK: - Filter chips

/// Search's chips (decision 14): one scope (All, Films, TV, People), plus
/// "Playable now", "4K" and a decade, which narrow the titles.
struct SearchFilter: Hashable, Sendable {
    enum Scope: String, CaseIterable, Sendable {
        case all, films, shows, people

        var title: String {
            switch self {
            case .all: "All"
            case .films: "Films"
            case .shows: "TV"
            case .people: "People"
            }
        }
    }

    var scope: Scope = .all
    var playableNow = false
    var uhd = false
    /// The decade's first year (2010 for the 2010s); `Self.earlier` for before the first chip.
    /// No chip sets it any more: Years (one search for everything, question 6 A) replaced it.
    var decade: Int?
    /// From ▾: the IDs of the sources to ask (`SearchSource.id`); nil asks them all.
    var sources: Set<String>?

    // The chips Search and Explore share (design/mockups-explore-2026-12-11.html,
    // questions 3 A and 4 A): with words typed they narrow the results; with
    // none, any of the first five turns Explore's rows into a Discover grid.

    /// A TMDB film genre (shows match its TV equivalent).
    var genre: Int?
    /// ★ 6, 7, 8 or a custom minimum, against TMDB's own average (what the
    /// poster shows), not the weighted one recommendations use.
    var minRating: Double?
    /// From–to, both years included.
    var years: ClosedRange<Int>?
    var length: Length?
    /// The language it was made in, ISO 639-1.
    var language: String?
    var sort: Sort = .bestMatch

    enum Length: String, CaseIterable, Sendable {
        case short, medium, long

        var title: String {
            switch self {
            case .short: "Under 100 Minutes"
            case .medium: "100 to 140 Minutes"
            case .long: "Over 140 Minutes"
            }
        }

        /// Minutes, for TMDB's discover.
        var minutes: (min: Int?, max: Int?) {
            switch self {
            case .short: (nil, 99)
            case .medium: (100, 140)
            case .long: (141, nil)
            }
        }
    }

    enum Sort: String, CaseIterable, Sendable {
        case bestMatch, rating, popularity, newest

        var title: String {
            switch self {
            case .bestMatch: "Best Match"
            case .rating: "Rating"
            case .popularity: "Popularity"
            case .newest: "Newest"
            }
        }

        /// Explore has nothing to match: Best Match is Popularity there.
        var discover: DiscoverQuery.Sort {
            switch self {
            case .bestMatch, .popularity: .popularity
            case .rating: .rating
            case .newest: .newest
            }
        }
    }

    static let ratingPresets: [Double] = [6, 7, 8]
    static let customRatings: [Double] = Array(stride(from: 5.0, through: 9.0, by: 0.5))
    /// Discover's languages, beside Any: the most-watched ones TMDB lists.
    static let languages = ["en", "ko", "ja", "fr", "es", "hi", "de", "it", "zh", "sv", "da", "pt"]
    static let firstYear = 1920

    static func ratingTitle(_ r: Double?) -> String {
        guard let r else { return "★ Any" }
        return r == r.rounded() ? "★ \(Int(r))+" : "★ \(String(format: "%.1f", r))+"
    }

    static func yearsTitle(_ y: ClosedRange<Int>?) -> String {
        guard let y else { return "Years" }
        if y.lowerBound == y.upperBound { return "\(y.lowerBound)" }
        if y.lowerBound % 10 == 0, y.upperBound == y.lowerBound + 9 { return "\(y.lowerBound)s" }
        return "\(y.lowerBound)–\(y.upperBound)"
    }

    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized(with: Locale.current) ?? code
    }

    /// Any of Discover's filters (sort alone isn't one: it orders, it doesn't narrow).
    var discovers: Bool { genre != nil || minRating != nil || years != nil || length != nil || language != nil }

    /// The Discover query for one kind. Length only applies to films (TMDB's
    /// show runtime is an episode's).
    func discoverQuery(kind: TitleKind) -> DiscoverQuery {
        var q = DiscoverQuery(kind: kind, minRating: minRating, years: years, language: language, sort: sort.discover)
        if let genre {
            q.anyGenres = kind == .movie ? [genre]
                : GenreRowOrder.equivalents(genre, kind: .series).filter { GenreRowOrder.tvGenres.contains($0) }
        }
        if kind == .movie, let length { (q.minRuntime, q.maxRuntime) = length.minutes }
        return q
    }

    /// The kinds Discover asks for: Films, TV, or both for All.
    var discoverKinds: [TitleKind] {
        switch scope {
        case .films: [.movie]
        case .shows: [.series]
        case .all, .people: [.movie, .series]
        }
    }

    /// "Sci-Fi · ★ 7+ · 2010–2019 · by rating", over Discover's grid.
    func discoverSummary(genreNames: [Int: String]) -> String {
        var parts: [String] = []
        if let genre { parts.append(TopPicks.shortNames[genre] ?? genreNames[genre] ?? "") }
        if let minRating { parts.append(Self.ratingTitle(minRating)) }
        if let years { parts.append(Self.yearsTitle(years)) }
        if let length { parts.append(length.title) }
        if let language { parts.append(Self.languageName(language)) }
        parts.append(sort == .bestMatch ? "by popularity" : "by \(sort.title.lowercased())")
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Results in the chosen order. Best Match and Popularity keep the
    /// catalogue's (TMDB's search is already by relevance and popularity).
    func sorted(_ titles: [Title]) -> [Title] {
        switch sort {
        case .bestMatch, .popularity: titles
        case .rating:
            titles.enumerated().sorted { ($0.element.voteAverage ?? -1, -$0.offset) > ($1.element.voteAverage ?? -1, -$1.offset) }.map(\.element)
        case .newest:
            titles.enumerated().sorted { ($0.element.releaseDate ?? .distantPast, -$0.offset) > ($1.element.releaseDate ?? .distantPast, -$1.offset) }.map(\.element)
        }
    }

    /// Newest first; the last chip is everything before 1980.
    static let decades = [2020, 2010, 2000, 1990, 1980]
    static let earlier = 0

    static func decadeTitle(_ d: Int) -> String { d == earlier ? "Earlier" : "\(d)s" }

    /// Narrowing by availability or year leaves people out: they have neither.
    var includesPeople: Bool { (scope == .all || scope == .people) && !narrowsTitles }
    var includesTitles: Bool { scope != .people }
    var narrowsTitles: Bool { playableNow || uhd || decade != nil || genre != nil || minRating != nil || years != nil }
    /// "Playable now" and "4K" need to know what's downloaded, in the debrid cloud or found.
    var needsAvailability: Bool { playableNow || uhd }
    /// Any chip other than All is on: Search offers Clear Filters.
    var isNarrowed: Bool { self != SearchFilter() }

    func matches(_ t: Title, availability: SearchAvailability) -> Bool {
        switch scope {
        case .films: if t.kind != .movie { return false }
        case .shows: if t.kind != .series { return false }
        case .people: return false
        case .all: break
        }
        if playableNow, !availability.playable.contains(t.key) { return false }
        if uhd, !availability.uhd.contains(t.key) { return false }
        if let decade {
            guard let year = t.year else { return false }
            if decade == Self.earlier {
                if year >= Self.decades.last! { return false }
            } else if !(decade..<(decade + 10)).contains(year) {
                return false
            }
        }
        if let years {
            guard let year = t.year, years.contains(year) else { return false }
        }
        if let minRating {
            guard let average = t.voteAverage, average >= minRating else { return false }
        }
        if let genre {
            let accepted = Set([genre] + GenreRowOrder.equivalents(genre, kind: .series))
            guard !accepted.isDisjoint(with: t.genreIDs) else { return false }
        }
        return true
    }

    /// Sections for the query with the chips applied. The top result is picked
    /// from what's left, so "TV" never leads with a film.
    func sections(query: String, titles: [Title], people: [Person], availability: SearchAvailability) -> SearchSections {
        SearchSections.build(query: query,
                             titles: includesTitles ? sorted(titles.filter { matches($0, availability: availability) }) : [],
                             people: includesPeople ? people : [])
    }
}

/// A query that ends in a year ("dune 2021", "the thing (1982)"): the
/// catalog is searched for the words, and titles from that year lead.
struct SearchQuery: Equatable, Sendable {
    let text: String
    let year: Int?

    init(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var words = q.split(separator: " ")
        if words.count > 1, let last = words.last,
           let year = Int(last.trimmingCharacters(in: CharacterSet(charactersIn: "()"))),
           (1900...2100).contains(year) {
            words.removeLast()
            self.text = words.joined(separator: " ")
            self.year = year
        } else {
            self.text = q
            self.year = nil
        }
    }

    /// Titles from `year` first (keeping the catalog's order otherwise).
    func ranked(_ titles: [Title]) -> [Title] {
        guard let year else { return titles }
        let hits = titles.filter { $0.year == year }
        return hits + titles.filter { $0.year != year }
    }

    /// Your-library matching: the words, and the year when one was typed.
    func matches(_ t: Title) -> Bool {
        guard t.name.localizedStandardContains(text) else { return false }
        return year == nil || t.year == year
    }
}

/// Chips last for the app's run, per profile: the next search keeps them,
/// a relaunch starts from All.
@MainActor
enum SearchFilterMemory {
    private static var byProfile: [String: SearchFilter] = [:]
    static func filter(profile: String) -> SearchFilter { byProfile[profile] ?? SearchFilter() }
    static func set(_ filter: SearchFilter, profile: String) { byProfile[profile] = filter }
}

/// Which titles play right away or come in 4K, from what's known without
/// asking anyone: finished downloads, the debrid cloud, and releases the
/// add-ons found this session. Keyed by title (a show, not its episodes).
struct SearchAvailability: Equatable, Sendable {
    var playable: Set<MediaKey> = []
    var uhd: Set<MediaKey> = []

    /// - Parameters:
    ///   - downloads: finished downloads' keys and resolutions.
    ///   - cloud: debrid cloud files' keys and resolutions.
    ///   - offers: what add-on searches found, per movie or episode.
    static func make(downloads: [(MediaKey, String?)], cloud: [(MediaKey, String?)],
                     offers: [MediaKey: ReleaseOffer]) -> SearchAvailability {
        var out = SearchAvailability()
        for (key, resolution) in downloads + cloud {
            let title = key.seriesKey ?? key
            out.playable.insert(title)
            if isUHD(resolution) { out.uhd.insert(title) }
        }
        for (key, offer) in offers {
            let title = key.seriesKey ?? key
            if offer.instant { out.playable.insert(title) }
            if offer.uhd { out.uhd.insert(title) }
        }
        return out
    }

    static func isUHD(_ resolution: String?) -> Bool {
        guard let r = resolution?.lowercased() else { return false }
        return r.contains("2160") || r.contains("4k")
    }
}

extension AppModel {
    /// How long "Playable now" and "4K" wait for the debrid cloud's list.
    static let searchCloudLimit: TimeInterval = 4

    /// See `SearchAvailability`. The debrid cloud is only read when a service
    /// with a library is set up (and comes from its own cache when fresh),
    /// and only `includingCloud`: Search first shows what downloads and found
    /// releases say, then adds the cloud if it answers within `searchCloudLimit`.
    func searchAvailability(includingCloud: Bool = true) async -> SearchAvailability {
        let done = downloads.all().compactMap { r -> (MediaKey, String?)? in
            guard r.state == .completed, let key = r.mediaKey else { return nil }
            return (key, r.origin.resolution)
        }
        var cloud: [(MediaKey, String?)] = []
        if includingCloud, debridLibraryService != nil {
            let library = features.debridLibrary
            if let entries = await Deadline.value(within: Self.searchCloudLimit, { try? await library.library() }) {
                cloud = entries.compactMap { e in e.key.map { ($0, e.parsed.resolution) } }
            }
        }
        return SearchAvailability.make(downloads: done, cloud: cloud, offers: await addons.cachedOffers())
    }

    /// Whether "Playable now" has a debrid cloud to ask after the first answer.
    var searchHasCloud: Bool { debridLibraryService != nil }
}

// MARK: - Recent searches

/// A search you ran, with its top result's picture for the list.
struct RecentSearch: Codable, Hashable, Identifiable, Sendable {
    var query: String
    /// The top result's poster (or a person's portrait), once known.
    var artwork: Artwork?
    /// "Harbor Lights · Series", under the query.
    var detail: String?
    var id: String { query.lowercased() }
}

/// Settings › Privacy › Save Search History: off, nothing new is remembered
/// (what's there stays until cleared). One switch for the device.
enum SearchHistoryPreference {
    static let key = "bluebox.searchHistory.saves"
    static var saves: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}

/// Recent searches, newest first, at most `limit`. Each profile has its own (`ViewMemory`).
struct RecentSearches: Equatable, Sendable {
    static let limit = 10
    static let memoryKey = "recentSearches.v2"
    /// The old newline-separated list of queries.
    static let oldMemoryKey = "recentSearches"

    private(set) var items: [RecentSearch] = []

    init(_ items: [RecentSearch] = []) { self.items = Array(items.prefix(Self.limit)) }

    var isEmpty: Bool { items.isEmpty }

    /// Moves `query` to the top (one entry per query, whatever its case),
    /// keeping its picture unless a new one is given.
    mutating func add(_ query: String, artwork: Artwork? = nil, detail: String? = nil) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        let old = items.first { $0.query.caseInsensitiveCompare(q) == .orderedSame }
        items.removeAll { $0.query.caseInsensitiveCompare(q) == .orderedSame }
        items.insert(RecentSearch(query: q, artwork: artwork ?? old?.artwork, detail: detail ?? old?.detail), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
    }

    /// Gives an entry that has no picture yet its top result's, without moving it.
    @discardableResult
    mutating func fillArtwork(for query: String, artwork: Artwork?, detail: String?) -> Bool {
        guard let artwork, let i = items.firstIndex(where: { $0.query.caseInsensitiveCompare(query) == .orderedSame }),
              items[i].artwork == nil else { return false }
        items[i].artwork = artwork
        items[i].detail = detail
        return true
    }

    mutating func remove(_ query: String) {
        items.removeAll { $0.query.caseInsensitiveCompare(query) == .orderedSame }
    }

    mutating func removeAll() { items = [] }

    // Storage

    @MainActor
    static func load(profile: String) -> RecentSearches {
        if let json = ViewMemory.string(memoryKey, profile: profile),
           let items = try? JSONDecoder().decode([RecentSearch].self, from: Data(json.utf8)) {
            return RecentSearches(items)
        }
        // Before pictures: a newline-separated list, per profile; before that, one
        // list for everyone, which the default profile keeps.
        var old = ViewMemory.string(oldMemoryKey, profile: profile)
        let legacyKey = "bluebox.recentSearches"
        if old == nil, profile == Profile.defaultID, let legacy = UserDefaults.standard.string(forKey: legacyKey) {
            old = legacy
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
        guard let old else { return RecentSearches() }
        let migrated = RecentSearches(old.split(separator: "\n").map { RecentSearch(query: String($0)) })
        migrated.save(profile: profile)
        ViewMemory.set(nil as String?, oldMemoryKey, profile: profile)
        return migrated
    }

    @MainActor
    func save(profile: String) {
        let json = items.isEmpty ? nil : (try? JSONEncoder().encode(items)).map { String(decoding: $0, as: UTF8.self) }
        ViewMemory.set(json, Self.memoryKey, profile: profile)
    }
}

// MARK: - Chip

/// A filter chip: outlined when off, solid white with black text when on
/// (the mockups' `.chip.on`), so the choice reads without colour.
struct FilterChip: View {
    let title: String
    var systemImage: String?
    let selected: Bool
    /// Shows a ▾ (the chip opens a menu).
    var opensMenu = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ title: String, systemImage: String? = nil, selected: Bool, opensMenu: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.selected = selected; self.opensMenu = opensMenu
        self.action = action
    }

    var body: some View {
        Button(action: action) { FilterChipLabel(title: title, systemImage: systemImage, selected: selected, opensMenu: opensMenu, hovering: hovering) }
            .buttonStyle(PressableStyle())
            .tvRemoteAction("filter:\(title)", label: title) { action() }
            .onHover { hovering = $0 }
            .animation(Motion.hover, value: hovering)
            .animation(Motion.snappy(reduceMotion), value: selected)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The chip's look, also used as a `BlueboxMenu` label.
struct FilterChipLabel: View {
    let title: String
    var systemImage: String?
    let selected: Bool
    var opensMenu = false
    var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.caption2.weight(.bold)) }
            Text(ui: title).lineLimit(1)
            if opensMenu { Image(systemName: "chevron.down").font(.caption2.weight(.heavy)) }
        }
        // CategoryChip's look (Library, New & Hot), so a chosen chip reads the same everywhere.
        .font(.subheadline.weight(selected ? .semibold : .medium))
        .foregroundStyle(Palette.textPrimary)
        #if os(tvOS)
        .padding(.horizontal, 28)
        .frame(minHeight: 68)
        #else
        .padding(.horizontal, 14)
        .frame(minHeight: 34)
        #endif
        .background(selected ? Palette.brand.opacity(0.28) : (hovering ? Palette.glassFill : .clear), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).strokeBorder(selected ? Palette.brandBright.opacity(0.9) : .white.opacity(0.45), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
        .frame(minHeight: 44)
        .fixedSize()
    }
}

/// Chips in one line that scroll sideways, past the page's inset to the edge.
struct ChipRow<Content: View>: View {
    let inset: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Spacing.chipGap) { content }
                .padding(.horizontal, inset)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }
}

/// A hairline between groups of chips.
struct ChipDivider: View {
    var body: some View {
        Rectangle().fill(Palette.separator).frame(width: 1, height: 18).padding(.horizontal, 3).accessibilityHidden(true)
    }
}
