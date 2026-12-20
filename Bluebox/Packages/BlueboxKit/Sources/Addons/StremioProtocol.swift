//
//  StremioProtocol.swift
//  Bluebox
//
//  Written for Bluebox from public documentation: the Stremio add-on SDK's
//  protocol (docs/protocol.md) and response docs (docs/api/responses/
//  manifest.md and stream.md). An add-on is a base URL; `/manifest.json`
//  describes it and `/stream/{type}/{id}.json` lists streams for a movie
//  ("tt0111161") or an episode ("tt0944947:1:2").
//

import CryptoKit
import Domain
import Foundation

// MARK: - Manifest

/// The parts of an add-on's manifest Bluebox uses.
public struct AddonManifest: Decodable, Sendable, Equatable {
    public struct Resource: Decodable, Sendable, Equatable {
        public var name: String
        /// nil: the manifest's own `types` apply.
        public var types: [String]?
        /// nil: the manifest's own `idPrefixes` apply (or any ID).
        public var idPrefixes: [String]?

        public init(name: String, types: [String]? = nil, idPrefixes: [String]? = nil) {
            self.name = name; self.types = types; self.idPrefixes = idPrefixes
        }

        public init(from decoder: any Decoder) throws {
            // A resource is either "stream" or { "name": "stream", "types": [...], "idPrefixes": [...] }.
            if let name = try? decoder.singleValueContainer().decode(String.self) {
                self.init(name: name)
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(name: try c.decode(String.self, forKey: .name),
                      types: try? c.decodeIfPresent([String].self, forKey: .types),
                      idPrefixes: try? c.decodeIfPresent([String].self, forKey: .idPrefixes))
        }

        private enum CodingKeys: String, CodingKey { case name, types, idPrefixes }
    }

    public struct BehaviorHints: Decodable, Sendable, Equatable {
        public var configurable: Bool?
        public var configurationRequired: Bool?

        public init(configurable: Bool? = nil, configurationRequired: Bool? = nil) {
            self.configurable = configurable; self.configurationRequired = configurationRequired
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            configurable = Self.lenientBool(c, .configurable)
            configurationRequired = Self.lenientBool(c, .configurationRequired)
        }

        private static func lenientBool(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Bool? {
            if let b = try? c.decodeIfPresent(Bool.self, forKey: key) { return b }
            if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i != 0 }
            if let s = try? c.decodeIfPresent(String.self, forKey: key) {
                switch s.lowercased() {
                case "true", "1", "yes": return true
                case "false", "0", "no": return false
                default: return nil
                }
            }
            return nil
        }

        private enum CodingKeys: String, CodingKey { case configurable, configurationRequired }
    }

    /// A list the add-on publishes (`/catalog/{type}/{id}.json`). `extra`
    /// names what it can be asked with ("genre", "skip", "search"); the old
    /// form lists names in `extraSupported` and `extraRequired`.
    public struct Catalog: Decodable, Sendable, Equatable {
        public struct Extra: Decodable, Sendable, Equatable {
            public var name: String
            public var isRequired: Bool
            public var options: [String]

            public init(name: String, isRequired: Bool = false, options: [String] = []) {
                self.name = name; self.isRequired = isRequired; self.options = options
            }

            public init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                isRequired = (try? c.decodeIfPresent(Bool.self, forKey: .isRequired)) ?? false
                // Some catalog add-ons send numeric options like years ([2025, 2024]).
                options = ((try? c.decodeIfPresent([LenientOption].self, forKey: .options)) ?? [])
                    .compactMap(\.value).filter { !$0.isEmpty }
            }

            private struct LenientOption: Decodable {
                let value: String?
                init(from decoder: any Decoder) throws {
                    let s = try decoder.singleValueContainer()
                    if let v = try? s.decode(String.self) { value = v }
                    else if let v = try? s.decode(Int.self) { value = String(v) }
                    else if let v = try? s.decode(Double.self), v.isFinite { value = String(v) }
                    else { value = nil }
                }
            }

            private enum CodingKeys: String, CodingKey { case name, isRequired, options }
        }

        public var type: String
        public var id: String
        public var name: String?
        public var extra: [Extra]

        public init(type: String, id: String, name: String? = nil, extra: [Extra] = []) {
            self.type = type; self.id = id; self.name = name; self.extra = extra
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = try c.decode(String.self, forKey: .type)
            id = try c.decode(String.self, forKey: .id)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            if let extra = try? c.decodeIfPresent([Extra].self, forKey: .extra) {
                self.extra = extra
            } else {
                let required = (try? c.decodeIfPresent([String].self, forKey: .extraRequired)) ?? []
                let supported = (try? c.decodeIfPresent([String].self, forKey: .extraSupported)) ?? []
                var seen = Set<String>()
                extra = (required + supported).filter { seen.insert($0).inserted }
                    .map { Extra(name: $0, isRequired: required.contains($0)) }
            }
        }

        private enum CodingKeys: String, CodingKey { case type, id, name, extra, extraRequired, extraSupported }

        public func extra(_ name: String) -> Extra? { extra.first { $0.name == name } }
    }

    public var id: String
    public var name: String
    public var version: String?
    public var description: String?
    public var logo: String?
    public var types: [String]
    public var idPrefixes: [String]?
    public var resources: [Resource]
    public var catalogs: [Catalog]
    public var behaviorHints: BehaviorHints?

    public init(
        id: String,
        name: String,
        version: String? = nil,
        description: String? = nil,
        logo: String? = nil,
        types: [String] = [],
        idPrefixes: [String]? = nil,
        resources: [Resource] = [],
        catalogs: [Catalog] = [],
        behaviorHints: BehaviorHints? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.logo = logo
        self.types = types
        self.idPrefixes = idPrefixes
        self.resources = resources
        self.catalogs = catalogs
        self.behaviorHints = behaviorHints
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? id
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        logo = try? c.decodeIfPresent(String.self, forKey: .logo)
        types = (try? c.decodeIfPresent([String].self, forKey: .types)) ?? []
        idPrefixes = try? c.decodeIfPresent([String].self, forKey: .idPrefixes)
        resources = ((try? c.decodeIfPresent([LenientResource].self, forKey: .resources)) ?? []).compactMap(\.value)
        // One odd catalog doesn't cost the rest.
        catalogs = ((try? c.decodeIfPresent([LenientCatalog].self, forKey: .catalogs)) ?? []).compactMap(\.value)
        behaviorHints = try? c.decodeIfPresent(BehaviorHints.self, forKey: .behaviorHints)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, logo, types, idPrefixes, resources, catalogs, behaviorHints
    }

    private struct LenientResource: Decodable {
        let value: Resource?
        init(from decoder: any Decoder) throws { value = try? Resource(from: decoder) }
    }

    private struct LenientCatalog: Decodable {
        let value: Catalog?
        init(from decoder: any Decoder) throws { value = try? Catalog(from: decoder) }
    }

    /// Whether the add-on answers stream requests for this type ("movie",
    /// "series") and ID prefix ("tt" or "tmdb:").
    public func offersStreams(type: String, idPrefix: String = "tt") -> Bool {
        offers("stream", type: type, idPrefix: idPrefix)
    }

    private func offers(_ name: String, type: String, idPrefix: String) -> Bool {
        resources.contains { r in
            guard r.name == name else { return false }
            let types = r.types ?? self.types
            // Some add-ons leave the top-level types empty and list them per resource.
            guard types.contains(type) else { return false }
            guard let prefixes = r.idPrefixes ?? idPrefixes, !prefixes.isEmpty else { return true }
            return prefixes.contains { !$0.isEmpty && (idPrefix == $0 || idPrefix.hasPrefix($0)) }
        }
    }

    /// The content types it streams that Bluebox plays (by IMDb or TMDB ID).
    public var streamTypes: [String] {
        ["movie", "series"].filter { offersStreams(type: $0, idPrefix: "tt") || offersStreams(type: $0, idPrefix: "tmdb:") }
    }

    /// Whether the add-on declares Stremio `subtitles` resource support.
    public var offersSubtitles: Bool {
        resources.contains { r in
            guard r.name == "subtitles" else { return false }
            let types = r.types ?? self.types
            return types.isEmpty || types.contains("movie") || types.contains("series")
        }
    }

    /// Whether the add-on declares live TV or channel streams.
    public var offersLiveStreams: Bool {
        resources.contains { r in
            guard r.name == "stream" else { return false }
            let types = r.types ?? self.types
            return types.contains { AddonCatalog.liveTypes.contains($0) }
        }
    }

    public var subtitleTypes: [String] {
        ["movie", "series"].filter { offers("subtitles", type: $0, idPrefix: "tt") }
    }
}

// MARK: - Requests

/// What to ask an add-on for.
public struct StreamRequest: Sendable, Hashable {
    public var imdbID: String
    public var season: Int?
    public var episode: Int?

    public init(imdbID: String, season: Int? = nil, episode: Int? = nil) {
        self.imdbID = imdbID; self.season = season; self.episode = episode
    }

    public var type: String { season != nil ? "series" : "movie" }

    /// "tt0944947:1:2" for an episode, "tt1727587" for a movie.
    public var stremioID: String {
        guard let season, let episode else { return imdbID }
        return "\(imdbID):\(season):\(episode)"
    }

    /// `{base}/stream/{type}/{id}.json`.
    public func url(base: URL) -> URL {
        base.appending(path: "stream").appending(path: type).appending(path: stremioID + ".json")
    }
}

public enum AddonURL {
    /// Turns what someone pasted ("stremio://host/config/manifest.json",
    /// "https://host/manifest.json", "host/config") into the add-on's base
    /// URL, which `/manifest.json` and `/stream/…` are appended to.
    public static func base(from input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { throw AddonError.invalidAddonURL }
        if text.lowercased().hasPrefix("stremio://") {
            text = "https://" + text.dropFirst("stremio://".count)
        } else if !text.contains("://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty else { throw AddonError.invalidAddonURL }
        // Plain HTTP only for the local network or VPN (a self-hosted add-on).
        if scheme == "http", !Self.isLocalHost(host) {
            components.scheme = "https"
        }
        components.query = nil
        components.fragment = nil
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let loweredPath = path.lowercased()
        if loweredPath.hasSuffix("/manifest.json") { path.removeLast("/manifest.json".count) }
        else if loweredPath == "manifest.json" { path = "" }
        else if loweredPath.hasSuffix("/configure") { path.removeLast("/configure".count) }
        else if loweredPath == "configure" { path = "" }
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        guard let url = components.url else { throw AddonError.invalidAddonURL }
        return url
    }

    /// True for loopback, mDNS `.local`, RFC 1918 LAN IPs, and Tailscale CGNAT (`100.64.0.0/10`).
    static func isLocalHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h == "127.0.0.1" || h == "::1" || h == "[::1]" || h.hasSuffix(".local") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return parts[0] == 10
            || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1]))
            || (parts[0] == 100 && (64...127).contains(parts[1]))
    }

    /// The host, for showing a custom add-on without its configuration (which may hold keys).
    public static func displayHost(_ base: String) -> String {
        URL(string: base)?.host ?? base
    }

    /// `scheme://host[:port]`, without the path, query or anything else that
    /// can hold an add-on's configuration. What preferences, sync, logs and
    /// exports may keep.
    public static func origin(_ link: String) -> String {
        guard let c = URLComponents(string: link), let scheme = c.scheme, let host = c.host else { return "" }
        return "\(scheme)://\(host)" + (c.port.map { ":\($0)" } ?? "")
    }
}

// MARK: - Stream responses

/// What an add-on's stream response held: playable releases, and messages
/// add-ons send as fake streams ("Invalid Real-Debrid key", "Non-debrid
/// searches disabled").
public struct StreamResponse: Sendable, Equatable {
    public var releases: [AddonRelease]
    public var notices: [String]

    /// True when the add-on's only answer was that the debrid key is wrong.
    public var debridRejected: Bool {
        releases.isEmpty && notices.contains(where: StreamParser.isKeyProblem)
    }
}

/// Decodes stream responses.
public enum StreamParser {
    /// One stream as the docs describe it. Numbers are read leniently, as
    /// some add-ons send `fileIdx` or `videoSize` as strings or floats.
    struct Wire: Decodable {
        var url: String?
        var infoHash: String?
        var fileIdx: Int?
        var ytId: String?
        var externalUrl: String?
        var nzbUrl: String?
        var name: String?
        var title: String?
        var description: String?
        var sources: [String]?
        var subtitles: [StreamSubtitle] = []
        var behaviorHints: Hints?

        struct Hints: Decodable {
            var bingeGroup: String?
            var filename: String?
            var videoSize: Int64?
            var videoHash: String?
            var notWebReady: Bool?
            var requestHeaders: [String: String] = [:]

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: Keys.self)
                bingeGroup = try? c.decodeIfPresent(String.self, forKey: .bingeGroup)
                filename = try? c.decodeIfPresent(String.self, forKey: .filename)
                videoSize = StreamParser.lenientInt(c, .videoSize, in: 0...ReleaseNameParser.maxSizeBytes)
                videoHash = try? c.decodeIfPresent(String.self, forKey: .videoHash)
                notWebReady = try? c.decodeIfPresent(Bool.self, forKey: .notWebReady)
                if let headers = try? c.nestedContainer(keyedBy: Keys.self, forKey: .proxyHeaders),
                   let raw = try? headers.nestedContainer(keyedBy: AnyKey.self, forKey: .request) {
                    var clean: [String: String] = [:]
                    for codingKey in raw.allKeys where clean.count < 16 {
                        guard let v = try? raw.decode(String.self, forKey: codingKey) else { continue }
                        let key = codingKey.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        let val = v.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !key.isEmpty, !val.isEmpty, key.count <= 128, val.count <= 2048,
                              !key.contains("\r"), !key.contains("\n"), !val.contains("\r"), !val.contains("\n") else { continue }
                        clean[key] = val
                    }
                    requestHeaders = clean
                }
            }

            private struct AnyKey: CodingKey {
                var stringValue: String
                var intValue: Int?
                init?(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { self.intValue = intValue; self.stringValue = String(intValue) }
            }

            enum Keys: String, CodingKey { case bingeGroup, filename, videoSize, videoHash, notWebReady, proxyHeaders, request }
        }

        private struct WireSubtitle: Decodable {
            let value: StreamSubtitle?
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: Keys.self)
                guard let urlStr = try? c.decodeIfPresent(String.self, forKey: .url),
                      let url = URL(string: urlStr),
                      let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
                    value = nil; return
                }
                let lang = (try? c.decodeIfPresent(String.self, forKey: .lang)) ?? "und"
                let id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? url.absoluteString
                value = StreamSubtitle(id: id, url: url, lang: lang)
            }
            enum Keys: String, CodingKey { case id, url, lang }
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            url = try? c.decodeIfPresent(String.self, forKey: .url)
            infoHash = try? c.decodeIfPresent(String.self, forKey: .infoHash)
            fileIdx = StreamParser.lenientInt(c, .fileIdx, in: 0...StreamParser.maxFileIndex).map(Int.init)
            ytId = try? c.decodeIfPresent(String.self, forKey: .ytId)
            externalUrl = try? c.decodeIfPresent(String.self, forKey: .externalUrl)
            nzbUrl = try? c.decodeIfPresent(String.self, forKey: .nzbUrl)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            title = try? c.decodeIfPresent(String.self, forKey: .title)
            description = try? c.decodeIfPresent(String.self, forKey: .description)
            sources = try? c.decodeIfPresent([String].self, forKey: .sources)
            subtitles = ((try? c.decodeIfPresent([WireSubtitle].self, forKey: .subtitles)) ?? []).compactMap(\.value)
            behaviorHints = try? c.decodeIfPresent(Hints.self, forKey: .behaviorHints)
        }

        enum Keys: String, CodingKey {
            case url, infoHash, fileIdx, ytId, externalUrl, nzbUrl, name, title, description, sources, subtitles, behaviorHints
        }
    }

    /// The most streams read from one answer; the rest are ignored.
    static let maxStreams = 2_000
    /// The highest `fileIdx` believed (a season pack has hundreds of files, not millions).
    static let maxFileIndex: Int64 = 100_000

    /// `{ "streams": [...] }`, skipping entries that don't decode, and
    /// stopping after `maxStreams`.
    struct Envelope: Decodable {
        var streams: [Wire]

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            guard c.contains(.streams) else { throw AddonError.unexpectedResponse }
            if (try? c.decodeNil(forKey: .streams)) == true {
                streams = []
                return
            }
            var list = try c.nestedUnkeyedContainer(forKey: .streams)
            var out: [Wire] = []
            while !list.isAtEnd, out.count < StreamParser.maxStreams {
                if let wire = try? list.decode(Wire.self) { out.append(wire) } else { _ = try? list.decode(Skip.self) }
            }
            streams = out
        }

        /// Consumes any JSON value (object, array, primitive, or null) so the
        /// unkeyed container always advances even on malformed entries.
        struct Skip: Decodable {
            init(from decoder: any Decoder) throws {
                if let single = try? decoder.singleValueContainer() {
                    if single.decodeNil() { return }
                    if (try? single.decode(Bool.self)) != nil { return }
                    if (try? single.decode(Double.self)) != nil { return }
                    if (try? single.decode(String.self)) != nil { return }
                }
                if var array = try? decoder.unkeyedContainer() {
                    while !array.isAtEnd { _ = try? array.decode(Skip.self) }
                    return
                }
                if let dict = try? decoder.container(keyedBy: AnyKey.self) {
                    for key in dict.allKeys { _ = try? dict.decode(Skip.self, forKey: key) }
                }
            }
            struct AnyKey: CodingKey {
                var stringValue: String
                var intValue: Int?
                init?(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { self.intValue = intValue; self.stringValue = String(intValue) }
            }
        }
        enum Keys: String, CodingKey { case streams }
    }

    /// A whole number in `range`, written as a number or a string. Fractions,
    /// values outside `range` and anything unreadable are nil (`SafeNumber`),
    /// never a trap.
    static func lenientInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, in range: ClosedRange<Int64>) -> Int64? {
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return range.contains(v) ? v : nil }
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return SafeNumber.int64(v, in: range) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return SafeNumber.int64(s, in: range) }
        return nil
    }

    /// Parses a stream response from one add-on.
    public static func parse(_ data: Data, addonID: String? = nil, addonName: String? = nil) throws -> StreamResponse {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw AddonError.unexpectedResponse
        }
        var releases: [AddonRelease] = []
        var notices: [String] = []
        for wire in envelope.streams {
            switch classify(wire) {
            case .release:
                if let release = release(from: wire, addonID: addonID, addonName: addonName) { releases.append(release) }
            case .notice(let text):
                notices.append(text)
            case .unsupported:
                continue
            }
        }
        return StreamResponse(releases: releases, notices: notices)
    }

    enum Kind: Equatable { case release, notice(String), unsupported }

    /// Words add-ons use in streams that are really messages.
    static let noticeWords = [
        "invalid", "expired", "unauthori", "not configured", "disabled", "error", "failed", "limit reached",
        "rate limit", "no results", "api key", "apikey", "token", "subscription", "premium required",
        "configure", "not premium", "blocked", "forbidden",
    ]
    static let noticeGlyphs = ["⛔", "❌", "⚠", "🚫", "❗"]

    static func classify(_ wire: Wire) -> Kind {
        let text = [wire.name, wire.title, wire.description].compactMap { $0 }.joined(separator: " ")
        if let hash = wire.infoHash, isInfoHash(hash) { return .release }
        if let link = wire.url, let url = URL(string: link), let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            // A link whose label is a warning or info card (like "Tip: Use an external player" or "Note: Starts in 19 min"),
            // with no file name or size: a message, not a playable stream.
            let lowered = text.lowercased()
            let loweredName = (wire.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let lastComponent = url.lastPathComponent.lowercased()
            let hasFile = wire.behaviorHints?.filename != nil || (wire.behaviorHints?.videoSize ?? 0) > 0
            let hasSize = hasFile || ReleaseNameParser.statistics(in: text).sizeBytes != nil
            let isInfoCard = loweredName.hasPrefix("tip:") || loweredName.hasPrefix("note:")
                || loweredName.hasPrefix("starts in ") || lastComponent == "health"
            // Add-ons like AIOStreams/MediaFusion put ❌ or ⚠️ in labels of real playable streams
            // (e.g. "❌ Uncached", "⚠️ HDR"); only treat glyphs as notices when there is no file/size metadata
            // or when it looks like a key/error notice.
            let looksLikeNotice = isInfoCard
                || lastComponent.hasPrefix("failed")
                || isKeyProblem(text)
                || (!hasSize && noticeGlyphs.contains(where: text.contains))
                || (!hasSize && noticeWords.contains(where: lowered.contains))
            return looksLikeNotice ? .notice(text.trimmingCharacters(in: .whitespacesAndNewlines)) : .release
        }
        if wire.ytId != nil || wire.externalUrl != nil || wire.nzbUrl != nil { return .unsupported }
        return text.isEmpty ? .unsupported : .notice(text)
    }

    static func isKeyProblem(_ notice: String) -> Bool {
        let t = notice.lowercased()
        return (t.contains("invalid") || t.contains("expired") || t.contains("unauthori") || t.contains("wrong"))
            && (t.contains("key") || t.contains("token") || t.contains("debrid") || t.contains("account"))
    }

    static func isInfoHash(_ s: String) -> Bool {
        (s.count == 40 && s.allSatisfy(\.isHexDigit)) || (s.count == 32 && s.allSatisfy { $0.isLetter || ("2"..."7").contains($0) })
    }

    /// Base32 info hashes (32 characters) as hex.
    static func hexHash(_ s: String) -> String {
        guard s.count == 32 else { return s.lowercased() }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0, value = 0
        var bytes: [UInt8] = []
        for ch in s.uppercased() {
            guard let index = alphabet.firstIndex(of: ch) else { return s.lowercased() }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((value >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func release(from wire: Wire, addonID: String?, addonName: String?) -> AddonRelease? {
        let label = wire.name ?? ""
        // `description` replaces the older `title`; some add-ons send both.
        let text = wire.description ?? wire.title ?? ""
        let hints = wire.behaviorHints
        let trackers = (wire.sources ?? []).compactMap { s -> String? in
            s.hasPrefix("tracker:") ? String(s.dropFirst("tracker:".count)) : nil
        }
        let info = ReleaseNameParser.parse(label: label, description: text, filename: hints?.filename)
        if let hash = wire.infoHash, isInfoHash(hash) {
            let hex = hexHash(hash)
            let index = wire.fileIdx.flatMap { $0 >= 0 ? $0 : nil }
            return AddonRelease(id: "\(hex):\(index ?? -1)", title: text, name: label, infoHash: hex, fileIndex: index,
                                trackers: trackers, seeders: nil, sizeText: nil, resolution: nil, container: nil, url: nil,
                                addonID: addonID, addonName: addonName, info: info, cache: .unknown,
                                bingeGroup: hints?.bingeGroup, filename: hints?.filename, videoSize: hints?.videoSize,
                                videoHash: hints?.videoHash, subtitles: wire.subtitles)
        }
        guard let link = wire.url, let url = URL(string: link) else { return nil }
        // Hash the link instead of using the raw URL as the ID so debrid API
        // keys embedded in add-on URLs never leak into persisted DownloadRecords.
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return AddonRelease(id: "link:\(digest)", title: text, name: label, infoHash: nil, fileIndex: nil,
                            trackers: [], seeders: nil, sizeText: nil, resolution: nil, container: nil, url: url,
                            addonID: addonID, addonName: addonName, info: info, cache: cacheMarker(label + " " + text),
                            bingeGroup: hints?.bingeGroup, filename: hints?.filename, videoSize: hints?.videoSize,
                            videoHash: hints?.videoHash, requestHeaders: hints?.requestHeaders ?? [:],
                            notWebReady: hints?.notWebReady == true, subtitles: wire.subtitles)
    }

    /// Debrid add-ons mark cached links: "[RD+]", "[RD +]", "[TB ⚡]", "⚡", "✅", "☁️";
    /// and links the service must fetch first: "[RD download]", "[RD⬇️]", "⏳", "uncached".
    static func cacheMarker(_ text: String) -> CacheState {
        let lowered = text.lowercased()
        if text.contains("⬇") || text.contains("⏳") || lowered.contains(" download]") || lowered.contains("uncached") {
            return .uncached
        }
        if text.contains("⚡") || text.contains("✅") || text.contains("☁") || text.contains("🟢") { return .cached }
        // "[RD+]", "[RD +]", "[PM+]", "[AD+]", "[TORBOX+]" …
        if text.range(of: #"\[[A-Za-z0-9]{2,8}\s*[\+⚡]\]"#, options: .regularExpression) != nil { return .cached }
        if lowered.contains("cached") { return .cached }
        return .unknown
    }
}
