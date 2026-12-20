import Domain
import Foundation

/// A parsed reference to an MDBList list: either a numeric list ID or a
/// `username/slug` path from `https://mdblist.com/lists/<user>/<slug>`.
public enum MDBListReference: Codable, Hashable, Sendable {
    case id(Int)
    case userSlug(username: String, slug: String)

    /// Canonical identifier stored in `HomeRowID.mdblist(id:)` and cache keys.
    public var listID: String {
        switch self {
        case .id(let id): String(id)
        case .userSlug(let username, let slug): "\(username)/\(slug)"
        }
    }

    /// Public web URL for this list on mdblist.com.
    public var webURL: URL {
        URL(string: "https://mdblist.com/lists/\(listID)")!
    }

    /// A readable fallback display title when metadata hasn't been fetched yet.
    public var fallbackTitle: String {
        switch self {
        case .id(let id):
            return "MDBList #\(id)"
        case .userSlug(_, let slug):
            return slug
                .split(whereSeparator: { $0 == "-" || $0 == "_" })
                .map { $0.capitalized }
                .joined(separator: " ")
        }
    }

    /// Parses an MDBList URL (`https://mdblist.com/lists/<user>/<slug>` or
    /// `https://mdblist.com/lists/<id>`), a numeric list ID (`12345`), or a
    /// `<user>/<slug>` shorthand. Returns `nil` for invalid or unrelated URLs.
    public static func parse(_ raw: String) -> MDBListReference? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Pure numeric list ID
        if trimmed.allSatisfy(\.isNumber), let numeric = Int(trimmed), numeric > 0 {
            return .id(numeric)
        }

        // URL (with or without scheme)
        if trimmed.contains("://") || trimmed.lowercased().hasPrefix("mdblist.com/") || trimmed.lowercased().hasPrefix("www.mdblist.com/") || trimmed.lowercased().hasPrefix("api.mdblist.com/") {
            let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
            guard let components = URLComponents(string: normalized),
                  let host = components.host?.lowercased(),
                  host == "mdblist.com" || host == "www.mdblist.com" || host == "api.mdblist.com"
            else { return nil }

            var segments = components.path
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
            guard segments.first?.lowercased() == "lists" else { return nil }
            segments.removeFirst()

            // Strip trailing `/json` or `/items` if pasted from an API or JSON endpoint.
            if let last = segments.last?.lowercased(), last == "json" || last == "items" {
                segments.removeLast()
            }

            if segments.count == 1, segments[0].allSatisfy(\.isNumber), let numeric = Int(segments[0]), numeric > 0 {
                return .id(numeric)
            }
            if segments.count == 2, isValidSegment(segments[0]), isValidSegment(segments[1]) {
                return .userSlug(username: segments[0], slug: segments[1])
            }
            return nil
        }

        // Shorthand `user/slug`
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, isValidSegment(parts[0]), isValidSegment(parts[1]) {
            return .userSlug(username: parts[0], slug: parts[1])
        }

        return nil
    }

    private static func isValidSegment(_ s: String) -> Bool {
        !s.isEmpty && !s.contains(where: \.isWhitespace) && s != "." && s != ".."
    }
}

/// Summary metadata for an MDBList list (from `/lists/user`, `/lists/search`, `/lists/top`, or `/lists/<id>`).
public struct MDBListSummary: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let numericID: Int?
    public let name: String
    public let slug: String?
    public let owner: String?
    public let description: String?
    public let itemCount: Int?
    public let likes: Int?
    public let isDynamic: Bool
    public let mediatype: String?
    public let url: URL?

    public init(
        id: String,
        numericID: Int? = nil,
        name: String,
        slug: String? = nil,
        owner: String? = nil,
        description: String? = nil,
        itemCount: Int? = nil,
        likes: Int? = nil,
        isDynamic: Bool = false,
        mediatype: String? = nil,
        url: URL? = nil
    ) {
        self.id = id
        self.numericID = numericID
        self.name = name
        self.slug = slug
        self.owner = owner
        self.description = description
        self.itemCount = itemCount
        self.likes = likes
        self.isDynamic = isDynamic
        self.mediatype = mediatype
        self.url = url
    }

    /// Reference used to fetch items for this list.
    public var reference: MDBListReference {
        if let numericID { return .id(numericID) }
        if let owner, let slug, !owner.isEmpty, !slug.isEmpty {
            return .userSlug(username: owner, slug: slug)
        }
        return MDBListReference.parse(id) ?? .id(Int(id) ?? 0)
    }
}

/// A single movie or series entry returned by MDBList.
public struct MDBListItem: Hashable, Sendable {
    public let title: String
    public let year: Int?
    public let imdbID: String?
    public let tmdbID: Int?
    public let kind: TitleKind
    public let rank: Int?
    public let certification: String?
    public let posterURL: URL?
    public let genreIDs: [Int]
    public let voteAverage: Double?

    public init(
        title: String,
        year: Int? = nil,
        imdbID: String? = nil,
        tmdbID: Int? = nil,
        kind: TitleKind,
        rank: Int? = nil,
        certification: String? = nil,
        posterURL: URL? = nil,
        genreIDs: [Int] = [],
        voteAverage: Double? = nil
    ) {
        self.title = title
        self.year = year
        self.imdbID = imdbID
        self.tmdbID = tmdbID
        self.kind = kind
        self.rank = rank
        self.certification = certification
        self.posterURL = posterURL
        self.genreIDs = genreIDs
        self.voteAverage = voteAverage
    }

    /// Converts this item into a Bluebox `Title`, or `nil` if it has neither an
    /// IMDb nor a TMDB ID.
    public func toTitle(preferTMDB: Bool) -> Title? {
        let key: MediaKey
        if preferTMDB, let tmdbID {
            key = kind == .movie ? .movie(tmdbID: tmdbID) : .series(tmdbID: tmdbID)
        } else if let imdbID, !imdbID.isEmpty {
            key = kind == .movie ? .movie(imdbID: imdbID) : .series(imdbID: imdbID)
        } else if let tmdbID {
            key = kind == .movie ? .movie(tmdbID: tmdbID) : .series(tmdbID: tmdbID)
        } else {
            return nil
        }

        let releaseDate: Date? = year.flatMap { y in
            var comps = DateComponents()
            comps.year = y
            comps.month = 1
            comps.day = 1
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            return cal.date(from: comps)
        }

        return Title(
            key: key,
            kind: kind,
            name: title,
            overview: "",
            releaseDate: releaseDate,
            genreIDs: genreIDs,
            voteAverage: voteAverage,
            poster: posterURL.map { Artwork(.poster, path: $0.absoluteString) }
        )
    }
}

/// Client for MDBList (`api.mdblist.com` and public `mdblist.com/lists/<user>/<slug>/json`).
///
/// Public lists can be fetched by `username/slug` URL with no API key. Providing
/// an optional MDBList API key unlocks numeric list IDs, the user's own lists
/// (`/lists/user`), and searching public/top lists (`/lists/search`).
public struct MDBListClient: Sendable {
    public static let defaultAPIBaseURL = URL(string: "https://api.mdblist.com")!
    public static let defaultWebBaseURL = URL(string: "https://mdblist.com")!

    public let apiKey: String?
    let http: any HTTPClient
    let apiBaseURL: URL
    let webBaseURL: URL

    public init(
        apiKey: String? = nil,
        http: any HTTPClient = URLSessionHTTPClient(),
        apiBaseURL: URL = MDBListClient.defaultAPIBaseURL,
        webBaseURL: URL = MDBListClient.defaultWebBaseURL
    ) {
        let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = (trimmed?.isEmpty == false) ? trimmed : nil
        self.http = http
        self.apiBaseURL = apiBaseURL
        self.webBaseURL = webBaseURL
    }

    public var hasAPIKey: Bool { apiKey != nil }

    // MARK: - API endpoints

    /// Verifies that the configured API key is accepted by MDBList (`/user`).
    public func validateKey() async throws {
        guard let key = apiKey else { throw MetadataError.missingCredentials }
        _ = try await sendAPI(path: "user", query: [URLQueryItem(name: "apikey", value: key)])
    }

    /// Fetches the authenticated user's own lists (`/lists/user`). Requires an API key.
    public func userLists() async throws -> [MDBListSummary] {
        guard let key = apiKey else { throw MetadataError.missingCredentials }
        let data = try await sendAPI(path: "lists/user", query: [URLQueryItem(name: "apikey", value: key)])
        return try Self.decodeListSummaries(from: data)
    }

    /// Fetches MDBList's top public lists (`/lists/top`). Requires an API key.
    public func topLists() async throws -> [MDBListSummary] {
        guard let key = apiKey else { throw MetadataError.missingCredentials }
        let data = try await sendAPI(path: "lists/top", query: [URLQueryItem(name: "apikey", value: key)])
        return try Self.decodeListSummaries(from: data)
    }

    /// Searches public MDBList lists (`/lists/search?s=...`). Requires an API key.
    public func searchLists(query: String) async throws -> [MDBListSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let key = apiKey else { throw MetadataError.missingCredentials }
        let data = try await sendAPI(
            path: "lists/search",
            query: [
                URLQueryItem(name: "s", value: trimmed),
                URLQueryItem(name: "apikey", value: key),
            ]
        )
        return try Self.decodeListSummaries(from: data)
    }

    /// Fetches metadata for a single list. Without an API key, synthesizes a
    /// clean summary from the reference so public URLs can be pinned directly.
    public func listInfo(for ref: MDBListReference) async throws -> MDBListSummary {
        guard let key = apiKey else {
            return Self.fallbackSummary(for: ref)
        }
        let path: String
        switch ref {
        case .id(let id): path = "lists/\(id)"
        case .userSlug(let username, let slug): path = "lists/\(username)/\(slug)"
        }
        let data = try await sendAPI(path: path, query: [URLQueryItem(name: "apikey", value: key)])
        if let list = try Self.decodeListSummaries(from: data).first {
            return list
        }
        return Self.fallbackSummary(for: ref)
    }

    /// Fetches raw items for a list.
    ///
    /// Uses the MDBList API (`/lists/<id>/items` or `/lists/<user>/<slug>/items`)
    /// when an API key is configured, and falls back to MDBList's public JSON
    /// endpoint (`https://mdblist.com/lists/<user>/<slug>/json`) without a key.
    public func items(for ref: MDBListReference, limit: Int? = nil, offset: Int = 0) async throws -> [MDBListItem] {
        let data: Data
        if let key = apiKey {
            let path: String
            switch ref {
            case .id(let id): path = "lists/\(id)/items"
            case .userSlug(let username, let slug): path = "lists/\(username)/\(slug)/items"
            }
            var query = [URLQueryItem(name: "apikey", value: key)]
            if let limit, limit > 0 {
                query.append(URLQueryItem(name: "limit", value: String(limit)))
            }
            if offset > 0 {
                query.append(URLQueryItem(name: "offset", value: String(offset)))
            }
            data = try await sendAPI(path: path, query: query)
        } else {
            switch ref {
            case .userSlug(let username, let slug):
                data = try await sendWeb(path: "lists/\(username)/\(slug)/json")
            case .id:
                throw MetadataError.missingCredentials
            }
        }
        let decoded = try Self.decodeListItems(from: data)
        if let limit, limit > 0, apiKey == nil {
            return Array(decoded.dropFirst(max(0, offset)).prefix(limit))
        }
        return decoded
    }

    /// Fetches, caches, bridges (IMDb → TMDB when TMDB is active), and filters
    /// a list's items by the profile's maturity `ContentFilter`.
    public func resolvedTitles(
        for ref: MDBListReference,
        limit: Int? = nil,
        preferTMDB: Bool,
        bridge: CatalogKeyBridge? = nil,
        cache: CachedMetadataProvider? = nil,
        contentFilter: ContentFilter? = nil
    ) async throws -> [Title] {
        // Fetch slightly more than `limit` so maturity filtering still fills the shelf.
        let fetchLimit = limit.map { $0 * 2 }
        let cacheKey = "mdblist:\(ref.listID):\(fetchLimit ?? 0):\(apiKey != nil ? "auth" : "pub")"

        let rawItems: [MDBListItem]
        if let cache {
            let client = self
            rawItems = try await cache.cached(cacheKey) {
                try await client.items(for: ref, limit: fetchLimit)
            }
        } else {
            rawItems = try await items(for: ref, limit: fetchLimit)
        }

        // Map to Titles and record any certifications present in the payload.
        var mapped: [(Title, String?)] = []
        mapped.reserveCapacity(rawItems.count)
        for item in rawItems {
            guard let title = item.toTitle(preferTMDB: preferTMDB) else { continue }
            mapped.append((title, item.certification))
        }

        // Bridge IMDb-only keys to TMDB when TMDB is active.
        var titles: [Title] = []
        var certs: [MediaKey: String] = [:]
        var seen = Set<MediaKey>()

        if preferTMDB, let bridge {
            let bridgedPairs = await withTaskGroup(of: (Int, Title, String?).self) { group in
                for (index, pair) in mapped.enumerated() {
                    group.addTask {
                        let (title, cert) = pair
                        if title.key.imdbID != nil, let tmdbKey = await bridge.key(for: title.key, toTMDB: true) {
                            let converted = Title(
                                key: tmdbKey,
                                kind: title.kind,
                                name: title.name,
                                overview: title.overview,
                                releaseDate: title.releaseDate,
                                genreIDs: title.genreIDs,
                                voteAverage: title.voteAverage,
                                voteCount: title.voteCount,
                                poster: title.poster,
                                backdrop: title.backdrop
                            )
                            return (index, converted, cert)
                        }
                        return (index, title, cert)
                    }
                }
                var collected: [(Int, Title, String?)] = []
                for await item in group { collected.append(item) }
                return collected.sorted { $0.0 < $1.0 }
            }

            for (_, title, cert) in bridgedPairs where seen.insert(title.key).inserted {
                titles.append(title)
                if let cert, !cert.isEmpty {
                    certs[title.key] = cert
                    cache?.noteCertification(cert, for: title.key)
                }
            }
        } else {
            for (title, cert) in mapped where seen.insert(title.key).inserted {
                titles.append(title)
                if let cert, !cert.isEmpty {
                    certs[title.key] = cert
                    cache?.noteCertification(cert, for: title.key)
                }
            }
        }

        // Enforce profile maturity filter.
        if let cache {
            titles = cache.allowed(titles)
            if let contentFilter, cache.contentFilter == nil {
                titles = titles.filter {
                    contentFilter.allows($0, certification: certs[$0.key] ?? cache.certification(for: $0.key))
                }
            }
        } else if let contentFilter {
            titles = titles.filter { contentFilter.allows($0, certification: certs[$0.key]) }
        }

        if let limit, limit > 0 {
            return Array(titles.prefix(limit))
        }
        return titles
    }

    // MARK: - Decoding

    public static func decodeListSummaries(from data: Data) throws -> [MDBListSummary] {
        let decoder = JSONDecoder()
        if let array = try? decoder.decode([ListSummaryDTO].self, from: data) {
            return array.compactMap { $0.toSummary() }
        }
        if let single = try? decoder.decode(ListSummaryDTO.self, from: data), let summary = single.toSummary() {
            return [summary]
        }
        if let wrapped = try? decoder.decode(ListSummaryWrapperDTO.self, from: data) {
            return wrapped.lists.compactMap { $0.toSummary() }
        }
        throw MetadataError.decoding("MDBList list summaries")
    }

    public static func decodeListItems(from data: Data) throws -> [MDBListItem] {
        let decoder = JSONDecoder()
        // 1. Flat array (public `/json` endpoint or v1 API)
        if let array = try? decoder.decode([ListItemDTO].self, from: data) {
            return array.compactMap { $0.toItem(defaultKind: nil) }
        }
        // 2. Object with `movies` and/or `shows` arrays (v2 API `/lists/<id>/items`)
        if let grouped = try? decoder.decode(GroupedItemsDTO.self, from: data),
           grouped.movies != nil || grouped.shows != nil {
            let movies = (grouped.movies ?? []).compactMap { $0.toItem(defaultKind: .movie) }
            let shows = (grouped.shows ?? []).compactMap { $0.toItem(defaultKind: .series) }
            let combined = movies + shows
            // Preserve rank ordering when MDBList provides ranks across mixed lists.
            if combined.contains(where: { $0.rank != nil }) {
                return combined.sorted { ($0.rank ?? Int.max) < ($1.rank ?? Int.max) }
            }
            return combined
        }
        throw MetadataError.decoding("MDBList list items")
    }

    private static func fallbackSummary(for ref: MDBListReference) -> MDBListSummary {
        switch ref {
        case .id(let id):
            return MDBListSummary(id: String(id), numericID: id, name: ref.fallbackTitle, url: ref.webURL)
        case .userSlug(let username, let slug):
            return MDBListSummary(id: ref.listID, name: ref.fallbackTitle, slug: slug, owner: username, url: ref.webURL)
        }
    }

    // MARK: - HTTP

    private func sendAPI(path: String, query: [URLQueryItem]) async throws -> Data {
        var components = URLComponents(url: apiBaseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        return try await send(request)
    }

    private func sendWeb(path: String) async throws -> Data {
        let url = webBaseURL.appending(path: path)
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.send(request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                 .cannotFindHost, .dnsLookupFailed, .dataNotAllowed:
                throw MetadataError.offline
            default:
                throw MetadataError.transport(error.localizedDescription)
            }
        } catch {
            throw MetadataError.transport(error.localizedDescription)
        }

        switch response.statusCode {
        case 200..<300:
            return data
        case 401, 403:
            throw MetadataError.unauthorized
        case 404:
            throw MetadataError.notFound
        case 429:
            let retry = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw MetadataError.rateLimited(retryAfter: retry)
        default:
            throw MetadataError.server(status: response.statusCode)
        }
    }
}

// MARK: - Flexible DTOs

private struct ListSummaryWrapperDTO: Decodable {
    let lists: [ListSummaryDTO]
}

private struct ListSummaryDTO: Decodable {
    let id: FlexID?
    let name: String?
    let slug: String?
    let user_name: String?
    let username: String?
    let user: String?
    let description: String?
    let items: Int?
    let item_count: Int?
    let likes: Int?
    let dynamic: Bool?
    let mediatype: String?

    func toSummary() -> MDBListSummary? {
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let numericID = id?.intValue
        let owner = user_name ?? username ?? user
        let canonicalID: String
        if let numericID {
            canonicalID = String(numericID)
        } else if let owner, let slug, !owner.isEmpty, !slug.isEmpty {
            canonicalID = "\(owner)/\(slug)"
        } else if let raw = id?.stringValue, !raw.isEmpty {
            canonicalID = raw
        } else {
            return nil
        }

        let url: URL?
        if let owner, let slug, !owner.isEmpty, !slug.isEmpty {
            url = URL(string: "https://mdblist.com/lists/\(owner)/\(slug)")
        } else {
            url = URL(string: "https://mdblist.com/lists/\(canonicalID)")
        }

        return MDBListSummary(
            id: canonicalID,
            numericID: numericID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            slug: slug,
            owner: owner,
            description: description,
            itemCount: items ?? item_count,
            likes: likes,
            isDynamic: dynamic ?? false,
            mediatype: mediatype,
            url: url
        )
    }
}

private struct GroupedItemsDTO: Decodable {
    let movies: [ListItemDTO]?
    let shows: [ListItemDTO]?
}

private struct ListItemDTO: Decodable {
    let id: FlexID?
    let tmdb_id: FlexID?
    let tmdbid: FlexID?
    let imdb_id: String?
    let imdbid: String?
    let title: String?
    let name: String?
    let release_year: FlexID?
    let year: FlexID?
    let mediatype: String?
    let type: String?
    let rank: Int?
    let poster: String?
    let poster_path: String?
    let certification: String?
    let rated: String?
    let score: Double?
    let imdb_rating: Double?
    let genre: [Int]?

    func toItem(defaultKind: TitleKind?) -> MDBListItem? {
        guard let rawTitle = (title ?? name)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty else {
            return nil
        }
        let kind: TitleKind
        let rawType = (mediatype ?? type)?.lowercased()
        switch rawType {
        case "movie", "movies":
            kind = .movie
        case "show", "shows", "series", "tv":
            kind = .series
        default:
            if let defaultKind {
                kind = defaultKind
            } else {
                kind = .movie
            }
        }

        let rawIMDb = (imdb_id ?? imdbid)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let imdb = (rawIMDb?.isEmpty == false) ? rawIMDb : nil
        let tmdb = tmdb_id?.intValue ?? tmdbid?.intValue ?? id?.intValue
        guard imdb != nil || tmdb != nil else { return nil }

        let resolvedYear = release_year?.intValue ?? year?.intValue
        let rawCert = (certification ?? rated)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cert = (rawCert?.isEmpty == false) ? rawCert : nil

        let posterURL: URL?
        if let rawPoster = (poster ?? poster_path)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPoster.isEmpty {
            if rawPoster.hasPrefix("http://") || rawPoster.hasPrefix("https://") {
                posterURL = URL(string: rawPoster)
            } else if rawPoster.hasPrefix("/") {
                posterURL = URL(string: "https://image.tmdb.org/t/p/w500\(rawPoster)")
            } else {
                posterURL = nil
            }
        } else {
            posterURL = nil
        }

        // MDBList `score` is 0–100; convert to 0–10 when `imdb_rating` isn't present.
        let rating: Double?
        if let imdb_rating, (0...10).contains(imdb_rating) {
            rating = imdb_rating
        } else if let score, score > 0 {
            rating = score > 10 ? min(10, score / 10.0) : score
        } else {
            rating = nil
        }

        return MDBListItem(
            title: rawTitle,
            year: resolvedYear,
            imdbID: imdb,
            tmdbID: tmdb,
            kind: kind,
            rank: rank,
            certification: cert,
            posterURL: posterURL,
            genreIDs: genre ?? [],
            voteAverage: rating
        )
    }
}

/// Decodes JSON fields that MDBList occasionally encodes as either an `Int` or a `String`.
private enum FlexID: Decodable {
    case int(Int)
    case string(String)

    var intValue: Int? {
        switch self {
        case .int(let v): v
        case .string(let s): Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    var stringValue: String {
        switch self {
        case .int(let v): String(v)
        case .string(let s): s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else {
            throw DecodingError.typeMismatch(
                FlexID.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected Int or String")
            )
        }
    }
}
