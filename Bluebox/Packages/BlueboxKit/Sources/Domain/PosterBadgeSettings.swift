import Foundation

/// How rating badges appear on poster cards in the UI.
///
/// RPDB poster URLs are resolved strictly in the UI poster view layer and are
/// never written to `Title.poster` or system snapshots.
public enum PosterBadgeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Standard clean posters with no rating overlay.
    case off
    /// Compact top-right score badge rendered natively from catalog ratings.
    case native
    /// Rating Poster Database (RPDB) artwork with baked-in ratings, falling back
    /// to standard posters when unavailable.
    case rpdb

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: "Off"
        case .native: "Native Badges"
        case .rpdb: "RPDB"
        }
    }
}
