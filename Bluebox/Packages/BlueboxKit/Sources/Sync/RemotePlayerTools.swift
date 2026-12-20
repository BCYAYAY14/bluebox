import Foundation

/// The only player panels the phone can ask the host to show.
public enum RemotePlayerPanel: String, Codable, Sendable, Hashable {
    case tracks, speed, tools, close
}

public struct RemotePlayerCommand: Codable, Hashable, Sendable {
    public enum Change: String, Codable, Hashable, Sendable { case earlier, later, reset }
    public enum Action: Codable, Hashable, Sendable {
        case panel(RemotePlayerPanel)
        case timing(Change)
        case search
        case preview(UUID)
        case apply(UUID)
        case releases
        case switchRelease(UUID)
        case clear(UUID)
    }
    public let session: UUID
    public let action: Action
    public init(session: UUID, action: Action) { self.session = session; self.action = action }
}

/// Only short presentation labels and host-issued, per-stream handles cross
/// the wire. A choice can't carry a stream, file URL or add-on configuration.
public struct RemotePlayerTools: Codable, Hashable, Sendable {
    public struct Choice: Identifiable, Codable, Hashable, Sendable {
        public let id: UUID
        public let label: String
        public let detail: String
        public init(id: UUID = UUID(), label: String, detail: String) {
            self.id = id; self.label = label; self.detail = detail
        }
    }

    public enum Page: String, Codable, Hashable, Sendable { case subtitles, releases }
    public enum Status: String, Codable, Hashable, Sendable { case loading, ready, failed, previewing, previewFailed, switching }
    public struct Results: Codable, Hashable, Sendable, Identifiable {
        public let id: UUID
        public let page: Page
        public var status: Status = .loading
        public var choices: [Choice] = []
        public var preview: Choice?
        public var current: String?
        public var recommendation: String?
        public var failedSites: [String] = []
        public init(page: Page) { self.id = UUID(); self.page = page }
    }

    public let session: UUID
    public var canSearch = false
    public var canCompare = false
    public var canShowPanels = false
    public var offset: Double?
    public var results: Results?
    public init(session: UUID = UUID()) { self.session = session }
}
