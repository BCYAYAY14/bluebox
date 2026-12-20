//
//  StremioAccountClient.swift
//  Bluebox
//
//  Authenticates with Stremio's public account API to import installed add-ons
//  and library items (watchlist + watch progress). Passwords are used only for
//  the single login request and are never persisted.
//

import Domain
import Foundation

// MARK: - Errors

public enum StremioAccountError: LocalizedError, Sendable, Equatable {
    case invalidCredentials
    case emptyAuthKey
    case invalidEmailOrPassword
    case apiError(String)
    case badStatus(Int)
    case unexpectedResponse
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .invalidCredentials:
            "Enter your Stremio email and password, or paste an existing auth key."
        case .emptyAuthKey:
            "Paste a valid Stremio auth key."
        case .invalidEmailOrPassword:
            "Stremio rejected those credentials. Check your email and password."
        case .apiError(let message):
            message
        case .badStatus(let code):
            "Stremio responded with an error (HTTP \(code)). Try again in a moment."
        case .unexpectedResponse:
            "Stremio returned an unexpected response. Try again shortly."
        case .timedOut:
            "Stremio took too long to answer. Try again in a moment."
        }
    }
}

// MARK: - Remote Models

/// Result of authenticating with Stremio (email/password or pasted authKey).
public struct StremioSession: Sendable, Equatable {
    public let authKey: String
    public let email: String?

    public init(authKey: String, email: String? = nil) {
        self.authKey = authKey
        self.email = email
    }
}

/// One add-on returned by `addonCollectionGet`.
public struct StremioRemoteAddon: Sendable, Equatable, Identifiable {
    public struct Flags: Decodable, Sendable, Equatable {
        public var official: Bool?
        public var protected: Bool?

        public init(official: Bool? = nil, protected: Bool? = nil) {
            self.official = official
            self.protected = protected
        }
    }

    public var transportUrl: String
    public var manifest: AddonManifest
    public var flags: Flags?

    public var id: String { "\(manifest.id)|\(transportUrl)" }

    public init(transportUrl: String, manifest: AddonManifest, flags: Flags? = nil) {
        self.transportUrl = transportUrl
        self.manifest = manifest
        self.flags = flags
    }
}

/// One library entry returned by `datastoreGet` (`collection: "libraryItem"`).
public struct StremioLibraryItem: Sendable, Equatable, Identifiable {
    public struct WatchState: Sendable, Equatable {
        public var lastWatched: Date?
        /// Playback position in milliseconds (Stremio convention).
        public var timeOffsetMs: Double?
        /// Total duration in milliseconds (Stremio convention).
        public var durationMs: Double?
        public var timesWatched: Int
        public var flaggedWatched: Int
        /// For series, Stremio stores the latest watched episode as `"tt1234567:season:episode"`.
        public var videoID: String?

        public init(
            lastWatched: Date? = nil,
            timeOffsetMs: Double? = nil,
            durationMs: Double? = nil,
            timesWatched: Int = 0,
            flaggedWatched: Int = 0,
            videoID: String? = nil
        ) {
            self.lastWatched = lastWatched
            self.timeOffsetMs = timeOffsetMs
            self.durationMs = durationMs
            self.timesWatched = timesWatched
            self.flaggedWatched = flaggedWatched
            self.videoID = videoID
        }
    }

    public var id: String
    public var name: String
    public var type: String
    public var poster: String?
    public var removed: Bool
    public var temp: Bool
    public var ctime: Date?
    public var mtime: Date?
    public var state: WatchState?

    public init(
        id: String,
        name: String,
        type: String,
        poster: String? = nil,
        removed: Bool = false,
        temp: Bool = false,
        ctime: Date? = nil,
        mtime: Date? = nil,
        state: WatchState? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.poster = poster
        self.removed = removed
        self.temp = temp
        self.ctime = ctime
        self.mtime = mtime
        self.state = state
    }

    /// Whether this entry belongs in the user's watchlist/library (not removed, not temporary history-only).
    public var isInWatchlist: Bool { !removed && !temp }
}

// MARK: - Client

/// Client for Stremio's public account API (`login`, `addonCollectionGet`, `datastoreGet`).
public struct StremioAccountClient: Sendable {
    public static let defaultAPIBase = URL(string: "https://api.strem.io/api")!

    public let transport: any AddonTransport
    public let apiBase: URL

    public init(
        transport: any AddonTransport = URLSessionAddonTransport(),
        apiBase: URL = StremioAccountClient.defaultAPIBase
    ) {
        self.transport = transport
        self.apiBase = apiBase
    }

    /// Authenticates with email and password against `POST /api/login`.
    /// The password is used only for this request body and is never stored or persisted.
    public func login(email: String, password: String, timeout: TimeInterval = 15) async throws -> StremioSession {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            throw StremioAccountError.invalidCredentials
        }
        let body = LoginRequest(email: trimmedEmail, password: password)
        let data = try await post(path: "login", body: body, timeout: timeout)
        let envelope: APIEnvelope<LoginResult>
        do {
            envelope = try JSONDecoder().decode(APIEnvelope<LoginResult>.self, from: data)
        } catch {
            throw StremioAccountError.unexpectedResponse
        }
        if let err = envelope.error {
            throw Self.mapAPIError(err, isLogin: true)
        }
        guard let result = envelope.result, !result.authKey.isEmpty else {
            throw StremioAccountError.unexpectedResponse
        }
        return StremioSession(authKey: result.authKey, email: result.user?.email ?? trimmedEmail)
    }

    /// Creates a session directly from an existing pasted `authKey` without logging in.
    public static func session(fromAuthKey rawKey: String) throws -> StremioSession {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StremioAccountError.emptyAuthKey }
        return StremioSession(authKey: trimmed, email: nil)
    }

    /// Fetches the user's installed add-on collection via `POST /api/addonCollectionGet`.
    public func fetchAddonCollection(authKey: String, timeout: TimeInterval = 15) async throws -> [StremioRemoteAddon] {
        let key = authKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw StremioAccountError.emptyAuthKey }
        let body = AddonCollectionRequest(authKey: key)
        let data = try await post(path: "addonCollectionGet", body: body, timeout: timeout)
        let envelope: APIEnvelope<AddonCollectionResult>
        do {
            envelope = try JSONDecoder().decode(APIEnvelope<AddonCollectionResult>.self, from: data)
        } catch {
            throw StremioAccountError.unexpectedResponse
        }
        if let err = envelope.error {
            throw Self.mapAPIError(err, isLogin: false)
        }
        guard let result = envelope.result else {
            throw StremioAccountError.unexpectedResponse
        }
        return result.addons
    }

    /// Fetches the user's library items via `POST /api/datastoreGet` (`collection: "libraryItem"`).
    public func fetchLibraryItems(authKey: String, timeout: TimeInterval = 20) async throws -> [StremioLibraryItem] {
        let key = authKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw StremioAccountError.emptyAuthKey }
        let body = DatastoreGetRequest(authKey: key)
        let data = try await post(path: "datastoreGet", body: body, timeout: timeout)
        let envelope: APIEnvelope<[LenientLibraryItem]>
        do {
            envelope = try JSONDecoder().decode(APIEnvelope<[LenientLibraryItem]>.self, from: data)
        } catch {
            throw StremioAccountError.unexpectedResponse
        }
        if let err = envelope.error {
            throw Self.mapAPIError(err, isLogin: false)
        }
        guard let result = envelope.result else {
            throw StremioAccountError.unexpectedResponse
        }
        return result.compactMap(\.value)
    }

    // MARK: Networking

    private func post<Body: Encodable>(path: String, body: Body, timeout: TimeInterval) async throws -> Data {
        let url = apiBase.appending(path: path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AddonClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(body)

        let transport = self.transport
        let finished = request
        do {
            return try await AddonClient.withDeadline(seconds: timeout) {
                let (data, response) = try await transport.data(for: finished)
                guard (200..<300).contains(response.statusCode) else {
                    if response.statusCode == 401 || response.statusCode == 403 {
                        throw StremioAccountError.invalidEmailOrPassword
                    }
                    throw StremioAccountError.badStatus(response.statusCode)
                }
                return data
            }
        } catch let error as StremioAccountError {
            throw error
        } catch let error as AddonError where error == .timedOut {
            throw StremioAccountError.timedOut
        }
    }

    private static func mapAPIError(_ error: APIErrorPayload, isLogin: Bool) -> StremioAccountError {
        let msg = error.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = msg.lowercased()
        if isLogin && (lower.contains("password") || lower.contains("user") || lower.contains("credential") || lower.contains("not found") || error.code == 1 || error.code == 2) {
            return .invalidEmailOrPassword
        }
        if !msg.isEmpty {
            return .apiError(msg)
        }
        return .unexpectedResponse
    }
}

// MARK: - Wire Decoding

private extension StremioAccountClient {
    struct LoginRequest: Encodable {
        let type = "Login"
        let email: String
        let password: String
        let facebook = false
    }

    struct AddonCollectionRequest: Encodable {
        let type = "AddonCollectionGet"
        let authKey: String
        let update = true
    }

    struct DatastoreGetRequest: Encodable {
        let type = "DatastoreGet"
        let authKey: String
        let collection = "libraryItem"
        let ids: [String] = []
        let all = true
    }

    struct APIErrorPayload: Decodable {
        var code: Int?
        var message: String?
    }

    struct APIEnvelope<Result: Decodable>: Decodable {
        var result: Result?
        var error: APIErrorPayload?
    }

    struct LoginResult: Decodable {
        struct User: Decodable {
            var email: String?
        }
        var authKey: String
        var user: User?
    }

    struct LenientRemoteAddon: Decodable {
        let value: StremioRemoteAddon?

        init(from decoder: any Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            guard let c,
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

    struct AddonCollectionResult: Decodable {
        var addons: [StremioRemoteAddon]

        init(from decoder: any Decoder) throws {
            if let list = try? decoder.singleValueContainer().decode([LenientRemoteAddon].self) {
                addons = list.compactMap(\.value)
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let list = try c.decode([LenientRemoteAddon].self, forKey: .addons)
            addons = list.compactMap(\.value)
        }

        private enum CodingKeys: String, CodingKey { case addons }
    }

    struct LenientLibraryItem: Decodable {
        let value: StremioLibraryItem?

        init(from decoder: any Decoder) throws {
            guard let c = try? decoder.container(keyedBy: CodingKeys.self),
                  let id = try? c.decode(String.self, forKey: .id),
                  !id.isEmpty,
                  let type = try? c.decode(String.self, forKey: .type),
                  !type.isEmpty else {
                value = nil
                return
            }
            let name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? id
            let poster = try? c.decodeIfPresent(String.self, forKey: .poster)
            let removed = (try? c.decodeIfPresent(Bool.self, forKey: .removed)) ?? false
            let temp = (try? c.decodeIfPresent(Bool.self, forKey: .temp)) ?? false
            let ctime = (try? c.decodeIfPresent(String.self, forKey: .ctime)).flatMap(StremioDateParser.parse)
            let mtime = (try? c.decodeIfPresent(String.self, forKey: .mtime)).flatMap(StremioDateParser.parse)
            let state = try? c.decodeIfPresent(WireWatchState.self, forKey: .state)?.asState
            value = StremioLibraryItem(
                id: id,
                name: name,
                type: type,
                poster: poster,
                removed: removed,
                temp: temp,
                ctime: ctime,
                mtime: mtime,
                state: state
            )
        }

        private enum CodingKeys: String, CodingKey {
            case id = "_id", name, type, poster, removed, temp, ctime = "_ctime", mtime = "_mtime", state
        }
    }

    struct WireWatchState: Decodable {
        var lastWatched: String?
        var timeOffset: Double?
        var duration: Double?
        var timesWatched: Int?
        var flaggedWatched: Int?
        var videoID: String?

        private enum CodingKeys: String, CodingKey {
            case lastWatched, timeOffset, duration, timesWatched, flaggedWatched
            case videoID = "video_id"
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lastWatched = try? c.decodeIfPresent(String.self, forKey: .lastWatched)
            timeOffset = try? c.decodeIfPresent(Double.self, forKey: .timeOffset)
            duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
            timesWatched = try? c.decodeIfPresent(Int.self, forKey: .timesWatched)
            flaggedWatched = try? c.decodeIfPresent(Int.self, forKey: .flaggedWatched)
            videoID = try? c.decodeIfPresent(String.self, forKey: .videoID)
        }

        var asState: StremioLibraryItem.WatchState {
            StremioLibraryItem.WatchState(
                lastWatched: lastWatched.flatMap(StremioDateParser.parse),
                timeOffsetMs: timeOffset,
                durationMs: duration,
                timesWatched: timesWatched ?? 0,
                flaggedWatched: flaggedWatched ?? 0,
                videoID: videoID
            )
        }
    }
}

enum StremioDateParser {
    static func parse(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }
}

// MARK: - Pure Deduplication & Merge Planner

/// An add-on discovered in a Stremio account, annotated with whether it can be imported or should be skipped.
public struct StremioAddonImportItem: Sendable, Equatable, Identifiable {
    public enum SkipReason: Sendable, Equatable {
        case builtInCinemeta
        case alreadyInstalled
        case invalidURL
        case needsConfiguration
        case unsupported

        public var badgeTitle: String {
            switch self {
            case .builtInCinemeta: "Built-in"
            case .alreadyInstalled: "Installed"
            case .invalidURL: "Invalid URL"
            case .needsConfiguration: "Configure"
            case .unsupported: "Skipped"
            }
        }

        public var explanation: String {
            switch self {
            case .builtInCinemeta: "Bluebox already includes Cinemeta metadata."
            case .alreadyInstalled: "Already installed in Bluebox."
            case .invalidURL: "The add-on link is not a valid URL."
            case .needsConfiguration: "Needs configuration before it can be installed."
            case .unsupported: "Does not offer movie or series streams or catalogs."
            }
        }
    }

    public var id: String { remote.id }
    public let remote: StremioRemoteAddon
    public let baseURL: URL?
    public let skipReason: SkipReason?

    public var isSelectable: Bool { skipReason == nil }

    public init(remote: StremioRemoteAddon, baseURL: URL?, skipReason: SkipReason?) {
        self.remote = remote
        self.baseURL = baseURL
        self.skipReason = skipReason
    }
}

/// Pure plan for merging a Stremio library into Bluebox without overwriting newer local watch progress.
public struct StremioLibraryMergePlan: Sendable, Equatable {
    public var watchlistToAdd: [Title]
    public var progressToSave: [WatchProgress]
    public var titlesToCache: [Title]
    public var alreadyInWatchlistCount: Int
    public var preservedLocalProgressCount: Int
    public var skippedUnsupportedCount: Int

    public var isEmpty: Bool {
        watchlistToAdd.isEmpty && progressToSave.isEmpty
    }

    public init(
        watchlistToAdd: [Title] = [],
        progressToSave: [WatchProgress] = [],
        titlesToCache: [Title] = [],
        alreadyInWatchlistCount: Int = 0,
        preservedLocalProgressCount: Int = 0,
        skippedUnsupportedCount: Int = 0
    ) {
        self.watchlistToAdd = watchlistToAdd
        self.progressToSave = progressToSave
        self.titlesToCache = titlesToCache
        self.alreadyInWatchlistCount = alreadyInWatchlistCount
        self.preservedLocalProgressCount = preservedLocalProgressCount
        self.skippedUnsupportedCount = skippedUnsupportedCount
    }
}

/// Pure, deterministic deduplication and merge planner for Stremio account imports.
public enum StremioImportPlanner {
    private static let cinemetaIDs: Set<String> = [
        "com.linvo.cinemeta",
        "org.stremio.cinemeta",
        "cinemeta",
    ]

    /// True when the remote add-on is Stremio's built-in Cinemeta metadata provider.
    public static func isBuiltInCinemeta(_ remote: StremioRemoteAddon) -> Bool {
        let manifestID = remote.manifest.id.lowercased()
        if cinemetaIDs.contains(manifestID) || manifestID.contains("cinemeta") {
            return true
        }
        if let url = try? AddonURL.base(from: remote.transportUrl),
           let host = url.host?.lowercased(),
           host.contains("cinemeta.strem.io") || host == "v3-cinemeta.strem.io" {
            return true
        }
        return false
    }

    /// Plans which remote add-ons are importable vs skipped (built-in Cinemeta, already installed, duplicates, invalid).
    public static func planAddons(
        remote: [StremioRemoteAddon],
        existing: AddonSettings
    ) -> [StremioAddonImportItem] {
        var installedLinks = Set(existing.customLinks.values.map { normalizeForComparison($0) })
        // Include preset hosts when no custom configuration path is used so unconfigured preset duplicates are detected.
        var installedPresetHosts = Set<String>()
        for addon in existing.addons {
            if case .preset(let preset) = addon.kind {
                switch preset {
                case .torrentio: installedPresetHosts.insert("torrentio.strem.fun")
                case .stremthru:
                    if let host = URL(string: existing.stremthruHost)?.host?.lowercased() {
                        installedPresetHosts.insert(host)
                    }
                case .comet: installedPresetHosts.insert("comet.elfhosted.com")
                }
            }
        }

        var seenBatch = Set<String>()
        var planned: [StremioAddonImportItem] = []

        for entry in remote {
            if isBuiltInCinemeta(entry) {
                planned.append(StremioAddonImportItem(remote: entry, baseURL: try? AddonURL.base(from: entry.transportUrl), skipReason: .builtInCinemeta))
                continue
            }

            guard let base = try? AddonURL.base(from: entry.transportUrl) else {
                planned.append(StremioAddonImportItem(remote: entry, baseURL: nil, skipReason: .invalidURL))
                continue
            }

            let normalized = normalizeForComparison(base.absoluteString)
            let isBarePresetDuplicate: Bool = {
                guard let host = base.host?.lowercased(), installedPresetHosts.contains(host) else { return false }
                let trimmedPath = base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return trimmedPath.isEmpty
            }()

            if installedLinks.contains(normalized) || isBarePresetDuplicate || !seenBatch.insert(normalized).inserted {
                planned.append(StremioAddonImportItem(remote: entry, baseURL: base, skipReason: .alreadyInstalled))
                continue
            }

            if entry.manifest.behaviorHints?.configurationRequired == true {
                planned.append(StremioAddonImportItem(remote: entry, baseURL: base, skipReason: .needsConfiguration))
                continue
            }

            if entry.manifest.streamTypes.isEmpty && entry.manifest.homeCatalogs.isEmpty {
                planned.append(StremioAddonImportItem(remote: entry, baseURL: base, skipReason: .unsupported))
                continue
            }

            installedLinks.insert(normalized)
            planned.append(StremioAddonImportItem(remote: entry, baseURL: base, skipReason: nil))
        }

        return planned
    }

    /// Extracts a Bluebox `MediaKey` and `TitleKind` from a Stremio library item, or nil if unsupported.
    public static func mediaKey(for item: StremioLibraryItem) -> (key: MediaKey, kind: TitleKind)? {
        let kind: TitleKind
        switch item.type.lowercased() {
        case "movie": kind = .movie
        case "series", "anime": kind = .series
        default: return nil
        }

        let raw = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("tt"), raw.count >= 4 {
            let key: MediaKey = kind == .movie ? .movie(imdbID: raw) : .series(imdbID: raw)
            return (key, kind)
        }
        if raw.lowercased().hasPrefix("tmdb:") {
            let suffix = String(raw.dropFirst("tmdb:".count))
            if let tmdbID = Int(suffix), tmdbID > 0 {
                let key: MediaKey = kind == .movie ? .movie(tmdbID: tmdbID) : .series(tmdbID: tmdbID)
                return (key, kind)
            }
        }
        return nil
    }

    /// Parses a Stremio episode `video_id` such as `"tt0944947:1:2"` into season and episode numbers.
    public static func parseEpisodeVideoID(_ videoID: String) -> (imdbID: String, season: Int, episode: Int)? {
        let parts = videoID.split(separator: ":")
        guard parts.count == 3,
              parts[0].hasPrefix("tt"),
              let season = Int(parts[1]), season >= 0,
              let episode = Int(parts[2]), episode >= 0 else {
            return nil
        }
        return (String(parts[0]), season, episode)
    }

    /// Pure merge planner for Stremio library items (watchlist + watch progress).
    /// Never overwrites newer local watch progress, and never regresses a completed local item to incomplete.
    public static func planLibraryMerge(
        items: [StremioLibraryItem],
        existingWatchlist: Set<MediaKey>,
        existingProgress: [MediaKey: WatchProgress],
        keyResolver: (MediaKey) -> MediaKey = { $0 },
        fallbackDate: Date = Date()
    ) -> StremioLibraryMergePlan {
        var watchlistToAdd: [Title] = []
        var watchlistSeen = existingWatchlist
        var progressByKey: [MediaKey: WatchProgress] = [:]
        var titlesByKey: [MediaKey: Title] = [:]
        var alreadyInWatchlist = 0
        var preservedLocalProgress = 0
        var skippedUnsupported = 0

        let policy = ProgressPolicy.standard

        for item in items {
            guard let (rawKey, kind) = mediaKey(for: item) else {
                skippedUnsupported += 1
                continue
            }
            let resolvedKey = keyResolver(rawKey)
            let poster: Artwork? = item.poster.flatMap { p in
                let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : Artwork(.poster, path: trimmed)
            }
            let title = Title(key: resolvedKey, kind: kind, name: item.name, poster: poster)
            titlesByKey[resolvedKey] = title

            // 1. Watchlist merge
            if item.isInWatchlist {
                if watchlistSeen.contains(resolvedKey) {
                    alreadyInWatchlist += 1
                } else {
                    watchlistSeen.insert(resolvedKey)
                    watchlistToAdd.append(title)
                }
            }

            // 2. Watch progress / completed merge
            guard let state = item.state else { continue }
            let incomingDate = state.lastWatched ?? item.mtime ?? item.ctime ?? fallbackDate
            let positionSec = max(0, (state.timeOffsetMs ?? 0) / 1000.0)
            let durationSec = state.durationMs.flatMap { $0 > 0 ? $0 / 1000.0 : nil }
            let explicitlyCompleted = state.timesWatched > 0 || state.flaggedWatched > 0
            let policyCompleted = policy.isComplete(position: positionSec, duration: durationSec)
            let isCompleted = explicitlyCompleted || policyCompleted

            guard isCompleted || positionSec >= policy.minimumResumePosition else { continue }

            let progressKey: MediaKey
            if kind == .series {
                guard let videoID = state.videoID,
                      let parsed = parseEpisodeVideoID(videoID),
                      let epKey = resolvedKey.episode(season: parsed.season, episode: parsed.episode) else {
                    continue
                }
                progressKey = epKey
            } else {
                progressKey = resolvedKey
            }

            let sanitizedPosition = isCompleted
                ? (durationSec ?? positionSec)
                : policy.sanitize(position: positionSec, duration: durationSec)
            let incoming = WatchProgress(
                key: progressKey,
                position: sanitizedPosition,
                duration: durationSec,
                isCompleted: isCompleted,
                updatedAt: incomingDate
            )

            // Check against local progress: NEVER overwrite newer local progress.
            if let local = existingProgress[progressKey] {
                if local.updatedAt >= incoming.updatedAt {
                    preservedLocalProgress += 1
                    continue
                }
                if local.isCompleted && !incoming.isCompleted {
                    preservedLocalProgress += 1
                    continue
                }
            }

            // Deduplicate within the incoming batch itself (keep the newest).
            if let prev = progressByKey[progressKey] {
                if incoming.updatedAt > prev.updatedAt || (incoming.isCompleted && !prev.isCompleted) {
                    progressByKey[progressKey] = incoming
                }
            } else {
                progressByKey[progressKey] = incoming
            }
        }

        return StremioLibraryMergePlan(
            watchlistToAdd: watchlistToAdd,
            progressToSave: Array(progressByKey.values).sorted { $0.key < $1.key },
            titlesToCache: Array(titlesByKey.values).sorted { $0.key < $1.key },
            alreadyInWatchlistCount: alreadyInWatchlist,
            preservedLocalProgressCount: preservedLocalProgress,
            skippedUnsupportedCount: skippedUnsupported
        )
    }

    private static func normalizeForComparison(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s.lowercased()
    }
}
