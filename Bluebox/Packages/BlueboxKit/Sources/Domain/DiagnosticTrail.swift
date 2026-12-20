import Foundation

/// The shareable trail accepts only fixed vocabulary and numbers. In particular
/// it never stores error descriptions, command payloads, URLs or title IDs.
public final class DiagnosticTrail: @unchecked Sendable {
    public enum Area: String, Codable, Sendable {
        case app, network, sources, playback, subtitles, remote, sync, downloads
    }
    public enum Step: String, Codable, Sendable {
        case launch, ready, request, retry, resolve, lookup, open, playing, waiting, paused, ended
        case recover, switchRelease, resumePrevious, search, download, connect, joined, stopped
        case local, relay, acknowledge, sync, save, refresh, decode
    }
    public enum Result: String, Codable, Sendable {
        case started, ok, empty, cancelled, offline, timeout, unauthorized, expired, unavailable
        case invalid, missing, unsupported, decode, quota, storage, failed, disconnected, dns, tls
        public var isError: Bool {
            switch self {
            case .started, .ok, .empty, .cancelled: false
            default: true
            }
        }

        public static func classify(_ error: Error) -> Self {
            if let source = error as? SourceError {
                switch source {
                case .unauthorized: return .unauthorized
                case .timedOut: return .timeout
                case .expired: return .expired
                case .unsupportedFormat, .capabilityUnavailable: return .unsupported
                case .invalidConfiguration, .notConfigured: return .invalid
                case .notFound: return .missing
                case .unreachable: return .unavailable
                case .cancelled: return .cancelled
                }
            }
            if error is CancellationError { return .cancelled }
            if error is DecodingError { return .decode }
            guard let url = error as? URLError else { return .failed }
            switch url.code {
            case .timedOut: return .timeout
            case .notConnectedToInternet: return .offline
            case .networkConnectionLost: return .disconnected
            case .dnsLookupFailed, .cannotFindHost: return .dns
            case .cannotConnectToHost: return .unavailable
            case .secureConnectionFailed, .serverCertificateUntrusted: return .tls
            case .cancelled: return .cancelled
            default: return .failed
            }
        }
    }
    public enum Site: String, Codable, Sendable {
        case openSubtitles, podnapisi, subdl, jellyfin, addon
    }
    public struct Entry: Codable, Sendable {
        public let date: Date
        public let area: Area
        let step: Step
        public let result: Result
        let operation: UInt32?
        let elapsed: Int?
        let count: Int?
        let code: Int?
        let site: Site?
        let source: SourceKind?
        public var message: String {
            var fields = [step.rawValue, result.rawValue]
            if let operation { fields.append("#\(String(operation, radix: 16))") }
            if let site { fields.append(site.rawValue) }
            if let source { fields.append(source.rawValue) }
            if let elapsed { fields.append("\(elapsed)ms") }
            if let count { fields.append("count=\(count)") }
            if let code { fields.append("code=\(code)") }
            return fields.joined(separator: " ")
        }
    }

    public static let shared = DiagnosticTrail()
    private let queue = DispatchQueue(label: "bluebox.diagnostics", qos: .utility)
    private var entries: [Entry] = []
    private var file: URL?
    private var scheduled = false
    private static let limit = 240

    public init() {}

    public static func operation() -> UInt32 { .random(in: 1 ... .max) }

    /// Enable disk history only in the running app. Tests use an isolated file.
    public func start(at url: URL = URL.cachesDirectory.appending(path: "Bluebox/Diagnostics-v1.json")) {
        queue.async {
            guard self.file == nil else { return }
            self.file = url
            if let data = try? Data(contentsOf: url), data.count <= 256_000,
               let saved = try? JSONDecoder().decode([Entry].self, from: data) {
                self.entries.insert(contentsOf: saved.suffix(Self.limit), at: 0)
            }
            self.append(Entry(date: .now, area: .app, step: .launch, result: .started, operation: nil,
                              elapsed: nil, count: nil, code: nil, site: nil, source: nil))
        }
    }

    public func record(_ area: Area, _ step: Step, _ result: Result, operation: UInt32? = nil,
                       since: ContinuousClock.Instant? = nil, count: Int? = nil, code: Int? = nil,
                       site: Site? = nil, source: SourceKind? = nil) {
        let elapsed = since.map { start in
            let d = start.duration(to: .now).components
            return Int(d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000)
        }
        let entry = Entry(date: .now, area: area, step: step, result: result, operation: operation,
                          elapsed: elapsed, count: count, code: code, site: site, source: source)
        queue.async { self.append(entry) }
    }

    private func append(_ entry: Entry) {
        entries.append(entry)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        guard file != nil, !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(500)) {
            self.scheduled = false
            self.persist()
        }
    }

    private func persist() {
        guard let file else { return }
        entries.removeAll { $0.date < Date.now.addingTimeInterval(-86400) }
        guard !entries.isEmpty else { try? FileManager.default.removeItem(at: file); return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
        } catch { Log.persistence.error("Could not save diagnostic history") }
    }

    public func snapshot() -> [Entry] {
        queue.sync { entries.filter { $0.date >= Date.now.addingTimeInterval(-86400) } }
    }

    public func flush() { queue.sync { persist() } }
    public func clear() {
        queue.sync {
            entries.removeAll()
            if let file { try? FileManager.default.removeItem(at: file) }
        }
    }
}
