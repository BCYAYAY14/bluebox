import Domain
import Foundation
import os

/// Rating Poster Database (ratingposterdb.com) poster resolver.
///
/// Builds RPDB poster URLs for IMDb or TMDB titles and falls back gracefully to
/// standard TMDB/Cinemeta poster URLs on HTTP 404/403/429 or transport errors.
///
/// **Security:** RPDB embeds the user's API key in the URL path. Resolve RPDB
/// URLs strictly in the UI poster view layer — never store them on
/// `Title.poster` or return them from `MetadataProvider.imageURL` /
/// `AppModel.imageURL`, which feed unencrypted system snapshots.
public actor RPDBService {
    public static let host = "api.ratingposterdb.com"
    public static let redactedPlaceholder = "<redacted>"

    private static let logger = Logger(subsystem: Log.subsystem, category: "rpdb")
    private static let validationIMDbID = "tt0133093"

    private nonisolated let apiKey: String
    private let http: any HTTPClient

    private enum ProbeState: Sendable {
        case available(URL)
        case unavailable
    }

    private var cache: [String: ProbeState] = [:]

    public init(apiKey: String, http: any HTTPClient = URLSessionHTTPClient()) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.http = http
    }

    // MARK: - URL Building

    /// Builds an RPDB poster URL using IMDb ID when available, otherwise TMDB ID.
    /// Returns `nil` if the API key is empty or the title has neither ID.
    public nonisolated func posterURL(for key: MediaKey, kind: TitleKind, imdbID: String? = nil) -> URL? {
        Self.posterURL(apiKey: apiKey, key: key, kind: kind, imdbID: imdbID)
    }

    /// Convenience overload for a `Title` without mutating `title.poster`.
    public nonisolated func posterURL(for title: Title, imdbID: String? = nil) -> URL? {
        Self.posterURL(apiKey: apiKey, key: title.key, kind: title.kind, imdbID: imdbID)
    }

    /// Pure URL builder: prefers IMDb (`imdb/poster-default/<imdbID>.jpg`),
    /// falling back to TMDB (`tmdb/poster-default/<movie|series>-<id>.jpg`).
    public static func posterURL(apiKey: String, key: MediaKey, kind: TitleKind, imdbID: String? = nil) -> URL? {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty,
              let encodedKey = trimmedKey.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }

        if let rawIMDb = imdbID ?? key.imdbID {
            let trimmedIMDb = rawIMDb.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedIMDb.isEmpty,
               let encodedIMDb = trimmedIMDb.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
                return URL(string: "https://\(host)/\(encodedKey)/imdb/poster-default/\(encodedIMDb).jpg")
            }
        }

        if let tmdbID = key.tmdbID {
            let mediaType = kind == .movie ? "movie" : "series"
            return URL(string: "https://\(host)/\(encodedKey)/tmdb/poster-default/\(mediaType)-\(tmdbID).jpg")
        }

        return nil
    }

    // MARK: - Resolution & Fallback

    /// Resolves a UI poster URL for `title`, verifying RPDB availability via HTTP
    /// and falling back to `fallback` (the standard TMDB/Cinemeta poster URL) on
    /// HTTP 404, 403, 429, other non-2xx responses, or transport errors.
    ///
    /// Never mutates `title.poster`.
    public func resolvePosterURL(for title: Title, imdbID: String? = nil, fallback: URL?) async -> URL? {
        await resolvePosterURL(for: title.key, kind: title.kind, imdbID: imdbID, fallback: fallback)
    }

    /// Resolves a UI poster URL for `key` and `kind`, falling back to `fallback`
    /// on HTTP 404/403/429/error.
    public func resolvePosterURL(for key: MediaKey, kind: TitleKind, imdbID: String? = nil, fallback: URL?) async -> URL? {
        guard let candidate = posterURL(for: key, kind: kind, imdbID: imdbID) else {
            return fallback
        }
        let cacheKey = Self.redact(url: candidate)
        if let cached = cache[cacheKey] {
            switch cached {
            case .available(let url): return url
            case .unavailable: return fallback
            }
        }

        var request = URLRequest(url: candidate)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10

        do {
            let (_, response) = try await http.send(request)
            let status = response.statusCode
            if (200..<300).contains(status) {
                cache[cacheKey] = .available(candidate)
                return candidate
            }
            Self.logger.notice("RPDB poster fallback (HTTP \(status)) for \(cacheKey, privacy: .public)")
            if status == 404 || status == 403 {
                cache[cacheKey] = .unavailable
            }
            return fallback
        } catch {
            Self.logger.notice("RPDB poster fallback (network error) for \(cacheKey, privacy: .public): \(self.redacted(error.localizedDescription), privacy: .public)")
            return fallback
        }
    }

    /// Validates the configured RPDB API key with a lightweight HEAD request.
    public func validateKey() async throws {
        guard !apiKey.isEmpty,
              let url = Self.posterURL(apiKey: apiKey, key: .movie(imdbID: Self.validationIMDbID), kind: .movie) else {
            throw MetadataError.missingCredentials
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15

        let response: HTTPURLResponse
        do {
            (_, response) = try await http.send(request)
        } catch {
            throw MetadataError.offline
        }
        switch response.statusCode {
        case 200..<300:
            return
        case 401, 403:
            throw MetadataError.unauthorized
        case 429:
            throw MetadataError.rateLimited(retryAfter: nil)
        default:
            throw MetadataError.server(status: response.statusCode)
        }
    }

    // MARK: - Key Redaction

    /// Redacts this service's API key and any RPDB URL key segment from a log/diagnostic string.
    public nonisolated func redacted(_ text: String) -> String {
        Self.redact(text, apiKey: apiKey)
    }

    /// Redacts the API key path segment from an RPDB URL for safe logging.
    public nonisolated func redacted(_ url: URL) -> String {
        Self.redact(url: url)
    }

    /// Redacts both any explicit `apiKey` occurrence and any `api.ratingposterdb.com/<key>/`
    /// URL path segment from `text`.
    public static func redact(_ text: String, apiKey: String? = nil) -> String {
        var result = text
        if let apiKey {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result = result.replacingOccurrences(of: trimmed, with: redactedPlaceholder)
                if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                   encoded != trimmed {
                    result = result.replacingOccurrences(of: encoded, with: redactedPlaceholder)
                }
            }
        }
        let pattern = #"(https?://api\.ratingposterdb\.com/)([^/\s]+)(/)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: "$1\(redactedPlaceholder)$3"
            )
        }
        return result
    }

    /// Redacts the API key path segment of an RPDB URL, leaving non-RPDB URLs intact.
    public static func redact(url: URL) -> String {
        guard url.host?.lowercased() == host else {
            return url.absoluteString
        }
        return redact(url.absoluteString)
    }
}
