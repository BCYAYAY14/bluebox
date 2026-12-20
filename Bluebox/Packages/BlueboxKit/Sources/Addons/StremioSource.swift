//
//  StremioSource.swift
//  Bluebox
//
//  Written for Bluebox from public documentation (the Stremio add-on SDK's
//  protocol docs and the debrid services' APIs). Makes any catalog title
//  playable through Stremio add-ons: torrents stream through libtorrent,
//  debrid links play directly over HTTPS.
//
//  Availability is answered without waiting on the network (a title with an
//  IMDb ID is "available"), so opening a series page doesn't ask the add-ons
//  about every episode. A movie's releases are fetched in the background when
//  its availability is asked for (its page opens), so Play usually finds them
//  ready. The rest happens on Play, when `resolve` runs: every add-on is asked
//  at once (`AddonSearch`), duplicates merged, debrid cache checked where the
//  service allows, and the list ranked (`ReleaseRanker`). Torrents race in
//  small groups; the first whose peers answer plays.
//

import Domain
import Foundation
import TorrentStreaming

/// Shown by the player while a release is found and buffered.
public enum AddonPlaybackStatus: Sendable, Equatable {
    case searching
    /// Opening a debrid link or a release picked by hand.
    case trying(release: String)
    /// A torrent getting ready. `release` names the one playing, or how many
    /// are being tried at once while peers are found.
    case torrent(TorrentStreamStatus, release: String)
    /// `release` didn't start, for `reason`; the next one is being tried.
    /// Collected by the app for the player's words, not shown as a status.
    case movedOn(ReleaseAttempt)
}

/// A release Bluebox tried and moved on from, and why in a few words
/// ("no one is sharing it"), for the loading words and, when none play,
/// the list on the error card.
public struct ReleaseAttempt: Sendable, Equatable, Hashable {
    public var release: String
    public var reason: String
    /// The torrents it stands for (a raced group has several), so recovery
    /// later in the film doesn't go back to them.
    public var hashes: Set<String>

    public init(release: String, reason: String, hashes: Set<String> = []) {
        self.release = release; self.reason = reason; self.hashes = hashes
    }

    /// The few words for why `error` stopped a release.
    public static func reason(for error: Error) -> String {
        switch error {
        case let e as TorrentStreamError:
            switch e {
            case .noPeers: return "No one is sharing it"
            case .stalled: return "The download stopped"
            case .noPlayableFile: return "No video file in it"
            default: return e.localizedDescription
            }
        case let e as DebridLinkError:
            return e.problem.shortReason
        default:
            return (error as? LocalizedError)?.errorDescription ?? "It didn't start"
        }
    }
}

public actor StremioSource: MediaSource {
    public nonisolated let id = SourceID("addons")
    public nonisolated let kind = SourceKind.addons
    public nonisolated let displayName = "Torrents & Debrid"
    public nonisolated let capabilities: SourceCapabilities = [.play, .download]
    /// Add-on searches keep their own per-add-on deadlines (Settings › Add-ons).
    public nonisolated var answersWithin: TimeInterval? { nil }

    /// The variant ID that means "pick the best release when playing".
    public static let bestReleaseID = "best"

    /// Releases tried on Play before giving up.
    static let maxAttempts = 6
    /// How long recovery mid-stream goes on starting other releases before
    /// it gives up and the player says none played.
    static let fallbackLimit: Duration = .seconds(90)
    /// Answers younger than this are used as they are.
    static let freshFor: TimeInterval = 5 * 60
    /// Older answers (up to this age) are used while a fresh search runs in the background.
    static let usableFor: TimeInterval = 30 * 60
    /// Titles whose releases are kept in memory; each can hold hundreds.
    static let cachedTitles = 40
    /// How long `variants(for:)` waits for a title's IMDb ID.
    static let imdbLookupLimit: TimeInterval = 4

    private var settings: AddonSettings
    private var debridKey: String
    private let imdbID: @Sendable (MediaKey) async -> String?
    private let streamer: TorrentStreamer
    private let client: AddonClient
    private let nuvio: NuvioRuntime
    private let health: AddonHealthMonitor
    private let choices: any ShowChoiceStore
    private let prober: any LinkProber
    private var status: (@Sendable (AddonPlaybackStatus) -> Void)?
    /// Set while on mobile data: caps quality and limits torrents (Settings › Mobile Data).
    private var mobileData: MobileDataRanking?
    private var device: DeviceProfile = .typical
    private var audioLanguage: String?
    private var runtime: (@Sendable (MediaKey) async -> Int?)?

    private struct CacheEntry {
        var releases: [AddonRelease]
        var fetched: Date
        var generation: Int
    }

    /// Releases per catalog key as the add-ons returned them (merged, not
    /// ranked), so the picker and Play agree. Ranked when read, so a change of
    /// network or screen re-ranks them.
    private var cache: [MediaKey: CacheEntry] = [:]
    /// Searches in flight, so a prefetch and Play share one request.
    private var inflight: [MediaKey: Task<[AddonRelease], Error>] = [:]
    /// Releases by variant ID, so `resolve` can find what a picked variant stands for.
    private var known: [String: AddonRelease] = [:]
    /// What the debrid service said about hashes it was asked about.
    private var debridCached: [String: Bool] = [:]
    private var runtimes: [MediaKey: Int] = [:]
    /// Bumped when settings change, so late answers from old searches are dropped.
    private var generation = 0

    public init(settings: AddonSettings, debridKey: String,
                imdbID: @escaping @Sendable (MediaKey) async -> String?,
                client: AddonClient = AddonClient(),
                choices: any ShowChoiceStore = UserDefaultsShowChoiceStore(),
                prober: any LinkProber = URLSessionLinkProber()) {
        self.settings = settings
        self.debridKey = debridKey
        self.imdbID = imdbID
        self.client = client
        self.nuvio = NuvioRuntime(client: client)
        self.choices = choices
        self.prober = prober
        self.health = AddonHealthMonitor()
        self.streamer = TorrentStreamer(settings: settings.streamSettings)
    }

    public func update(settings: AddonSettings, debridKey: String) async {
        let searchChanged = settings.resolvedAddons(debridKey: debridKey) != self.settings.resolvedAddons(debridKey: self.debridKey)
            || settings.activeNuvioRepositories() != self.settings.activeNuvioRepositories()
            || settings.debrid != self.settings.debrid || debridKey != self.debridKey
        if searchChanged {
            cache = [:]
            known = [:]
            debridCached = [:]
            inflight.values.forEach { $0.cancel() }
            inflight = [:]
            generation += 1
        }
        self.settings = settings
        self.debridKey = debridKey
        await streamer.update(settings: settings.streamSettings)
    }

    /// On mobile data, the limits releases are ranked with; nil on Wi‑Fi.
    public func setMobileData(_ ranking: MobileDataRanking?) {
        mobileData = ranking
    }

    /// What this device decodes and displays (`DeviceProfile.current()`).
    public func setDevice(_ profile: DeviceProfile) {
        device = profile
    }

    /// Settings › Playback › Audio Language (ISO 639-1), preferred when ranking.
    public func setAudioLanguage(_ code: String?) {
        audioLanguage = code
    }

    /// A title's runtime in minutes, for judging size per minute.
    public func setRuntimeProvider(_ provider: (@Sendable (MediaKey) async -> Int?)?) {
        runtime = provider
    }

    public func setStatusHandler(_ handler: (@Sendable (AddonPlaybackStatus) -> Void)?) {
        status = handler
    }

    /// Torrent streaming needs libtorrent. Without it, only debrid links play.
    public nonisolated var canStreamTorrents: Bool { TorrentStreamer.isAvailable }

    // MARK: MediaSource

    public func catalog() async throws -> [MediaVariant] { [] }

    public func variants(for key: MediaKey) async throws -> [MediaVariant] {
        let hasStremio = !settings.resolvedAddons(debridKey: debridKey).isEmpty
        let hasNuvio = !settings.activeNuvioRepositories().isEmpty
        guard settings.isEnabled, hasStremio || hasNuvio else { return [] }
        guard canStreamTorrents || hasDebrid || settings.hasCustomStreamAddons else { return [] }
        // The IMDb lookup is a catalogue request with no deadline of its own;
        // it mustn't hold the title page's Play. Past `imdbLookupLimit` the
        // release is offered anyway (the lookup goes on, and Play asks again).
        let titleKey = key.seriesKey ?? key
        if !hasNuvio || titleKey.tmdbID == nil {
            let lookup = imdbID
            let found = await Deadline.value(within: Self.imdbLookupLimit) { () -> String?? in await lookup(titleKey) }
            if case .some(.none) = found { return [] }  // answered: it has no IMDb ID
        }
        // A movie's page is open: look its releases up now so Play needn't wait.
        // Episodes are skipped; a series page asks about many at once.
        // Not when the question is only whether it plays (Home's hero).
        if settings.prefetchReleases, key.seriesKey == nil, MediaSourceRegistry.prefetchesReleases { prefetch(key) }
        return [MediaVariant(id: Self.bestReleaseID, sourceID: id, mediaKey: key,
                             displayName: "Best release", location: .remote, isDownloadable: hasDebrid || canStreamTorrents)]
    }

    public func resolve(_ variant: MediaVariant) async throws -> PlaybackResource {
        guard let key = variant.mediaKey else { throw SourceError.notFound }
        if variant.id != Self.bestReleaseID {
            // A release picked earlier (maybe before a relaunch): play exactly that one.
            if let release = known[variant.id] ?? Self.release(fromVariant: variant) {
                let played = try await play([release], key: key)
                remember(played.release, for: key)
                return played.resource
            }
            // Saved debrid/link release after relaunch: re-fetch a fresh link
            // (matching the saved displayName when possible) instead of storing raw API-key URLs on disk.
            guard variant.id.hasPrefix("link:") else { throw SourceError.notFound }
            status?(.searching)
            let fresh = try await rankedReleases(for: key)
            let picked = fresh.first { $0.isDebrid && $0.fileName == variant.displayName }
                ?? fresh.first(where: \.isDebrid)
            guard let picked else { throw SourceError.notFound }
            let played = try await play([picked], key: key)
            remember(played.release, for: key)
            return played.resource
        }
        status?(.searching)
        let candidates = Array(try await rankedReleases(for: key).prefix(Self.maxAttempts))
        guard !candidates.isEmpty else { throw SourceError.notFound }

        // Links that start at once go one at a time. Torrents race in groups:
        // the first of a group whose peers answer plays; if a whole group is
        // dead, the next group goes (unless trying the next release is off:
        // then only the first group, still raced). Each one passed over is
        // reported, with why and its hashes, so recovery later skips them.
        var remaining = candidates[...]
        var lastError: Error = SourceError.notFound
        while !remaining.isEmpty {
            let group = nextGroup(remaining)
            remaining = remaining.dropFirst(group.count)
            do {
                let played = try await play(group, key: key)
                remember(played.release, for: key)
                return played.resource
            } catch let error as TorrentStreamError where error.suggestsFallback {
                lastError = error
                status?(.movedOn(Self.attempt(group, reason: ReleaseAttempt.reason(for: error))))
            } catch let error as DebridLinkError where error.problem.isPerRelease {
                // This release isn't ready or can't stream; the next one may.
                lastError = error
                status?(.movedOn(Self.attempt(group, reason: ReleaseAttempt.reason(for: error))))
            }
            if !settings.tryNextRelease { break }
        }
        throw lastError
    }

    /// The next to try from the front of `remaining`: a link on its own, or
    /// the torrents up to the next link, `raceWidth` at most, to race.
    private func nextGroup(_ remaining: ArraySlice<AddonRelease>) -> [AddonRelease] {
        guard let first = remaining.first else { return [] }
        return first.isDebrid
            ? [first]
            : Array(remaining.prefix { !$0.isDebrid }.prefix(max(1, settings.streamSettings.raceWidth)))
    }

    /// A group passed over, named for the list and with its hashes.
    private static func attempt(_ group: [AddonRelease], reason: String) -> ReleaseAttempt {
        ReleaseAttempt(release: label(group), reason: reason, hashes: Set(group.compactMap(\.contentHash)))
    }

    /// One release's name, or how many raced together.
    private static func label(_ group: [AddonRelease]) -> String {
        group.count == 1 ? group[0].fileName : "\(group.count) torrents tried at once"
    }

    public func testConnection() async -> SourceHealth {
        // Sintel (openly licensed), which every general add-on has.
        let addons = settings.resolvedAddons(debridKey: debridKey)
        guard !addons.isEmpty else { return SourceHealth(ok: false, message: AddonError.noAddons.localizedDescription) }
        do {
            let outcome = try await AddonSearch.run(addons, request: StreamRequest(imdbID: "tt1727587"), client: client,
                                                    health: health, timing: timing(waitForAll: true))
            let found = outcome.releases.count
            var message = found == 0 ? "The add-ons answered, but found nothing." : "\(found) releases found for a test film."
            if !outcome.errors.isEmpty {
                let names = Dictionary(uniqueKeysWithValues: addons.map { ($0.id, $0.name) })
                message += " " + outcome.errors.map { "\(names[$0.key] ?? $0.key): \($0.value)" }.sorted().joined(separator: ", ") + "."
            }
            return SourceHealth(ok: found > 0, message: message)
        } catch {
            return SourceHealth(ok: false, message: error.localizedDescription)
        }
    }

    // MARK: Add-ons

    /// Reads and checks the manifest behind a pasted link. Throws `AddonError`.
    public func inspectAddon(link: String) async throws -> (base: URL, manifest: AddonManifest) {
        let base = try AddonURL.base(from: link)
        let manifest = try await client.manifest(base: base, timeout: TimeInterval(max(settings.addonTimeoutSeconds, 5)))
        return (base, manifest)
    }

    /// Streams for a live channel or sports event from a specific add-on.
    public func liveStreams(addon: ResolvedAddon, type: String, id: String) async throws -> [AddonRelease] {
        let response = try await client.liveStreams(
            base: addon.base, type: type, id: id, addonID: addon.id, addonName: addon.name,
            timeout: TimeInterval(max(settings.addonTimeoutSeconds, 5))
        )
        return response.releases
    }

    /// One page of a live catalog from a specific add-on.
    public func liveCatalogItems(_ catalog: ResolvedCatalog, genre: String? = nil, skip: Int = 0) async throws -> [AddonMetaItem] {
        let extra = catalog.catalog.extra(genre: genre, skip: skip)
        return try await client.catalog(
            base: catalog.addon.base, type: catalog.catalog.type, id: catalog.catalog.catalogID,
            extra: extra, timeout: TimeInterval(max(settings.addonTimeoutSeconds, 5))
        )
    }

    /// Each add-on's record since launch, by `InstalledAddon.id`.
    public func addonHealth() async -> [String: AddonHealth] {
        await health.all()
    }

    /// Forgets an add-on's record and ends any skip.
    public func resetHealth(_ addonID: String) async {
        await health.reset(addonID)
    }

    /// The network path changed: ends every skip, since timeouts on the old
    /// path say nothing about the add-ons.
    public func networkChanged() async {
        await health.networkChanged()
    }

    // MARK: Releases

    /// All releases for the picker, best first. `refresh` asks the add-ons
    /// again instead of using the last answer.
    public func releases(for key: MediaKey, refresh: Bool = false) async throws -> [AddonRelease] {
        if refresh { cache[key] = nil }
        return try await rankedReleases(for: key)
    }

    /// Starts looking a title's releases up in the background (ignored when fresh or in flight).
    public func prefetch(_ key: MediaKey) {
        // Ranking needs the runtime too; learn it now so Play needn't wait for it.
        if runtimes[key] == nil { Task { _ = await self.runtimeMinutes(key) } }
        if let hit = cache[key], Date().timeIntervalSince(hit.fetched) < Self.freshFor { return }
        guard inflight[key] == nil else { return }
        startSearch(key)
    }

    /// `prefetch` for a Play tap, which needs the releases whatever "Find
    /// Releases Early" says; skipped when this source couldn't offer anything.
    public func prefetchForPlay(_ key: MediaKey) {
        let hasAny = !settings.resolvedAddons(debridKey: debridKey).isEmpty || !settings.activeNuvioRepositories().isEmpty
        guard settings.isEnabled, hasAny else { return }
        guard canStreamTorrents || hasDebrid || settings.hasCustomStreamAddons else { return }
        prefetch(key)
    }

    /// Re-fetches a fresh debrid/direct link for `variant` (e.g. after a long
    /// pause expired the previous URL). Returns nil when no matching link exists.
    public func refreshDebridLink(for variant: MediaVariant, key: MediaKey) async -> PlaybackResource? {
        guard settings.isEnabled, variant.sourceID == id, variant.id.hasPrefix("link:") else { return nil }
        cache[key] = nil
        guard let fresh = try? await rankedReleases(for: key) else { return nil }
        let picked = fresh.first { $0.isDebrid && $0.fileName == variant.displayName }
            ?? fresh.first(where: \.isDebrid)
        guard let picked else { return nil }
        return try? await play([picked], key: key).resource
    }

    /// Picks and starts the next ranked release for `key`, skipping `excludingHashes`
    /// (used when a torrent swarm dies mid-playback).
    public func fallbackRelease(for key: MediaKey, excludingHashes: Set<String>,
                                excludingNames: Set<String> = []) async -> PlaybackResource? {
        guard settings.isEnabled else { return nil }
        guard let ranked = try? await rankedReleases(for: key) else { return nil }
        // Debrid links have no hash to go by: the ones already tried are left out by name.
        let remaining = ranked.filter { r in
            if excludingNames.contains(r.fileName) { return false }
            guard let hash = r.contentHash else { return true }
            return !excludingHashes.contains(hash)
        }
        guard !remaining.isEmpty else { return nil }
        // Links first (they start at once), then the torrents in raced groups,
        // like Play: a dead group goes on to the next until `fallbackLimit`.
        let candidates = Array(remaining.prefix(Self.maxAttempts))
        var left = (candidates.filter(\.isDebrid) + candidates.filter { !$0.isDebrid && $0.magnet != nil })[...]
        let clock = ContinuousClock()
        let deadline = clock.now + Self.fallbackLimit
        while !left.isEmpty, clock.now < deadline, !Task.isCancelled {
            let group = nextGroup(left)
            left = left.dropFirst(group.count)
            if let played = try? await play(group, key: key) {
                remember(played.release, for: key)
                return played.resource
            }
        }
        return nil
    }

    /// Pre-warms DNS and TLS connections to enabled add-ons and the active debrid
    /// API host after launch so the first Play tap saves a full handshake.
    public func prewarmConnections() async {
        guard settings.isEnabled else { return }
        var hosts = Set<URL>()
        for addon in settings.resolvedAddons(debridKey: debridKey) {
            if let comps = URLComponents(url: addon.base, resolvingAgainstBaseURL: false),
               let scheme = comps.scheme, let host = comps.host,
               let origin = URL(string: "\(scheme)://\(host)") {
                hosts.insert(origin)
            }
        }
        if !debridKey.isEmpty {
            let debridOrigin: String? = switch settings.debrid {
            case .realDebrid: "https://api.real-debrid.com"
            case .torBox: "https://api.torbox.app"
            case .premiumize: "https://www.premiumize.me"
            case .allDebrid: "https://api.alldebrid.com"
            case .debridLink: "https://debrid-link.com"
            case .none: nil
            }
            if let origin = debridOrigin.flatMap(URL.init(string:)) { hosts.insert(origin) }
        }
        guard !hosts.isEmpty else { return }
        let transport = client.transport
        await withTaskGroup(of: Void.self) { group in
            for url in hosts {
                group.addTask {
                    var req = URLRequest(url: url, timeoutInterval: 3)
                    req.httpMethod = "HEAD"
                    _ = try? await transport.data(for: req)
                }
            }
        }
    }

    /// Pre-warms the next episode's torrent metadata and opening pieces in the
    /// background during the final minutes of the current episode.
    public func prewarmNext(_ variant: MediaVariant) async {
        guard canStreamTorrents, variant.sourceID == id, let key = variant.mediaKey else { return }
        let release: AddonRelease?
        if variant.id != Self.bestReleaseID {
            release = known[variant.id] ?? Self.release(fromVariant: variant)
        } else {
            release = (try? await rankedReleases(for: key))?.first
        }
        guard let release, let magnet = release.magnet, !release.isDebrid else { return }
        let episode = key.episodeNumbers.map { EpisodeNumber(season: $0.season, episode: $0.episode) }
        await streamer.prewarm(magnet: magnet, fileIndex: release.fileIndex, episode: episode)
    }

    /// The release group and resolution last played for this show, if remembered.
    public func showChoice(for key: MediaKey) -> ShowChoice? {
        guard settings.rememberShowChoices, let series = key.seriesKey else { return nil }
        return choices.choice(for: series)
    }

    /// Records the release chosen for an episode, so the next one prefers its group.
    public func remember(_ release: AddonRelease, for key: MediaKey) {
        guard settings.rememberShowChoices, let series = key.seriesKey else { return }
        let choice = ShowChoice(release)
        guard choice.isUseful else { return }
        choices.remember(choice, for: series)
    }

    public func forgetShowChoices() {
        choices.forgetAll()
    }

    /// Wraps a release as a variant for `AppModel.play(_:variant:)` and downloads.
    public func variant(for release: AddonRelease, key: MediaKey) -> MediaVariant {
        known[release.id] = release
        // Extensionless HTTP/debrid/proxy links leave container nil so AVPlayer
        // handles HLS/MP4 with full custom HTTP headers instead of forcing VLC.
        let container = release.container ?? (release.isDebrid ? nil : "mkv")
        return MediaVariant(id: release.id, sourceID: id, mediaKey: key, displayName: release.fileName,
                            container: container, resolution: release.resolution,
                            sizeBytes: release.sizeBytes, location: .remote,
                            isDownloadable: release.isDebrid || canStreamTorrents)
    }

    /// The release a download should use: the best debrid link, else the best torrent.
    public func bestRelease(for key: MediaKey) async throws -> AddonRelease? {
        try await rankedReleases(for: key).first
    }

    /// The release Play would pick with these mobile data limits (nil: as on Wi‑Fi),
    /// for the "You're on mobile data" estimate.
    public func bestRelease(for key: MediaKey, mobileData ranking: MobileDataRanking?) async throws -> AddonRelease? {
        let found = try await foundReleases(for: key)
        return ReleaseRanker.rank(withDebridState(found), context: await context(for: key, mobileData: ranking)).first
    }

    /// Torrent variants are "<info hash>:<file index>"; this turns one back
    /// into a magnet link, so a download can resume after relaunch.
    public nonisolated static func torrent(fromVariantID id: String) -> (magnet: String, fileIndex: Int?)? {
        let parts = id.split(separator: ":")
        guard parts.count == 2, parts[0].count == 40, parts[0].allSatisfy(\.isHexDigit) else { return nil }
        let index = Int(parts[1]).flatMap { $0 >= 0 ? $0 : nil }
        return ("magnet:?xt=urn:btih:\(parts[0])", index)
    }

    /// Rebuilds a saved release variant ("<info hash>:<file index>" or a debrid
    /// URL) when it isn't in memory any more, e.g. after a relaunch.
    static func release(fromVariant variant: MediaVariant) -> AddonRelease? {
        if let torrent = torrent(fromVariantID: variant.id) {
            let hash = String(variant.id.split(separator: ":")[0]).lowercased()
            return AddonRelease(id: variant.id, title: variant.displayName, name: variant.displayName,
                                infoHash: hash, fileIndex: torrent.fileIndex, trackers: [], seeders: nil,
                                sizeText: nil, resolution: variant.resolution, container: variant.container, url: nil,
                                filename: variant.displayName)
        }
        if let url = URL(string: variant.id), url.scheme == "https" || url.scheme == "http" {
            return AddonRelease(id: variant.id, title: variant.displayName, name: variant.displayName,
                                infoHash: nil, fileIndex: nil, trackers: [], seeders: nil, sizeText: nil,
                                resolution: variant.resolution, container: variant.container, url: url,
                                filename: variant.displayName)
        }
        return nil
    }

    /// Throws `DebridLinkError` when a debrid release's link leads to one of
    /// the add-ons' notice clips (an expired plan, not cached yet, a limit)
    /// rather than the video. Torrents and links that can't be checked pass.
    public func check(_ release: AddonRelease) async throws {
        guard let url = release.url, release.requestHeaders.isEmpty else { return }
        try await check(url, expectedBytes: release.sizeBytes)
    }

    /// `check(_:)` for a saved debrid link (a queued download's variant ID).
    public func check(_ url: URL, expectedBytes: Int64?) async throws {
        try await DebridLinkCheck.verify(url, expectedBytes: expectedBytes, service: debridServiceName, prober: prober)
    }

    private var debridServiceName: String? { settings.debrid == .none ? nil : settings.debrid.title }

    /// Stops the torrent that is streaming, if any. `waitForTeardown` waits
    /// until libtorrent has saved its resume data (on quit).
    public func stopStreaming(waitForTeardown: Bool = false) async {
        await streamer.stop(waitForTeardown: waitForTeardown)
    }

    public func streamStats() async -> SwarmStats {
        await streamer.stats()
    }

    /// Plays a debrid link, or races a group of torrents and plays the first that answers.
    private func play(_ group: [AddonRelease], key: MediaKey) async throws -> (resource: PlaybackResource, release: AddonRelease) {
        guard let first = group.first else { throw SourceError.notFound }
        if let url = first.url {
            status?(.trying(release: first.fileName))
            await streamer.stop()
            try await check(first)
            let externalSubs = first.subtitles.map { sub in
                let ext = sub.url.pathExtension.lowercased()
                let format = ["srt", "vtt", "ass", "ssa"].contains(ext) ? ext : "srt"
                return ExternalSubtitle(id: "addon-\(sub.id)", url: sub.url, languageCode: sub.lang,
                                        label: sub.lang.uppercased(), format: format)
            }
            return (PlaybackResource(variant: variant(for: first, key: key), url: url,
                                     httpHeaders: first.requestHeaders, externalSubtitles: externalSubs,
                                     preferVLC: first.notWebReady), first)
        }
        let torrents = group.filter { $0.magnet != nil }
        guard !torrents.isEmpty else { throw SourceError.notFound }
        let names = torrents.map(\.fileName)
        let report = status
        let label = names.count == 1 ? names[0] : "Trying \(names.count) releases at once"
        let chosenName = LockedValue(label)
        let (url, chosen, subtitles) = try await streamer.start(
            candidates: torrents.map {
                TorrentCandidate(magnet: $0.magnet!, fileIndex: $0.fileIndex,
                                 episode: key.episodeNumbers.map { EpisodeNumber(season: $0.season, episode: $0.episode) })
            }
        ) { torrentStatus in
            if case .starting(let index) = torrentStatus, names.indices.contains(index) {
                chosenName.set(names[index])
            }
            report?(.torrent(torrentStatus, release: chosenName.get()))
        }
        let release = torrents.indices.contains(chosen) ? torrents[chosen] : torrents[0]
        return (PlaybackResource(variant: variant(for: release, key: key), url: url,
                                 externalSubtitles: subtitles.map(Self.externalSubtitle)), release)
    }

    /// A subtitle file from the torrent, as the player lists it (under its
    /// language, tagged Torrent: the id says where it's from).
    static func externalSubtitle(_ file: TorrentSubtitleFile) -> ExternalSubtitle {
        let fileName = (file.path as NSString).lastPathComponent
        return ExternalSubtitle(id: ExternalSubtitle.torrentPrefix + file.path, url: file.url, languageCode: file.name.languageCode,
                                label: file.name.label(fallback: fileName), format: file.format)
    }

    // MARK: Searching

    private func rankedReleases(for key: MediaKey) async throws -> [AddonRelease] {
        // The runtime (a metadata lookup) is learnt while the add-ons are
        // searched rather than after, so ranking doesn't wait on it; `context`
        // then finds it remembered.
        async let minutes = self.runtimeMinutes(key)
        let found = try await foundReleases(for: key)
        _ = await minutes
        return ReleaseRanker.rank(withDebridState(found), context: await context(for: key, mobileData: mobileData))
    }

    func context(for key: MediaKey, mobileData: MobileDataRanking?) async -> RankingContext {
        RankingContext(settings: settings, canStreamTorrents: canStreamTorrents, mobileData: mobileData, device: device,
                       audioLanguage: audioLanguage, runtimeMinutes: await runtimeMinutes(key).map(Double.init),
                       showChoice: showChoice(for: key))
    }

    private func runtimeMinutes(_ key: MediaKey) async -> Int? {
        if let hit = runtimes[key] { return hit }
        let minutes = await runtime?(key) ?? (key.episodeNumbers != nil ? 45 : 110)
        runtimes[key] = minutes
        return minutes
    }

    private func foundReleases(for key: MediaKey) async throws -> [AddonRelease] {
        if let hit = cache[key] {
            let age = Date().timeIntervalSince(hit.fetched)
            if age < Self.freshFor { return hit.releases }
            if age < Self.usableFor {
                // Use it now; a fresh answer replaces it in the background.
                if inflight[key] == nil { startSearch(key) }
                return hit.releases
            }
        }
        let task = inflight[key] ?? startSearch(key)
        return try await task.value
    }

    @discardableResult
    private func startSearch(_ key: MediaKey) -> Task<[AddonRelease], Error> {
        let task = Task { try await self.search(key) }
        inflight[key] = task
        return task
    }

    private func timing(waitForAll: Bool = false) -> SearchTiming {
        let perAddon = TimeInterval(min(max(settings.addonTimeoutSeconds, 3), 30))
        return waitForAll ? SearchTiming(perAddon: perAddon, grace: perAddon, softDeadline: perAddon)
                          : SearchTiming(perAddon: perAddon)
    }

    /// Fetches and validates a Nuvio plugin repository manifest from a pasted URL.
    public func inspectNuvioRepository(link: String) async throws -> (url: URL, manifest: NuvioRepositoryManifest) {
        let url = try NuvioRepositoryURL.manifestURL(from: link)
        let manifest = try await client.nuvioManifest(url: url)
        return (url, manifest)
    }

    private func search(_ key: MediaKey) async throws -> [AddonRelease] {
        // Only this search's own entry: after a settings change cancels it, a newer
        // search for the same title may already be in its place.
        let started = generation
        defer { if started == generation { inflight[key] = nil } }
        let titleKey = key.seriesKey ?? key
        let numbers = key.episodeNumbers
        let addons = settings.resolvedAddons(debridKey: debridKey)
        let nuvioRepos = settings.activeNuvioRepositories()
        guard !addons.isEmpty || !nuvioRepos.isEmpty else { throw AddonError.noAddons }

        let timeout = TimeInterval(min(max(settings.addonTimeoutSeconds, 3), 30))
        let mediaType = numbers != nil ? "tv" : "movie"
        let tmdbID = titleKey.tmdbID

        async let nuvioReleases: [AddonRelease] = {
            guard let tmdbID, !nuvioRepos.isEmpty else { return [] }
            return await self.nuvio.fetchStreams(
                repositories: nuvioRepos,
                tmdbID: tmdbID,
                mediaType: mediaType,
                season: numbers?.season,
                episode: numbers?.episode,
                timeout: timeout
            )
        }()

        var stremioReleases: [AddonRelease] = []
        var stremioError: Error?
        if !addons.isEmpty {
            if let imdb = await imdbID(titleKey) {
                let request = StreamRequest(imdbID: imdb, season: numbers?.season, episode: numbers?.episode)
                do {
                    let outcome = try await AddonSearch.run(addons, request: request, client: client, health: health,
                                                            timing: timing()) { [weak self] late in
                        await self?.lateAnswer(late, key: key, generation: started)
                    }
                    stremioReleases = outcome.releases
                } catch {
                    stremioError = error
                }
            } else if nuvioRepos.isEmpty {
                throw SourceError.notFound
            }
        }

        let scraped = await nuvioReleases
        guard started == generation else { throw CancellationError() }
        let combined = ReleaseDeduplicator.merge([stremioReleases, scraped])
        if combined.isEmpty, let stremioError { throw stremioError }
        await checkDebridCache(combined, generation: started)
        guard started == generation else { throw CancellationError() }
        store(combined, key: key)
        return combined
    }

    /// A slower add-on answered after the search returned: fold it in.
    private func lateAnswer(_ releases: [AddonRelease], key: MediaKey, generation started: Int) async {
        guard started == generation else { return }
        await checkDebridCache(releases, generation: started)
        guard started == generation else { return }
        store(releases, key: key)
    }

    /// Per searched key (a movie or an episode), whether anything found starts
    /// at once or is 4K, for Search's "Playable now" and "4K" chips. Only
    /// what's already in memory: no requests.
    public func cachedOffers() -> [MediaKey: ReleaseOffer] {
        cache.mapValues { entry in
            ReleaseOffer(instant: entry.releases.contains(where: \.startsInstantly),
                         uhd: entry.releases.contains { QualityTier(resolution: $0.resolution) == .uhd })
        }
    }

    private func store(_ releases: [AddonRelease], key: MediaKey) {
        cache[key] = CacheEntry(releases: releases, fetched: Date(), generation: generation)
        for release in releases { known[release.id] = release }
        prune()
    }

    /// Drops answers too old to use, then the oldest beyond `cachedTitles`,
    /// with the releases only they knew about. A long browse otherwise grows
    /// memory with every movie page, since each one prefetches.
    private func prune() {
        let now = Date()
        var drop = cache.filter { now.timeIntervalSince($0.value.fetched) >= Self.usableFor }.map(\.key)
        let kept = cache.count - drop.count
        if kept > Self.cachedTitles {
            let oldest = cache.filter { now.timeIntervalSince($0.value.fetched) < Self.usableFor }
                .sorted { $0.value.fetched < $1.value.fetched }
                .prefix(kept - Self.cachedTitles).map(\.key)
            drop += oldest
        }
        guard !drop.isEmpty else { return }
        var gone = Set<String>()
        for key in drop {
            gone.formUnion(cache[key]?.releases.map(\.id) ?? [])
            cache[key] = nil
            runtimes[key] = nil
        }
        for entry in cache.values { gone.subtract(entry.releases.map(\.id)) }
        // A release picked from a dropped answer still plays: `resolve` rebuilds it from the variant.
        for id in gone { known[id] = nil }
        if debridCached.count > 4000 { debridCached = [:] }
    }

    /// Asks TorBox, Premiumize or Debrid-Link about hashes it hasn't been asked about.
    private func checkDebridCache(_ releases: [AddonRelease], generation started: Int) async {
        guard settings.checkDebridCache, settings.debrid.canCheckCache, hasDebrid else { return }
        let hashes = Set(releases.filter(\.isDebrid).compactMap(\.contentHash)).filter { debridCached[$0] == nil }
        guard !hashes.isEmpty else { return }
        let key = debridKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        guard let cached = await DebridCacheCheck.cached(Array(hashes), service: settings.debrid, key: key,
                                                         client: client, timeout: 3),
              started == generation else { return }
        for hash in hashes { debridCached[hash] = cached.contains(hash) }
    }

    private func withDebridState(_ releases: [AddonRelease]) -> [AddonRelease] {
        guard !debridCached.isEmpty else { return releases }
        let checked = Set(debridCached.keys)
        let cached = Set(debridCached.filter(\.value).keys)
        return DebridCacheCheck.apply(cached, checked: checked, to: releases)
    }

    // MARK: Helpers

    public static func resolutionLevel(_ resolution: String?) -> Int? {
        switch resolution {
        case "480p": 1
        case "720p": 2
        case "1080p", "1440p": 3
        case "2160p": 4
        default: nil
        }
    }

    private var hasDebrid: Bool { settings.hasDebrid(debridKey) }
}

/// A value the status callback updates from libtorrent's threads.
private final class LockedValue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ new: T) { lock.withLock { value = new } }
}
