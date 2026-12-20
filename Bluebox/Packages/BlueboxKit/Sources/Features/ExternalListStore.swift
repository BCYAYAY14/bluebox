import Domain
import Foundation
import Metadata
import Observation
import Persistence
import Sync

/// Which external service an external list comes from.
public enum ExternalListSource: String, Codable, Hashable, Sendable {
    case mdblist
    case trakt

    public var badgeTitle: String {
        switch self {
        case .mdblist: "MDBList"
        case .trakt: "Trakt"
        }
    }
}

/// A pinned MDBList or Trakt custom list that can appear as a row on Home and
/// be browsed under My Library › Lists.
public struct PinnedExternalList: Codable, Hashable, Identifiable, Sendable {
    /// Canonical HomeRowID string (`mdblist:<id>` or `trakt:<owner>/<slug>`).
    public let id: String
    /// Provider-specific list identifier (numeric ID or `user/slug` for MDBList;
    /// `owner/slug` for Trakt).
    public let listID: String
    public let source: ExternalListSource
    public var title: String
    public var owner: String?
    public var slug: String?
    public var url: String?
    public var itemCount: Int?

    public init(
        listID: String,
        source: ExternalListSource,
        title: String,
        owner: String? = nil,
        slug: String? = nil,
        url: String? = nil,
        itemCount: Int? = nil
    ) {
        self.listID = listID
        self.source = source
        self.title = title
        self.owner = owner
        self.slug = slug
        self.url = url
        self.itemCount = itemCount
        switch source {
        case .mdblist:
            self.id = HomeRowID.mdblist(id: listID).id
        case .trakt:
            self.id = HomeRowID.traktList(id: listID).id
        }
    }

    public var homeRowID: HomeRowID {
        switch source {
        case .mdblist: .mdblist(id: listID)
        case .trakt: .traktList(id: listID)
        }
    }

    /// Parses the MDBList reference for fetching items.
    public var mdblistReference: MDBListReference? {
        guard source == .mdblist else { return nil }
        if let ref = MDBListReference.parse(listID) { return ref }
        if let url, let ref = MDBListReference.parse(url) { return ref }
        if let owner, let slug, !owner.isEmpty, !slug.isEmpty {
            return .userSlug(username: owner, slug: slug)
        }
        return nil
    }

    /// `(user, listSlugOrID)` pair for fetching Trakt list items.
    public var traktCoordinates: (user: String, listID: String)? {
        guard source == .trakt else { return nil }
        if let owner, !owner.isEmpty, let slug, !slug.isEmpty {
            return (owner, slug)
        }
        let parts = listID.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
            return (parts[0], parts[1])
        }
        return nil
    }

    public static func from(_ summary: MDBListSummary) -> PinnedExternalList {
        PinnedExternalList(
            listID: summary.reference.listID,
            source: .mdblist,
            title: summary.name,
            owner: summary.owner,
            slug: summary.slug,
            url: summary.url?.absoluteString ?? summary.reference.webURL.absoluteString,
            itemCount: summary.itemCount
        )
    }

    public static func from(_ ref: MDBListReference, title: String? = nil) -> PinnedExternalList {
        let owner: String?
        let slug: String?
        switch ref {
        case .id:
            owner = nil; slug = nil
        case .userSlug(let u, let s):
            owner = u; slug = s
        }
        return PinnedExternalList(
            listID: ref.listID,
            source: .mdblist,
            title: title ?? ref.fallbackTitle,
            owner: owner,
            slug: slug,
            url: ref.webURL.absoluteString
        )
    }

    public static func from(_ list: TraktExternalList) -> PinnedExternalList {
        PinnedExternalList(
            listID: list.id,
            source: .trakt,
            title: list.name,
            owner: list.owner,
            slug: list.slug,
            url: list.webURL?.absoluteString,
            itemCount: list.itemCount
        )
    }
}

/// Persists pinned MDBList & Trakt custom lists in `PreferencesStore` (synced
/// across devices via `SettingsSync`) and feeds them into `HomeLayoutConfig`.
@Observable
@MainActor
public final class ExternalListStore {
    public private(set) var pinned: [PinnedExternalList] = []
    /// Bumped whenever pinned lists change, so Home and Library refresh.
    public private(set) var revision = 0

    @ObservationIgnored private let prefs: PreferencesStore

    public init(prefs: PreferencesStore) {
        self.prefs = prefs
        self.pinned = prefs.value([PinnedExternalList].self, for: PreferenceKey.externalLists) ?? []
    }

    public var homeRowIDs: [HomeRowID] {
        pinned.map(\.homeRowID)
    }

    public var homeRowTitles: [HomeRowID: String] {
        Dictionary(
            pinned.map { ($0.homeRowID, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    public func isPinned(_ homeRowID: HomeRowID) -> Bool {
        pinned.contains { $0.homeRowID == homeRowID }
    }

    public func list(for homeRowID: HomeRowID) -> PinnedExternalList? {
        pinned.first { $0.homeRowID == homeRowID }
    }

    public func pinnedLists(for source: ExternalListSource) -> [PinnedExternalList] {
        pinned.filter { $0.source == source }
    }

    public func pin(_ list: PinnedExternalList) {
        if let index = pinned.firstIndex(where: { $0.id == list.id }) {
            pinned[index] = list
        } else {
            pinned.append(list)
        }
        save()
    }

    public func unpin(id: String) {
        let before = pinned.count
        pinned.removeAll { $0.id == id }
        if pinned.count != before { save() }
    }

    public func unpin(_ homeRowID: HomeRowID) {
        unpin(id: homeRowID.id)
    }

    public func togglePin(_ list: PinnedExternalList) {
        if isPinned(list.homeRowID) {
            unpin(list.homeRowID)
        } else {
            pin(list)
        }
    }

    public func reloadFromPreferences() {
        let next = prefs.value([PinnedExternalList].self, for: PreferenceKey.externalLists) ?? []
        if next != pinned {
            pinned = next
            revision += 1
        }
    }

    private func save() {
        prefs.set(pinned, for: PreferenceKey.externalLists)
        revision += 1
    }
}

/// Reads items for pinned MDBList and Trakt custom lists, bridging IDs when
/// TMDB is active, caching via `CachedMetadataProvider`, and enforcing the
/// active profile's maturity `ContentFilter`.
struct ExternalListReader: Sendable {
    static let rowLength = 20

    let mdblist: MDBListClient
    let fetchTraktItems: @Sendable (String, String, Int?) async throws -> [TraktExternalListItem]
    let preferTMDB: Bool
    let bridge: CatalogKeyBridge?
    let cache: CachedMetadataProvider?
    let contentFilter: ContentFilter?

    func titles(for list: PinnedExternalList, limit: Int? = nil) async throws -> [Title] {
        switch list.source {
        case .mdblist:
            guard let ref = list.mdblistReference else { throw MetadataError.notFound }
            let resolved = try await mdblist.resolvedTitles(
                for: ref,
                limit: limit,
                preferTMDB: preferTMDB,
                bridge: bridge,
                cache: cache,
                contentFilter: contentFilter
            )
            return await enrichMissingPosters(resolved)

        case .trakt:
            guard let coords = list.traktCoordinates else { throw MetadataError.notFound }
            let fetchLimit = limit.map { $0 * 2 }
            let cacheKey = "trakt-list:\(coords.user)/\(coords.listID):\(fetchLimit ?? 0)"
            let fetchTraktItems = fetchTraktItems
            let rawItems: [TraktExternalListItem]
            if let cache {
                rawItems = try await cache.cached(cacheKey) {
                    try await fetchTraktItems(coords.user, coords.listID, fetchLimit)
                }
            } else {
                rawItems = try await fetchTraktItems(coords.user, coords.listID, fetchLimit)
            }

            var titles = rawItems.compactMap { $0.toTitle(preferTMDB: preferTMDB) }
            if preferTMDB, let bridge {
                titles = await concurrentMap(titles, limit: 6) { t in
                    guard t.key.imdbID != nil, let key = await bridge.key(for: t.key, toTMDB: true) else { return t }
                    return Title(
                        key: key, kind: t.kind, name: t.name, overview: t.overview,
                        releaseDate: t.releaseDate, genreIDs: t.genreIDs,
                        voteAverage: t.voteAverage, voteCount: t.voteCount,
                        poster: t.poster, backdrop: t.backdrop
                    )
                }
            }

            var seen = Set<MediaKey>()
            titles = titles.filter { seen.insert($0.key).inserted }
            titles = await enrichMissingPosters(titles)

            if let cache {
                titles = cache.allowed(titles)
                if let contentFilter, cache.contentFilter == nil {
                    titles = titles.filter { contentFilter.allows($0, certification: cache.certification(for: $0.key)) }
                }
            } else if let contentFilter {
                titles = titles.filter { contentFilter.allows($0, certification: nil) }
            }

            if let limit, limit > 0 {
                return Array(titles.prefix(limit))
            }
            return titles
        }
    }

    /// Trakt (and some MDBList) list items don't include poster artwork. Enrich
    /// them from `CachedMetadataProvider` (cached in memory & on disk) so Home
    /// shelves display real posters and learn certifications for maturity limits.
    private func enrichMissingPosters(_ titles: [Title]) async -> [Title] {
        guard let cache else { return titles }
        return await concurrentMap(titles, limit: 6) { title in
            guard title.poster == nil else { return title }
            if let detail = try? await cache.detail(for: title.key) {
                return detail.title
            }
            return title
        }
    }
}
