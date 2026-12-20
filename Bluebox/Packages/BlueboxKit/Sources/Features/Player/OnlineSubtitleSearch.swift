import Addons
import Domain
import Foundation
import Metadata
import Subtitles

struct SubtitleProvider: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let site: SubtitleSite

    init(id: String, name: String, site: SubtitleSite) {
        self.id = id
        self.name = name
        self.site = site
    }

    init(site: SubtitleSite) {
        self.init(id: site.rawValue, name: site.title, site: site)
    }

    func file(_ row: AddonSubtitle, episode: (season: Int, episode: Int)?, profile: String, origin: String) -> OnlineSubtitle {
        let lang = SubtitleFileName(row.lang).languageCode ?? AppModel.normalizedLanguage(row.lang)
        let label = row.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ext = row.url.pathExtension.lowercased()
        return OnlineSubtitle(site: .addon, source: .url(row.url, headers: [:]),
                              language: lang, release: label.isEmpty ? row.lang : label,
                              hearingImpaired: SubtitleFileName(label).isSDH, episode: episode,
                              format: SubtitleFileName.extensions.contains(ext) ? ext : "srt", providerName: name,
                              addonScope: .init(installation: id, profile: profile, origin: origin))
    }
}

enum SubtitleLookupError: Error, Equatable, Sendable {
    case missingTitle, offline, unavailable, limit, account

    static func diagnosis(_ error: Error) -> DiagnosticTrail.Result {
        switch Self(error) {
        case .missingTitle: return .missing
        case .offline: return .offline
        case .account: return .unauthorized
        case .limit: return .quota
        case .unavailable: return error as? AddonError == .timedOut ? .timeout : .classify(error)
        }
    }

    init(_ error: any Error) {
        switch error {
        case let known as SubtitleLookupError: self = known
        case SubtitleSearchError.offline: self = .offline
        case SubtitleSearchError.quotaExceeded, SubtitleSearchError.server(429), AddonError.badStatus(429): self = .limit
        case SubtitleSearchError.unauthorized, SubtitleSearchError.missingKey, AddonError.badStatus(401): self = .account
        default: self = .unavailable
        }
    }

    var message: String {
        switch self {
        case .missingTitle: "No matching title"
        case .offline: "Offline"
        case .unavailable: "Unavailable"
        case .limit: "Download limit reached"
        case .account: "Check your account"
        }
    }
}

struct SubtitleReply: Sendable {
    let provider: SubtitleProvider
    let results: [OnlineSubtitle]
    let failure: SubtitleLookupError?

    init(provider: SubtitleProvider, results: [OnlineSubtitle] = [], failure: SubtitleLookupError? = nil) {
        self.provider = provider
        self.results = results
        self.failure = failure
    }
}

struct SubtitleSearchProgress {
    let providers: [SubtitleProvider]
    private(set) var pending: [SubtitleProvider]
    private(set) var failures: [String: SubtitleLookupError] = [:]
    private(set) var results: [OnlineSubtitle] = []
    private(set) var languages: [String] = []
    private var seen = Set<String>()

    init(_ providers: [SubtitleProvider] = []) {
        self.providers = providers
        pending = providers
    }

    /// Rank within each arriving set. Appending it leaves a button under the
    /// pointer or the remote in place, even if another provider is faster.
    mutating func receive(_ reply: SubtitleReply, release: String?, languages preferred: [String]) {
        guard let i = pending.firstIndex(of: reply.provider) else { return }
        pending.remove(at: i)
        failures[reply.provider.id] = reply.failure
        for file in SubtitleSearchMerge.merge([reply.results], release: release, languages: preferred) {
            guard seen.insert(file.id).inserted else { continue }
            results.append(file)
            if let language = file.language.map(AppModel.normalizedLanguage), !languages.contains(language) {
                languages.append(language)
            }
        }
    }

    mutating func retry(_ provider: SubtitleProvider) {
        if failures.removeValue(forKey: provider.id) != nil { pending.append(provider) }
    }

    func filtered(language: String?, filter: String, sdh: Bool) -> [OnlineSubtitle] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return results.filter { row in
            if let language, row.language.map({ AppModel.sameLanguage($0, language) }) != true { return false }
            if sdh && !row.hearingImpaired { return false }
            return query.isEmpty || row.release.localizedCaseInsensitiveContains(query)
        }
    }
}

/// A successful HTTP response can still contain a login page, a quota
/// message or an empty file. Check the bytes with the playback parser.
enum SubtitlePayload {
    nonisolated static func verifiedFormat(_ data: Data, hint: String) async throws -> String {
        guard !data.isEmpty, data.count < 20_000_000 else { throw SubtitleSearchError.decoding }
        let prefix = String(decoding: data.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))).lowercased()
        guard !prefix.hasPrefix("<html"), !prefix.hasPrefix("<!doctype html") else { throw SubtitleSearchError.decoding }
        let preferred = prefix.hasPrefix("webvtt") ? SubtitleFormat.webVTT : SubtitleFormat(fileExtension: hint) ?? .srt
        // Some direct links have no extension and archives can be mislabelled.
        for format in [preferred] + SubtitleFormat.allCases.filter({ $0 != preferred }) {
            try Task.checkCancellation()
            if let timeline = try? SubtitleParser.parse(data, format: format),
               timeline.cues.contains(where: { $0.end > $0.start && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return format == .ass && hint.lowercased() == "ssa" ? "ssa" : format.rawValue
            }
        }
        throw SubtitleSearchError.decoding
    }

    nonisolated static func isPlayable(_ url: URL) async -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size < 20_000_000,
              let data = try? Data(contentsOf: url),
              let actual = try? await verifiedFormat(data, hint: url.pathExtension) else { return false }
        return SubtitleFormat(fileExtension: actual) == SubtitleFormat(fileExtension: url.pathExtension)
    }

    nonisolated static func validCache(in urls: [URL]) async -> URL? {
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            if await isPlayable(url) { return url }
            // Leave invalid entries untouched until an atomic write replaces
            // them. Another search could have refreshed the same path.
        }
        return nil
    }
}

struct SubtitlePreview: Sendable {
    let file: OnlineSubtitle
    let url: URL
    let timeline: SubtitleTimeline

    nonisolated static func read(_ file: OnlineSubtitle, url: URL) async throws -> Self {
        guard let format = SubtitleFormat(fileExtension: url.pathExtension) else { throw SubtitleError.unsupportedFormat(url.pathExtension) }
        let timeline = try SubtitleParser.parse(Data(contentsOf: url), format: format)
        guard !timeline.cues.isEmpty else { throw SubtitleError.empty }
        return Self(file: file, url: url, timeline: timeline)
    }

    /// Show the current line, or the nearer of the last line and the next.
    /// Timestamps let the viewer distinguish a nearby cue from a timed one.
    func cue(at position: TimeInterval) -> SubtitleCue? {
        if let playing = timeline.cues(at: position).first { return playing }
        return timeline.cues(near: position, offset: .init(), before: 1, after: 1).min {
            min(abs($0.end - position), abs($0.start - position)) < min(abs($1.end - position), abs($1.start - position))
        }
    }
}
