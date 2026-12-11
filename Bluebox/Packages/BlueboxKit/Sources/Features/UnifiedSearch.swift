import Addons
import Domain
import Foundation
import Metadata

// One search for everything (design/mockups-next-features-2026-12-11.html,
// question 6 A; handoff-unified-search-2026-12-11.md): TMDB's results, your
// media servers' libraries and add-on catalogues that take a search, in one
// list, each title once, saying where it plays. The merge is pure (tested in
// HomePersonalizationTests' UnifiedSearchTests); Search asks the sources.

/// Where a result came from: TMDB, a media server or an add-on catalogue.
struct SearchSource: Hashable, Sendable, Identifiable {
    enum Kind: String, Hashable, Sendable { case catalogue, server, addon }
    let id: String
    /// "Plex", "Jellyfin", "Torrentio", "Cinemeta".
    let name: String
    let kind: Kind

    static let tmdb = SearchSource(id: "catalogue", name: "TMDB", kind: .catalogue)
}

/// One source's answer for one title.
struct SearchHit: Hashable, Sendable {
    let title: Title
    let source: SearchSource
    /// It plays from this source ("▶ Plex"); false when the source only lists it ("Cinemeta").
    let plays: Bool
    /// IDs the source gave besides its own key, for matching.
    var tmdbKey: MediaKey?
    var imdbID: String?
}

/// A title as Search shows it: TMDB's version when there is one, and every
/// source it plays from or is listed by.
struct MergedSearchResult: Hashable, Sendable, Identifiable {
    var title: Title
    var playsFrom: [SearchSource]
    var listedBy: [SearchSource]
    var id: MediaKey { title.key }

    /// The tags under the year: blue "▶ Plex", then grey listings, TMDB never (it's every result).
    var tags: [SearchTag] {
        playsFrom.map { SearchTag(text: "▶ \($0.name)", plays: true) }
            + listedBy.filter { $0.kind != .catalogue }.map { SearchTag(text: $0.name, plays: false) }
    }

    static func == (a: Self, b: Self) -> Bool { a.title == b.title && a.playsFrom == b.playsFrom && a.listedBy == b.listedBy }
    func hash(into h: inout Hasher) { h.combine(title.key) }
}

/// "▶ Plex" (blue: it plays there) or "Cinemeta" (grey: only listed). Names are never translated.
struct SearchTag: Hashable, Sendable {
    let text: String
    let plays: Bool
}

enum UnifiedSearch {
    /// Merges the sources' answers. TMDB's order leads; titles only a server
    /// or catalogue has follow in the order they answered. A title is the
    /// same when it has the same TMDB key or IMDb ID, or else the same name
    /// (ignoring case, accents and punctuation) and year.
    static func merge(_ answers: [[SearchHit]]) -> [MergedSearchResult] {
        var out: [MergedSearchResult] = []
        var byKey: [String: Int] = [:]
        func ids(_ h: SearchHit) -> [String] {
            var keys: [String] = []
            if let k = h.tmdbKey ?? (h.title.key.tmdbID != nil ? h.title.key : nil) { keys.append("k:\(k.rawValue)") }
            if let imdb = h.imdbID ?? h.title.key.imdbID { keys.append("i:\(imdb)") }
            keys.append("n:\(normalized(h.title.name))|\(h.title.year.map(String.init) ?? "?")|\(h.title.kind.rawValue)")
            return keys
        }
        for hit in answers.joined() {
            let keys = ids(hit)
            if let i = keys.lazy.compactMap({ byKey[$0] }).first {
                if hit.plays, !out[i].playsFrom.contains(hit.source) { out[i].playsFrom.append(hit.source) }
                if !hit.plays, !out[i].listedBy.contains(hit.source) { out[i].listedBy.append(hit.source) }
                // TMDB's picture and words win over a server's.
                if hit.source.kind == .catalogue, out[i].title.key.tmdbID == nil { out[i].title = hit.title }
                for k in keys where byKey[k] == nil { byKey[k] = i }
                continue
            }
            out.append(MergedSearchResult(title: hit.title, playsFrom: hit.plays ? [hit.source] : [],
                                          listedBy: hit.plays ? [] : [hit.source]))
            for k in keys { byKey[k] = out.count - 1 }
        }
        return out
    }

    /// "Amélie" and "amelie", "Spider-Man: No Way Home" and "spider man no way home".
    static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }
            .joined()
            .split(separator: " ").joined(separator: " ")
    }

    /// A server's library matched against the words typed (servers have no
    /// search call): every word in the name, in any order.
    static func matches(_ t: Title, query: String) -> Bool { matches(name: t.name, query: query) }

    static func matches(name: String, query: String) -> Bool {
        matches(name: name, words: queryWords(query))
    }

    /// The query's words, normalized once for a whole library rather than once per name.
    static func queryWords(_ query: String) -> [Substring] { normalized(query).split(separator: " ") }

    static func matches(name: String, words: [Substring]) -> Bool {
        guard !words.isEmpty else { return false }
        let name = normalizedName(name)
        return words.allSatisfy { name.contains($0) }
    }

    /// Library names normalized once and remembered: a server's library is
    /// matched again on every keystroke, and its names rarely change.
    /// `NSCache` is safe to use from the servers' lookups side by side.
    nonisolated(unsafe) private static let normalizedNames: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 50_000
        return cache
    }()

    private static func normalizedName(_ name: String) -> String {
        if let hit = normalizedNames.object(forKey: name as NSString) { return hit as String }
        let made = normalized(name)
        normalizedNames.setObject(made as NSString, forKey: name as NSString)
        return made
    }

    /// From ▾: which sources to ask. Nil asks them all.
    static func asks(_ source: SearchSource, chosen: Set<String>?) -> Bool {
        chosen.map { $0.contains(source.id) } ?? true
    }
}

/// A further filter on whose add-ons Search asks. Left unset: `resolvedAddons`
/// already keeps to the watching profile's (`AddonSettings.profileScope`).
@MainActor
enum SearchAddonScope {
    /// The IDs of the add-ons the current profile uses; nil: all of them.
    static var currentProfileAddonIDs: ((AppModel) -> Set<String>?)?

    static func allows(_ addonID: String, app: AppModel) -> Bool {
        guard let ids = currentProfileAddonIDs?(app) else { return true }
        return ids.contains(addonID)
    }
}

// MARK: - Asking the sources

/// Add-on manifests read for Search, kept for the session: a manifest
/// rarely changes, and reading it on every search would double the requests.
private actor SearchManifests {
    static let shared = SearchManifests()
    private var byLink: [URL: AddonManifest] = [:]

    func manifest(_ base: URL, client: AddonClient) async -> AddonManifest? {
        if let m = byLink[base] { return m }
        guard let m = try? await client.manifest(base: base, timeout: UnifiedSearch.timeout) else { return nil }
        byLink[base] = m
        return m
    }
}

extension UnifiedSearch {
    /// No source holds Search up for longer than this.
    static let timeout: TimeInterval = 6
    /// The most titles one server or catalogue adds.
    static let perSource = 12
    /// Media servers and folders: their libraries are matched by name.
    static let serverKinds: Set<SourceKind> = [.plex, .jellyfin, .emby, .webdav, .localFolder]
}

extension AppModel {
    /// Servers whose libraries Search can match against, by name.
    func searchServers() async -> [any MediaSource] {
        guard catalogMode == .live else { return [] }
        return await registry.enabled(with: .play).filter { UnifiedSearch.serverKinds.contains($0.kind) }
    }

    /// Add-ons the current profile uses (through the seam), with a link.
    @MainActor
    func searchAddons() -> [ResolvedAddon] {
        guard catalogMode == .live, addonSettings.isEnabled else { return [] }
        return addonSettings.resolvedAddons(debridKey: debridKey, includingCatalogsOnly: true)
            .filter { SearchAddonScope.allows($0.id, app: self) }
    }

    /// Everything Search can ask besides TMDB, for the From chip.
    func searchSources() async -> [SearchSource] {
        let servers = await searchServers().map { SearchSource(id: $0.id.rawValue, name: $0.displayName, kind: .server) }
        let addons = await searchAddons()
        let client = addonCatalogClient
        let searchable = await concurrentMap(addons) { a -> SearchSource? in
            guard let m = await SearchManifests.shared.manifest(a.base, client: client),
                  m.catalogs.contains(where: { $0.extra("search") != nil }) else { return nil }
            return SearchSource(id: a.id, name: a.name, kind: .addon)
        }
        return [.tmdb] + servers + searchable.compactMap { $0 }
    }

    /// What the servers and add-on catalogues have for the words typed. TMDB
    /// isn't asked here (Search already has its answer). Each source answers
    /// within `UnifiedSearch.timeout` or is left out; Kids profiles' limit
    /// applies as it does to TMDB's results. `servers`, when given, hears the
    /// servers' answers as soon as they're in, so they don't wait for slower
    /// add-on catalogues.
    func sourceHits(_ query: String, chosen: Set<String>?,
                    servers serversAnswered: (@MainActor ([[SearchHit]]) -> Void)? = nil) async -> [[SearchHit]] {
        let q = SearchQuery(query).text
        guard !q.isEmpty else { return [] }
        let cache = metadata as? CachedMetadataProvider
        let servers = await searchServers().filter {
            UnifiedSearch.asks(SearchSource(id: $0.id.rawValue, name: $0.displayName, kind: .server), chosen: chosen)
        }
        let addons = await searchAddons().filter { UnifiedSearch.asks(SearchSource(id: $0.id, name: $0.name, kind: .addon), chosen: chosen) }
        let client = addonCatalogClient
        let bridge: CatalogKeyBridge? = keyBridge

        async let fromServers: [[SearchHit]] = concurrentMap(servers) { [weak self] server -> [SearchHit] in
            guard let self else { return [] }
            let source = SearchSource(id: server.id.rawValue, name: server.displayName, kind: .server)
            let variants = await Deadline.value(within: UnifiedSearch.timeout) { try? await server.catalog() } ?? nil
            var keys: [MediaKey] = []
            var seen = Set<MediaKey>()
            let words = UnifiedSearch.queryWords(q)
            for v in variants ?? [] where UnifiedSearch.matches(name: v.displayName, words: words) {
                if let k = v.mediaKey?.seriesKey ?? v.mediaKey, seen.insert(k).inserted { keys.append(k) }
                if keys.count == UnifiedSearch.perSource { break }
            }
            // Titles not stored yet are looked up within the limit too; past
            // it, what's stored is shown.
            let titles: [Title]
            if let looked = await Deadline.value(within: UnifiedSearch.timeout, { [weak self, keys] in
                await self?.titles(for: keys).compactMap { $0 }
            }) {
                titles = looked
            } else {
                let stored = (try? await self.store.titles(for: keys)) ?? [:]
                titles = keys.compactMap { stored[$0] }
            }
            return (cache?.allowed(titles) ?? titles).map { SearchHit(title: $0, source: source, plays: true) }
        }
        async let fromAddons: [[SearchHit]] = concurrentMap(addons) { addon -> [SearchHit] in
            guard let m = await SearchManifests.shared.manifest(addon.base, client: client) else { return [] }
            let source = SearchSource(id: addon.id, name: addon.name, kind: .addon)
            // It plays what it lists when it also gives streams (most do; Cinemeta doesn't).
            let plays = m.resources.contains { $0.name == "stream" }
            let catalogs = m.catalogs.filter { $0.extra("search") != nil && AddonCatalog.showableTypes.contains($0.type) }
            let answers = await concurrentMap(catalogs) { c -> [Title] in
                let items = await Deadline.value(within: UnifiedSearch.timeout) {
                    try? await client.catalog(base: addon.base, type: c.type, id: c.id, extra: ["search": q],
                                              timeout: UnifiedSearch.timeout)
                } ?? nil
                let catalog = AddonCatalog(type: c.type, catalogID: c.id, name: c.name ?? m.name)
                return Array(AddonCatalogReader.titles(items ?? [], catalog: catalog).prefix(UnifiedSearch.perSource))
            }
            // The TMDB keys, when the bridge knows them, so titles merge with TMDB's:
            // looked up side by side and within the limit, or the hits come unbridged.
            let found = Array(answers.joined())
            let tmdbKeys = await Deadline.value(within: UnifiedSearch.timeout) {
                await concurrentMap(found, limit: 8) { t -> MediaKey? in
                    t.key.imdbID != nil ? await bridge?.key(for: t.key, toTMDB: true) : nil
                }
            } ?? Array(repeating: nil, count: found.count)
            let hits = zip(found, tmdbKeys).map { t, tmdb in
                SearchHit(title: t, source: source, plays: plays, tmdbKey: tmdb, imdbID: t.key.imdbID)
            }
            let allowed = Set((cache?.allowed(hits.map(\.title)) ?? hits.map(\.title)).map(\.key))
            return hits.filter { allowed.contains($0.title.key) }
        }
        let serverHits = await fromServers
        if !addons.isEmpty { serversAnswered?(serverHits) }
        return await serverHits + fromAddons
    }
}
