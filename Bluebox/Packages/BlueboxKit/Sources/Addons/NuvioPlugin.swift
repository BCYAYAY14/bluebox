//
//  NuvioPlugin.swift
//  Bluebox
//
//  Nuvio local plugin repository manifest and scraper metadata.
//  Nuvio repositories publish a `manifest.json` (either `{ "name": ..., "scrapers": [...] }`
//  or a bare `[ ... ]` array) indexing JavaScript scraper modules that export
//  `getStreams(tmdbId, mediaType, season, episode)`.
//

import CryptoKit
import Foundation

/// One JavaScript scraper declared in a Nuvio plugin repository's `manifest.json`.
public struct NuvioScraperInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var description: String?
    public var version: String?
    public var author: String?
    /// Content types handled: `"movie"`, `"tv"`, `"series"`, `"anime"`.
    public var supportedTypes: [String]
    /// Relative path to the JS file (e.g. `"providers/vidsrc.js"`) or full HTTPS URL.
    public var filename: String
    public var enabled: Bool
    public var formats: [String]
    public var logo: String?
    public var contentLanguage: [String]

    public init(id: String, name: String, description: String? = nil, version: String? = nil,
                author: String? = nil, supportedTypes: [String] = ["movie", "tv"],
                filename: String, enabled: Bool = true, formats: [String] = [],
                logo: String? = nil, contentLanguage: [String] = []) {
        self.id = id; self.name = name; self.description = description; self.version = version
        self.author = author; self.supportedTypes = supportedTypes; self.filename = filename
        self.enabled = enabled; self.formats = formats; self.logo = logo; self.contentLanguage = contentLanguage
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? id
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        author = try? c.decodeIfPresent(String.self, forKey: .author)
        supportedTypes = ((try? c.decodeIfPresent([String].self, forKey: .supportedTypes))
                          ?? (try? c.decodeIfPresent([String].self, forKey: .types))
                          ?? ["movie", "tv"]).map { $0.lowercased() }
        filename = try c.decode(String.self, forKey: .filename)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        formats = (try? c.decodeIfPresent([String].self, forKey: .formats)) ?? []
        logo = try? c.decodeIfPresent(String.self, forKey: .logo)
        contentLanguage = (try? c.decodeIfPresent([String].self, forKey: .contentLanguage)) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(version, forKey: .version)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encode(supportedTypes, forKey: .supportedTypes)
        try c.encode(filename, forKey: .filename)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(formats, forKey: .formats)
        try c.encodeIfPresent(logo, forKey: .logo)
        try c.encode(contentLanguage, forKey: .contentLanguage)
    }

    /// True when this scraper handles `"movie"` or `"tv"` (treating `"series"` as `"tv"`).
    public func supports(mediaType: String) -> Bool {
        if supportedTypes.isEmpty { return true }
        let wanted = mediaType.lowercased()
        if wanted == "tv" || wanted == "series" {
            return supportedTypes.contains("tv") || supportedTypes.contains("series")
        }
        return supportedTypes.contains(wanted)
    }

    /// Resolves `filename` against the repository's `manifest.json` URL.
    public func scriptURL(relativeTo manifestURL: URL) -> URL? {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("https://") || trimmed.lowercased().hasPrefix("http://") {
            return URL(string: trimmed)
        }
        let base = manifestURL.lastPathComponent.lowercased().hasSuffix(".json")
            ? manifestURL.deletingLastPathComponent()
            : manifestURL
        let clean = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
        return URL(string: clean, relativeTo: base)?.absoluteURL
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, description, version, author, supportedTypes, types, filename, enabled, formats, logo, contentLanguage
    }
}

/// Decoded Nuvio plugin repository manifest (supports both `{ "scrapers": [...] }` and bare `[...]`).
public struct NuvioRepositoryManifest: Decodable, Sendable, Equatable {
    public var name: String?
    public var version: String?
    public var scrapers: [NuvioScraperInfo]

    public init(name: String? = nil, version: String? = nil, scrapers: [NuvioScraperInfo]) {
        self.name = name; self.version = version; self.scrapers = scrapers
    }

    public init(from decoder: any Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([LenientScraper].self) {
            let parsed = list.compactMap(\.value)
            guard !parsed.isEmpty else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Empty Nuvio scraper array"))
            }
            self.init(scrapers: parsed)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent([LenientScraper].self, forKey: .scrapers))
            ?? (try? c.decodeIfPresent([LenientScraper].self, forKey: .providers))
        guard let raw else {
            throw DecodingError.keyNotFound(CodingKeys.scrapers, .init(codingPath: decoder.codingPath, debugDescription: "No scrapers array"))
        }
        let parsed = raw.compactMap(\.value)
        guard !parsed.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No valid Nuvio scrapers"))
        }
        self.init(name: try? c.decodeIfPresent(String.self, forKey: .name),
                  version: try? c.decodeIfPresent(String.self, forKey: .version),
                  scrapers: parsed)
    }

    private struct LenientScraper: Decodable {
        let value: NuvioScraperInfo?
        init(from decoder: any Decoder) throws { value = try? NuvioScraperInfo(from: decoder) }
    }

    private enum CodingKeys: String, CodingKey { case name, version, scrapers, providers }
}

/// One installed Nuvio plugin repository (persisted in `AddonSettings`).
public struct NuvioPluginRepository: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var version: String?
    /// Full manifest URL (e.g. `https://raw.githubusercontent.com/user/repo/main/manifest.json`).
    public var manifestURL: String
    public var isEnabled: Bool
    public var scrapers: [NuvioScraperInfo]
    public var profiles: Set<String>?

    public init(id: String = "nuvio.\(UUID().uuidString.lowercased())", name: String, version: String? = nil,
                manifestURL: String, isEnabled: Bool = true, scrapers: [NuvioScraperInfo],
                profiles: Set<String>? = nil) {
        self.id = id; self.name = name; self.version = version; self.manifestURL = manifestURL
        self.isEnabled = isEnabled; self.scrapers = scrapers; self.profiles = profiles
    }

    public func isUsed(by scope: AddonProfileScope?) -> Bool {
        guard let scope else { return true }
        if let profiles { return profiles.contains(scope.id) }
        return !scope.isKids
    }

    public var hostLabel: String { AddonURL.displayHost(manifestURL) }

    public var enabledScrapers: [NuvioScraperInfo] {
        guard isEnabled else { return [] }
        return scrapers.filter(\.enabled)
    }
}

/// Normalizes a pasted Nuvio repository URL (ensuring it points to `manifest.json`).
public enum NuvioRepositoryURL {
    public static func manifestURL(from input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { throw AddonError.invalidAddonURL }
        if !text.contains("://") { text = "https://" + text }
        guard var c = URLComponents(string: text),
              let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = c.host, !host.isEmpty else { throw AddonError.invalidAddonURL }
        if scheme == "http", !AddonURL.isLocalHost(host) { c.scheme = "https" }
        guard c.user == nil, c.password == nil, c.query == nil else { throw AddonError.invalidAddonURL }
        c.fragment = nil
        guard let url = c.url else { throw AddonError.invalidAddonURL }
        if url.pathExtension.lowercased() == "json" { return url }
        return url.appending(path: "manifest.json")
    }
}

extension AddonClient {
    /// Fetches and decodes a Nuvio plugin repository manifest.
    public func nuvioManifest(url: URL, timeout: TimeInterval = 10) async throws -> NuvioRepositoryManifest {
        let data = try await get(url, timeout: timeout)
        do {
            return try JSONDecoder().decode(NuvioRepositoryManifest.self, from: data)
        } catch {
            throw AddonError.invalidManifest
        }
    }

    /// Downloads a Nuvio JS scraper file.
    public func nuvioScript(url: URL, timeout: TimeInterval = 10) async throws -> String {
        guard let host = url.host, url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && AddonURL.isLocalHost(host)) else {
            throw AddonError.invalidAddonURL
        }
        let data = try await get(url, timeout: timeout)
        guard let source = String(data: data, encoding: .utf8), !source.isEmpty else {
            throw AddonError.unexpectedResponse
        }
        return source
    }
}
