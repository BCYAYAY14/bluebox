import Foundation

/// Stable identifier for a row on Home: built-in shelves, Stremio add-on catalogs,
/// or external lists (MDBList, Trakt) ready for Feature 2.2 to plug straight in.
public enum HomeRowID: Codable, Hashable, Identifiable, Sendable {
    case continueWatching
    case myList
    case topPicks
    case newEpisodes
    case readyToPlay
    case top10
    case becauseYouWatched
    case genres
    case addonCatalog(addonID: String, catalogID: String)
    case mdblist(id: String)
    case traktList(id: String)

    public var id: String {
        switch self {
        case .continueWatching: "continueWatching"
        case .myList: "myList"
        case .topPicks: "topPicks"
        case .newEpisodes: "newEpisodes"
        case .readyToPlay: "readyToPlay"
        case .top10: "top10"
        case .becauseYouWatched: "becauseYouWatched"
        case .genres: "genres"
        case .addonCatalog(let addonID, let catalogID): "addon:\(addonID):\(catalogID)"
        case .mdblist(let id): "mdblist:\(id)"
        case .traktList(let id): "trakt:\(id)"
        }
    }

    public var isBuiltIn: Bool {
        switch self {
        case .continueWatching, .myList, .topPicks, .newEpisodes, .readyToPlay, .top10, .becauseYouWatched, .genres:
            true
        case .addonCatalog, .mdblist, .traktList:
            false
        }
    }

    public var isAddonCatalog: Bool {
        if case .addonCatalog = self { return true }
        return false
    }

    public var isExternalList: Bool {
        switch self {
        case .mdblist, .traktList: true
        default: false
        }
    }

    /// Add-on catalogs and external lists can be given a custom title inline.
    public var supportsCustomTitle: Bool { !isBuiltIn }

    public var defaultTitle: String {
        switch self {
        case .continueWatching: "Continue Watching"
        case .myList: "My List"
        case .topPicks: "Top Picks"
        case .newEpisodes: "New Episodes"
        case .readyToPlay: "Ready to Play"
        case .top10: "Top 10 & Trending"
        case .becauseYouWatched: "Because You Watched"
        case .genres: "Genres"
        case .addonCatalog(_, let catalogID): catalogID
        case .mdblist(let id): "MDBList \(id)"
        case .traktList(let id): "Trakt List \(id)"
        }
    }

    public var symbolName: String {
        switch self {
        case .continueWatching: "play.circle"
        case .myList: "bookmark"
        case .topPicks: "sparkles"
        case .newEpisodes: "bell.badge"
        case .readyToPlay: "externaldrive"
        case .top10: "flame"
        case .becauseYouWatched: "hand.thumbsup"
        case .genres: "square.grid.2x2"
        case .addonCatalog: "puzzlepiece.extension"
        case .mdblist: "list.star"
        case .traktList: "list.bullet.rectangle"
        }
    }

    /// Short source badge for non-built-in rows.
    public var kindBadge: String? {
        switch self {
        case .addonCatalog: "Add-on"
        case .mdblist: "MDBList"
        case .traktList: "Trakt"
        default: nil
        }
    }
}

/// Configuration for a single row on Home: its identity, optional custom title,
/// and whether it is visible.
public struct HomeRowDescriptor: Codable, Hashable, Identifiable, Sendable {
    public let id: HomeRowID
    public var customTitle: String?
    public var isVisible: Bool

    public init(id: HomeRowID, customTitle: String? = nil, isVisible: Bool = true) {
        self.id = id
        self.customTitle = customTitle
        self.isVisible = isVisible
    }

    /// Trimmed custom title, or nil when unset or whitespace-only.
    public var trimmedCustomTitle: String? {
        guard let raw = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    /// Title to show: the user's custom title when set, otherwise `fallback` or the row's default title.
    public func displayTitle(fallback: String? = nil) -> String {
        trimmedCustomTitle ?? fallback ?? id.defaultTitle
    }
}

/// Ordered per-profile Home screen row configuration.
public struct HomeLayoutConfig: Codable, Hashable, Sendable {
    public var rows: [HomeRowDescriptor]

    public init(rows: [HomeRowDescriptor]) {
        self.rows = rows
    }

    /// Default order for built-in Home rows.
    public static let builtInOrder: [HomeRowID] = [
        .continueWatching,
        .readyToPlay,
        .myList,
        .topPicks,
        .newEpisodes,
        .top10,
        .becauseYouWatched,
        .genres,
    ]

    public static func defaultConfig() -> HomeLayoutConfig {
        HomeLayoutConfig(rows: builtInOrder.map { HomeRowDescriptor(id: $0) })
    }

    /// Reconciles this layout against the currently available add-on catalogs and
    /// external lists:
    /// - Preserves user order, visibility (`isVisible`), and `customTitle` for existing rows.
    /// - Prunes add-on catalogs and external lists that are no longer available.
    /// - Appends any missing built-in rows (e.g. from app updates) and newly installed
    ///   add-on catalogs or external lists at the end with `isVisible = true`.
    public func reconciled(
        availableAddons: [HomeRowID] = [],
        availableExternalLists: [HomeRowID] = []
    ) -> HomeLayoutConfig {
        let validAddons = Set(availableAddons.filter(\.isAddonCatalog))
        let validExternal = Set(availableExternalLists.filter(\.isExternalList))

        var result: [HomeRowDescriptor] = []
        var seen = Set<HomeRowID>()

        for descriptor in rows {
            guard seen.insert(descriptor.id).inserted else { continue }
            switch descriptor.id {
            case .addonCatalog:
                guard validAddons.contains(descriptor.id) else { continue }
                result.append(descriptor)
            case .mdblist, .traktList:
                guard validExternal.contains(descriptor.id) else { continue }
                result.append(descriptor)
            default:
                result.append(descriptor)
            }
        }

        for builtIn in Self.builtInOrder where seen.insert(builtIn).inserted {
            result.append(HomeRowDescriptor(id: builtIn))
        }

        for addonID in availableAddons where addonID.isAddonCatalog && seen.insert(addonID).inserted {
            result.append(HomeRowDescriptor(id: addonID))
        }

        for listID in availableExternalLists where listID.isExternalList && seen.insert(listID).inserted {
            result.append(HomeRowDescriptor(id: listID))
        }

        return HomeLayoutConfig(rows: result)
    }

    // MARK: - Queries

    public func descriptor(for id: HomeRowID) -> HomeRowDescriptor? {
        rows.first { $0.id == id }
    }

    public func isVisible(_ id: HomeRowID) -> Bool {
        descriptor(for: id)?.isVisible ?? true
    }

    // MARK: - Mutations

    public mutating func setVisible(_ visible: Bool, for id: HomeRowID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].isVisible = visible
    }

    public mutating func setCustomTitle(_ title: String?, for id: HomeRowID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        rows[index].customTitle = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// Moves a single row up (`direction < 0`) or down (`direction > 0`) by one step.
    @discardableResult
    public mutating func moveRow(id: HomeRowID, direction: Int) -> Bool {
        guard direction != 0, let from = rows.firstIndex(where: { $0.id == id }) else { return false }
        let to = from + (direction < 0 ? -1 : 1)
        guard rows.indices.contains(to) else { return false }
        rows.swapAt(from, to)
        return true
    }

    /// Moves the row with `sourceID` to the position of `targetID` (for drag-and-drop).
    @discardableResult
    public mutating func moveRow(id sourceID: HomeRowID, to targetID: HomeRowID) -> Bool {
        guard sourceID != targetID,
              let from = rows.firstIndex(where: { $0.id == sourceID }),
              let to = rows.firstIndex(where: { $0.id == targetID })
        else { return false }
        let item = rows.remove(at: from)
        rows.insert(item, at: to)
        return true
    }

    /// Pure-Foundation equivalent of SwiftUI's `Array.move(fromOffsets:toOffset:)`.
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let validIndices = source.filter { rows.indices.contains($0) }.sorted()
        guard !validIndices.isEmpty else { return }
        let moving = validIndices.map { rows[$0] }
        let removedBeforeDestination = validIndices.filter { $0 < destination }.count
        for index in validIndices.reversed() {
            rows.remove(at: index)
        }
        let target = max(0, min(destination - removedBeforeDestination, rows.count))
        rows.insert(contentsOf: moving, at: target)
    }
}
