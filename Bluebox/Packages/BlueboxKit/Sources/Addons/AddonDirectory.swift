//
//  AddonDirectory.swift
//  Bluebox
//
//  Fetches and categorizes community Stremio add-ons from Stremio's public
//  directory endpoint, with resilient parsing, a curated fallback layer, and
//  helpers for `bluebox://install-addon?manifest=...` callbacks and clipboard
//  manifest URL detection.
//

import Foundation

// MARK: - Category

/// Filter categories for the built-in Add-on Directory.
public enum AddonDirectoryCategory: String, CaseIterable, Identifiable, Sendable, Hashable {
    case all
    case streams
    case catalogs
    case subtitles
    case metadata

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .streams: "Streams"
        case .catalogs: "Catalogs"
        case .subtitles: "Subtitles"
        case .metadata: "Metadata"
        }
    }

    public var systemImage: String {
        switch self {
        case .all: "square.grid.2x2"
        case .streams: "play.rectangle.on.rectangle"
        case .catalogs: "rectangle.grid.1x2"
        case .subtitles: "captions.bubble"
        case .metadata: "info.circle"
        }
    }
}

// MARK: - Entry

/// One community add-on listing in the directory.
public struct AddonDirectoryEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let manifestID: String
    public let name: String
    public let version: String?
    public let description: String?
    public let logoURL: URL?
    public let transportURL: URL
    public let baseURL: URL
    public let isConfigurable: Bool
    public let configurationRequired: Bool
    public let types: [String]
    public let resources: [String]
    public let categories: Set<AddonDirectoryCategory>
    public let manifest: AddonManifest
    public let isCurated: Bool

    /// The add-on's web configuration page (`{base}/configure`), when configurable.
    public var configureURL: URL? {
        guard isConfigurable else { return nil }
        return baseURL.appending(path: "configure")
    }

    /// True when the add-on can be installed directly without visiting a configuration page first.
    public var canDirectInstall: Bool {
        !configurationRequired && (!manifest.streamTypes.isEmpty || !manifest.homeCatalogs.isEmpty)
    }

    /// Short host display string (never exposes configuration path tokens).
    public var hostLabel: String {
        AddonURL.displayHost(baseURL.absoluteString)
    }

    public init(
        transportURL: URL,
        baseURL: URL,
        manifest: AddonManifest,
        isCurated: Bool = false
    ) {
        self.manifestID = manifest.id
        self.id = "\(manifest.id)|\(baseURL.absoluteString.lowercased())"
        let trimmedName = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmedName.isEmpty ? manifest.id : trimmedName
        self.version = manifest.version?.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = manifest.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.description = (desc?.isEmpty == false) ? desc : nil
        self.logoURL = manifest.logo.flatMap { raw in
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return nil }
            return url
        }
        self.transportURL = transportURL
        self.baseURL = baseURL
        let hints = manifest.behaviorHints
        self.configurationRequired = hints?.configurationRequired == true
        self.isConfigurable = hints?.configurable == true || hints?.configurationRequired == true
        self.types = manifest.types
        self.resources = manifest.resources.map(\.name)
        self.categories = Self.classifyCategories(manifest: manifest)
        self.manifest = manifest
        self.isCurated = isCurated
    }

    /// Derives directory categories from a manifest's declared resources and catalogs.
    public static func classifyCategories(manifest: AddonManifest) -> Set<AddonDirectoryCategory> {
        var result: Set<AddonDirectoryCategory> = []
        let resourceNames = Set(manifest.resources.map { $0.name.lowercased() })
        if resourceNames.contains("stream") {
            result.insert(.streams)
        }
        if resourceNames.contains("catalog") || !manifest.catalogs.isEmpty {
            result.insert(.catalogs)
        }
        if resourceNames.contains("subtitles") {
            result.insert(.subtitles)
        }
        if resourceNames.contains("meta") {
            result.insert(.metadata)
        }
        return result
    }
}

// MARK: - Directory Result

public struct AddonDirectoryResult: Sendable, Equatable {
    public let entries: [AddonDirectoryEntry]
    public let usedFallback: Bool

    public init(entries: [AddonDirectoryEntry], usedFallback: Bool) {
        self.entries = entries
        self.usedFallback = usedFallback
    }
}

// MARK: - Directory Client

/// Fetches, parses, filters, and categorizes community Stremio add-ons.
public struct AddonDirectory: Sendable {
    public static let defaultEndpoint = URL(string: "https://api.strem.io/addonscollection")!

    public let transport: any AddonTransport
    public let endpoint: URL

    public init(
        transport: any AddonTransport = URLSessionAddonTransport(),
        endpoint: URL = AddonDirectory.defaultEndpoint
    ) {
        self.transport = transport
        self.endpoint = endpoint
    }

    /// Fetches and parses community add-ons from the directory endpoint.
    public func fetchEntries(timeout: TimeInterval = 12) async throws -> [AddonDirectoryEntry] {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AddonClient.userAgent, forHTTPHeaderField: "User-Agent")

        let transport = self.transport
        let finished = request
        let data = try await AddonClient.withDeadline(seconds: timeout) {
            let (data, response) = try await transport.data(for: finished)
            guard (200..<300).contains(response.statusCode) else {
                throw AddonError.badStatus(response.statusCode)
            }
            return data
        }
        return try Self.parse(data)
    }

    /// Fetches community add-ons, falling back to `curatedFallback` if the endpoint is unreachable or empty.
    public func fetchWithFallback(timeout: TimeInterval = 12) async -> AddonDirectoryResult {
        do {
            let live = try await fetchEntries(timeout: timeout)
            if !live.isEmpty {
                return AddonDirectoryResult(entries: live, usedFallback: false)
            }
        } catch {
            // Fall through to curated list.
        }
        return AddonDirectoryResult(entries: Self.curatedFallback, usedFallback: true)
    }

    /// Resiliently parses both top-level array `[...]` and wrapped `{ "addons": [...] }` / `{ "result": ... }` payloads.
    /// Malformed entries are skipped without failing the rest of the list.
    public static func parse(_ data: Data) throws -> [AddonDirectoryEntry] {
        let envelope: DirectoryEnvelope
        do {
            envelope = try JSONDecoder().decode(DirectoryEnvelope.self, from: data)
        } catch {
            throw AddonError.unexpectedResponse
        }

        var seen = Set<String>()
        var entries: [AddonDirectoryEntry] = []

        for raw in envelope.items {
            // Skip Stremio's built-in Cinemeta metadata add-on (Bluebox already has it).
            if StremioImportPlanner.isBuiltInCinemeta(raw) { continue }
            guard let baseURL = try? AddonURL.base(from: raw.transportUrl) else { continue }
            let transportURL = baseURL.appending(path: "manifest.json")
            let dedupeKey = baseURL.absoluteString.lowercased()
            guard seen.insert(dedupeKey).inserted else { continue }

            let entry = AddonDirectoryEntry(
                transportURL: transportURL,
                baseURL: baseURL,
                manifest: raw.manifest,
                isCurated: false
            )
            // Keep entries that declare at least one recognized category.
            guard !entry.categories.isEmpty else { continue }
            entries.append(entry)
        }

        return entries
    }

    /// Filters directory entries by category and optional search query.
    public static func filter(
        _ entries: [AddonDirectoryEntry],
        category: AddonDirectoryCategory,
        query: String
    ) -> [AddonDirectoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let terms = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)

        return entries.filter { entry in
            if category != .all && !entry.categories.contains(category) {
                return false
            }
            guard !terms.isEmpty else { return true }
            let haystack = [
                entry.name,
                entry.description ?? "",
                entry.manifestID,
                entry.hostLabel,
                entry.types.joined(separator: " "),
                entry.resources.joined(separator: " "),
            ].joined(separator: " ").lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    /// Curated community add-ons used when the live directory is unavailable.
    public static let curatedFallback: [AddonDirectoryEntry] = {
        func make(
            id: String,
            name: String,
            version: String,
            description: String,
            base: String,
            types: [String],
            resources: [String],
            catalogs: [AddonManifest.Catalog] = [],
            configurable: Bool = false,
            configurationRequired: Bool = false
        ) -> AddonDirectoryEntry? {
            guard let baseURL = URL(string: base) else { return nil }
            let manifest = AddonManifest(
                id: id,
                name: name,
                version: version,
                description: description,
                types: types,
                resources: resources.map { AddonManifest.Resource(name: $0) },
                catalogs: catalogs,
                behaviorHints: AddonManifest.BehaviorHints(
                    configurable: configurable,
                    configurationRequired: configurationRequired
                )
            )
            return AddonDirectoryEntry(
                transportURL: baseURL.appending(path: "manifest.json"),
                baseURL: baseURL,
                manifest: manifest,
                isCurated: true
            )
        }

        return [
            make(
                id: "com.stremio.torrentio.addon",
                name: "Torrentio",
                version: "0.0.14",
                description: "Provides torrent streams from scraped torrent providers with optional debrid support.",
                base: "https://torrentio.strem.fun",
                types: ["movie", "series"],
                resources: ["stream"],
                configurable: true
            ),
            make(
                id: "com.elfhosted.comet",
                name: "Comet",
                version: "2.0.0",
                description: "Fast torrent and debrid search add-on for movies and series.",
                base: "https://comet.elfhosted.com",
                types: ["movie", "series"],
                resources: ["stream"],
                configurable: true,
                configurationRequired: true
            ),
            make(
                id: "com.stremthru.torz",
                name: "StremThru Torz",
                version: "1.0.0",
                description: "Crowdsourced torrent streams with debrid caching support.",
                base: "https://stremthru.13377001.xyz/stremio/torz",
                types: ["movie", "series"],
                resources: ["stream"],
                configurable: true
            ),
            make(
                id: "com.mediafusion.elfhosted",
                name: "MediaFusion",
                version: "4.3.0",
                description: "Universal streaming and catalog add-on for movies, series, and live events.",
                base: "https://mediafusion.elfhosted.com",
                types: ["movie", "series"],
                resources: ["stream", "catalog"],
                catalogs: [AddonManifest.Catalog(type: "movie", id: "mediafusion-movies", name: "MediaFusion Movies")],
                configurable: true
            ),
            make(
                id: "community.trakt.tv",
                name: "Trakt TV",
                version: "1.0.0",
                description: "Browse trending, popular, and personal Trakt lists as catalogs.",
                base: "https://trakt.dexter21767.com",
                types: ["movie", "series"],
                resources: ["catalog"],
                catalogs: [
                    AddonManifest.Catalog(type: "movie", id: "trakt_trending_movies", name: "Trakt Trending Movies"),
                    AddonManifest.Catalog(type: "series", id: "trakt_trending_shows", name: "Trakt Trending Series"),
                ],
                configurable: true
            ),
            make(
                id: "pw.cyberflix.catalogs",
                name: "Streaming Catalogs",
                version: "1.0.0",
                description: "Curated catalogs from popular streaming networks for movies and series.",
                base: "https://7a82163c306e-stremio-netflix-catalog-addon.baby-beamup.club",
                types: ["movie", "series"],
                resources: ["catalog"],
                catalogs: [
                    AddonManifest.Catalog(type: "movie", id: "streaming-movies", name: "Popular Streaming Movies"),
                    AddonManifest.Catalog(type: "series", id: "streaming-series", name: "Popular Streaming Series"),
                ],
                configurable: true
            ),
            make(
                id: "org.stremio.opensubtitlesv3",
                name: "OpenSubtitles v3",
                version: "1.0.0",
                description: "Community subtitles in dozens of languages for movies and series.",
                base: "https://opensubtitles-v3.strem.io",
                types: ["movie", "series"],
                resources: ["subtitles"],
                configurable: false
            ),
            make(
                id: "com.linvo.tmdb",
                name: "The Movie Database Addon",
                version: "3.0.0",
                description: "Rich TMDB metadata and curated discovery catalogs for movies and series.",
                base: "https://94c8cb9f702d-tmdb-addon.baby-beamup.club",
                types: ["movie", "series"],
                resources: ["catalog", "meta"],
                catalogs: [
                    AddonManifest.Catalog(type: "movie", id: "tmdb.top", name: "TMDB Popular Movies"),
                ],
                configurable: true
            ),
        ].compactMap { $0 }
    }()
}

// MARK: - Wire Decoding

private extension AddonDirectory {
    struct LenientDirectoryItem: Decodable {
        let value: StremioRemoteAddon?

        init(from decoder: any Decoder) throws {
            guard let c = try? decoder.container(keyedBy: CodingKeys.self),
                  let transportUrl = try? c.decode(String.self, forKey: .transportUrl),
                  !transportUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let manifest = try? c.decode(AddonManifest.self, forKey: .manifest) else {
                value = nil
                return
            }
            let flags = try? c.decodeIfPresent(StremioRemoteAddon.Flags.self, forKey: .flags)
            value = StremioRemoteAddon(transportUrl: transportUrl, manifest: manifest, flags: flags)
        }

        private enum CodingKeys: String, CodingKey { case transportUrl, manifest, flags }
    }

    struct DirectoryEnvelope: Decodable {
        let items: [StremioRemoteAddon]

        init(from decoder: any Decoder) throws {
            // Case 1: top-level JSON array [...]
            if let array = try? decoder.singleValueContainer().decode([LenientDirectoryItem].self) {
                items = array.compactMap(\.value)
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // Case 2: { "addons": [...] }
            if let addons = try? c.decode([LenientDirectoryItem].self, forKey: .addons) {
                items = addons.compactMap(\.value)
                return
            }
            // Case 3: { "result": [...] }
            if let resultArray = try? c.decode([LenientDirectoryItem].self, forKey: .result) {
                items = resultArray.compactMap(\.value)
                return
            }
            // Case 4: { "result": { "addons": [...] } }
            if let nested = try? c.decode(NestedResult.self, forKey: .result) {
                items = nested.addons.compactMap(\.value)
                return
            }
            throw AddonError.unexpectedResponse
        }

        private struct NestedResult: Decodable {
            let addons: [LenientDirectoryItem]
        }

        private enum CodingKeys: String, CodingKey { case addons, result }
    }
}

// MARK: - Install Callback & Clipboard Detection

/// Handles `bluebox://install-addon?manifest=...` callbacks and clipboard manifest URL detection.
/// Bluebox NEVER registers or hijacks the `stremio://` URL scheme.
public enum AddonInstallLink {
    public static let callbackScheme = "bluebox"
    public static let callbackHost = "install-addon"

    /// Parses a `bluebox://install-addon?manifest=<encoded_url>` callback URL into the validated add-on base URL.
    public static func parseCallback(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == callbackScheme,
              url.host?.lowercased() == callbackHost,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let manifestRaw = components.queryItems?.first(where: { $0.name == "manifest" })?.value,
              !manifestRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return try? AddonURL.base(from: manifestRaw)
    }

    /// Detects a Stremio add-on manifest URL in clipboard text (e.g. copied from an add-on's configure page).
    /// Requires an explicit `/manifest.json` suffix or `stremio://` link text so ordinary copied URLs are ignored.
    public static func detectManifestLink(in clipboardText: String?) -> URL? {
        guard let raw = clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, !raw.contains(" "), !raw.contains("\n") else {
            return nil
        }
        let lower = raw.lowercased()
        let looksLikeManifest = lower.hasSuffix("/manifest.json") || lower.hasPrefix("stremio://")
        guard looksLikeManifest else { return nil }
        return try? AddonURL.base(from: raw)
    }
}
