import Foundation

/// Versioned `.blueboxbackup` JSON envelope for exporting, restoring, and LAN-transferring
/// a Bluebox setup (profiles, home layouts, preferences, non-secret sources, add-on metadata,
/// optional local library, and optional passphrase-encrypted secrets).
public struct BackupSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let fileExtension = "blueboxbackup"

    public var schemaVersion: Int
    public var exportedAt: Date
    public var appVersion: String
    public var profiles: [Profile]
    /// Per-profile ordered home row / catalog layout identifiers (profile ID -> row IDs).
    public var homeLayouts: [String: [String]]
    /// Non-secret preference values (preference key -> raw UTF-8 JSON string).
    public var preferences: [String: String]
    /// Media source configurations with any secret-bearing fields stripped.
    public var nonSecretSources: [SourceConfiguration]
    /// Installed add-on metadata with secret-bearing manifest URLs stripped to origin only.
    public var addonMetadata: [BackupAddonMetadata]
    /// Optional local library (My List, watch progress, custom lists and entries).
    public var library: BackupLibrary?
    /// Optional passphrase-encrypted API keys, custom add-on manifest links, and server credentials.
    /// Never contains plaintext secrets.
    public var encryptedSecrets: EncryptedSecretsBox?

    public init(
        schemaVersion: Int = BackupSnapshot.currentSchemaVersion,
        exportedAt: Date = Date(),
        appVersion: String = "1.0",
        profiles: [Profile] = [],
        homeLayouts: [String: [String]] = [:],
        preferences: [String: String] = [:],
        nonSecretSources: [SourceConfiguration] = [],
        addonMetadata: [BackupAddonMetadata] = [],
        library: BackupLibrary? = nil,
        encryptedSecrets: EncryptedSecretsBox? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.profiles = profiles
        self.homeLayouts = homeLayouts
        self.preferences = preferences
        self.nonSecretSources = nonSecretSources.map(Self.sanitizingSource)
        self.addonMetadata = addonMetadata.map(Self.sanitizingAddon)
        self.library = library
        self.encryptedSecrets = encryptedSecrets
    }

    // MARK: - Schema validation & serialization

    private struct SchemaHeader: Decodable {
        let schemaVersion: Int
    }

    /// Encodes this snapshot to deterministic, pretty-printed `.blueboxbackup` JSON.
    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    private static func accepts(_ url: URL) -> Bool {
        url.isFileURL && [fileExtension, "json"].contains(url.pathExtension.lowercased())
    }

    /// Files can copy into Documents even when it won't hand a selection
    /// to the picker. List names only until the user chooses a backup.
    public static func localBackups(in folder: URL) throws -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                            options: .skipsHiddenFiles)
            .filter { url in
                guard accepts(url), let values = try? url.resourceValues(forKeys: keys) else { return false }
                return values.isRegularFile == true && values.isSymbolicLink != true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
    }

    public static func readBackup(at url: URL) throws -> BackupSnapshot {
        guard accepts(url) else {
            throw BackupSnapshotError.invalidFormat
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        // Files may need to materialize a provider's item. Finish reading
        // the bytes before returning access to the other app.
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            result = Result { try Data(contentsOf: readable) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw BackupSnapshotError.invalidFormat }
        return try decode(from: result.get())
    }

    /// Decodes a `.blueboxbackup` JSON payload, rejecting unknown future schema versions cleanly.
    public static func decode(from data: Data) throws -> BackupSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let header: SchemaHeader
        do {
            header = try decoder.decode(SchemaHeader.self, from: data)
        } catch {
            throw BackupSnapshotError.invalidFormat
        }

        guard header.schemaVersion >= 1 else {
            throw BackupSnapshotError.invalidFormat
        }
        guard header.schemaVersion <= currentSchemaVersion else {
            throw BackupSnapshotError.unsupportedSchemaVersion(header.schemaVersion)
        }

        do {
            var snapshot = try decoder.decode(BackupSnapshot.self, from: data)
            // Defense in depth: re-sanitize any URLs/sources on decode.
            snapshot.nonSecretSources = snapshot.nonSecretSources.map(sanitizingSource)
            snapshot.addonMetadata = snapshot.addonMetadata.map(sanitizingAddon)
            return snapshot
        } catch let error as BackupSnapshotError {
            throw error
        } catch {
            throw BackupSnapshotError.invalidFormat
        }
    }

    // MARK: - Secret redaction helpers

    /// Strips path, query, fragment, and userinfo from a URL string, leaving only `scheme://host[:port]`.
    /// Prevents custom Stremio add-on manifest links (which often embed debrid keys in the path)
    /// from ever appearing in unencrypted `addonMetadata`.
    public static func originOnly(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let normalized = trimmed.hasPrefix("stremio://")
            ? "https://" + trimmed.dropFirst("stremio://".count)
            : trimmed
        guard var components = URLComponents(string: normalized),
              let scheme = components.scheme, !scheme.isEmpty,
              let host = components.host, !host.isEmpty else {
            return ""
        }
        components.user = nil
        components.password = nil
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.string ?? "\(scheme)://\(host)"
    }

    /// Removes any secret-looking keys (tokens, passwords, api keys, bookmarks) from a source configuration.
    public static func sanitizingSource(_ source: SourceConfiguration) -> SourceConfiguration {
        let secretFragments = ["token", "password", "secret", "apikey", "api_key", "key", "auth", "cookie", "bookmark"]
        var copy = source
        copy.settings = source.settings.filter { key, _ in
            let lowered = key.lowercased()
            return !secretFragments.contains { lowered.contains($0) }
        }
        return copy
    }

    /// Ensures an add-on metadata record never stores a full secret-bearing manifest URL.
    public static func sanitizingAddon(_ addon: BackupAddonMetadata) -> BackupAddonMetadata {
        var copy = addon
        if copy.kind == .custom {
            copy.origin = originOnly(addon.origin)
        }
        return copy
    }

    /// Human-readable counts for the Restore diff preview.
    public var diffSummary: BackupDiffSummary {
        let activeProfiles = profiles.filter { !$0.isRemoved }.count
        let watchlistCount = library?.watchlist.filter { !$0.isRemoved }.count ?? 0
        let progressCount = library?.progress.count ?? 0
        let customListCount = library?.lists.filter { !$0.isRemoved }.count ?? 0
        return BackupDiffSummary(
            profileCount: activeProfiles,
            addonCount: addonMetadata.count,
            settingCount: preferences.count,
            sourceCount: nonSecretSources.count,
            watchlistCount: watchlistCount,
            progressCount: progressCount,
            customListCount: customListCount,
            hasEncryptedSecrets: encryptedSecrets != nil
        )
    }
}

/// Non-secret metadata for an installed add-on. Custom add-ons store only their origin
/// (`https://host`); full manifest URLs live exclusively in `EncryptedSecretsBox`.
public struct BackupAddonMetadata: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case preset
        case custom
    }

    public var id: String
    public var kind: Kind
    /// For `.preset`, the preset raw value (e.g. `"torrentio"`). For `.custom`, origin only (`https://host`).
    public var origin: String
    public var name: String
    public var isEnabled: Bool
    public var version: String?
    public var summary: String?
    public var types: [String]
    public var catalogsOnly: Bool?
    public var profiles: Set<String>?

    public init(
        id: String,
        kind: Kind,
        origin: String,
        name: String,
        isEnabled: Bool = true,
        version: String? = nil,
        summary: String? = nil,
        types: [String] = ["movie", "series"],
        catalogsOnly: Bool? = nil,
        profiles: Set<String>? = nil
    ) {
        self.id = id
        self.kind = kind
        self.origin = kind == .custom ? BackupSnapshot.originOnly(origin) : origin
        self.name = name
        self.isEnabled = isEnabled
        self.version = version
        self.summary = summary
        self.types = types
        self.catalogsOnly = catalogsOnly
        self.profiles = profiles
    }
}

/// Optional local library payload included in a backup snapshot when opted in.
public struct BackupLibrary: Codable, Equatable, Sendable {
    public var watchlist: [WatchlistEntry]
    public var progress: [WatchProgress]
    public var lists: [UserList]
    public var listEntries: [ListEntry]

    public init(
        watchlist: [WatchlistEntry] = [],
        progress: [WatchProgress] = [],
        lists: [UserList] = [],
        listEntries: [ListEntry] = []
    ) {
        self.watchlist = watchlist
        self.progress = progress
        self.lists = lists
        self.listEntries = listEntries
    }

    public var isEmpty: Bool {
        watchlist.isEmpty && progress.isEmpty && lists.isEmpty && listEntries.isEmpty
    }
}

/// Authenticated-encryption container for secrets inside a `.blueboxbackup` file.
/// Key is derived via PBKDF2-HMAC-SHA256 (`CommonCrypto`) and sealed with AES-256-GCM (`CryptoKit`).
public struct EncryptedSecretsBox: Codable, Equatable, Sendable {
    public static let standardAlgorithm = "PBKDF2-HMAC-SHA256+AES-256-GCM"

    public var algorithm: String
    public var iterations: Int
    public var salt: Data
    public var nonce: Data
    public var ciphertext: Data
    public var tag: Data

    public init(
        algorithm: String = EncryptedSecretsBox.standardAlgorithm,
        iterations: Int,
        salt: Data,
        nonce: Data,
        ciphertext: Data,
        tag: Data
    ) {
        self.algorithm = algorithm
        self.iterations = iterations
        self.salt = salt
        self.nonce = nonce
        self.ciphertext = ciphertext
        self.tag = tag
    }
}

/// Plaintext secrets payload that is ONLY ever serialized inside `EncryptedSecretsBox`.
public struct BackupSecretsPayload: Codable, Equatable, Sendable {
    /// Keychain account name -> secret value (TMDB, OMDb, RPDB, OpenSubtitles, Subdl, Debrid).
    public var apiKeys: [String: String]
    /// Custom add-on ID -> full manifest URL.
    public var addonLinks: [String: String]
    /// Media source ID -> credential / access token.
    public var sourceSecrets: [String: String]
    /// Optional `bluebox://connect?...` server link.
    public var connectLink: String?

    public init(
        apiKeys: [String: String] = [:],
        addonLinks: [String: String] = [:],
        sourceSecrets: [String: String] = [:],
        connectLink: String? = nil
    ) {
        self.apiKeys = apiKeys
        self.addonLinks = addonLinks
        self.sourceSecrets = sourceSecrets
        self.connectLink = connectLink
    }

    public var isEmpty: Bool {
        apiKeys.isEmpty && addonLinks.isEmpty && sourceSecrets.isEmpty && (connectLink?.isEmpty ?? true)
    }

    public var totalCount: Int {
        apiKeys.count + addonLinks.count + sourceSecrets.count + (connectLink != nil ? 1 : 0)
    }
}

/// How a restored snapshot is applied to the current device.
public enum BackupRestoreMode: String, CaseIterable, Identifiable, Sendable {
    /// Keeps existing local items and merges incoming records (newest wins).
    case merge
    /// Replaces local profiles, settings, add-ons, and (if present) library with the snapshot.
    case replace

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .merge: "Merge"
        case .replace: "Replace"
        }
    }

    public var summary: String {
        switch self {
        case .merge: "Combines the backup with what's already on this device."
        case .replace: "Replaces this device's settings, add-ons, and included library with the backup."
        }
    }
}

/// Summary counts shown in the Restore diff preview.
public struct BackupDiffSummary: Equatable, Sendable {
    public var profileCount: Int
    public var addonCount: Int
    public var settingCount: Int
    public var sourceCount: Int
    public var watchlistCount: Int
    public var progressCount: Int
    public var customListCount: Int
    public var hasEncryptedSecrets: Bool

    public init(
        profileCount: Int,
        addonCount: Int,
        settingCount: Int,
        sourceCount: Int,
        watchlistCount: Int,
        progressCount: Int,
        customListCount: Int,
        hasEncryptedSecrets: Bool
    ) {
        self.profileCount = profileCount
        self.addonCount = addonCount
        self.settingCount = settingCount
        self.sourceCount = sourceCount
        self.watchlistCount = watchlistCount
        self.progressCount = progressCount
        self.customListCount = customListCount
        self.hasEncryptedSecrets = hasEncryptedSecrets
    }

    /// Compact dot-separated overview (e.g. "2 profiles · 4 add-ons · 18 settings · 142 My List titles").
    public var headline: String {
        var parts: [String] = []
        if profileCount > 0 {
            parts.append(profileCount == 1 ? "1 profile" : "\(profileCount) profiles")
        }
        if addonCount > 0 {
            parts.append(addonCount == 1 ? "1 add-on" : "\(addonCount) add-ons")
        }
        if settingCount > 0 {
            parts.append(settingCount == 1 ? "1 setting" : "\(settingCount) settings")
        }
        if watchlistCount > 0 {
            parts.append(watchlistCount == 1 ? "1 My List title" : "\(watchlistCount) My List titles")
        }
        if parts.isEmpty {
            return "Empty backup"
        }
        return parts.joined(separator: " · ")
    }
}

public enum BackupSnapshotError: LocalizedError, Equatable, Sendable {
    case invalidFormat
    case unsupportedSchemaVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "This file isn't a valid Bluebox backup."
        case .unsupportedSchemaVersion(let version):
            return "This backup uses a newer format (version \(version)) than this version of Bluebox supports. Update Bluebox to restore it."
        }
    }
}
