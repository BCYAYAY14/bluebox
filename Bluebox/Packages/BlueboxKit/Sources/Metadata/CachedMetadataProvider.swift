import Domain
import Foundation

/// Keeps recent catalog answers in memory so going back to a page, Up Next
/// and the add-on lookups don't ask TMDB again, and shares one request
/// between callers that ask at the same time. When the network is down, an
/// answer past its lifetime is still better than an error, so it's used.
public final class CachedMetadataProvider: MetadataProvider, @unchecked Sendable {
    public let base: any MetadataProvider
    private let store: Store

    /// How long answers count as fresh.
    public struct Lifetimes: Sendable {
        public var detail: TimeInterval = 30 * 60
        public var lists: TimeInterval = 15 * 60
        public var search: TimeInterval = 5 * 60
        public var genres: TimeInterval = 24 * 3600
        public init() {}
    }

    /// On-disk cache folder for `TitleDetail` and `Season` across launches.
    public static var defaultDiskCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Bluebox/MetadataCache", directoryHint: .isDirectory)
    }

    private let lifetimes: Lifetimes
    private let disk: MetadataDiskCache?

    public init(_ base: any MetadataProvider, lifetimes: Lifetimes = Lifetimes(), capacity: Int = 400,
                diskCacheDirectory: URL? = nil,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.base = base
        self.lifetimes = lifetimes
        self.disk = diskCacheDirectory.map { MetadataDiskCache(directory: $0, now: now) }
        self.store = Store(capacity: capacity, now: now)
    }

    // MARK: The other catalog's keys

    /// Translates keys saved under the other catalog (`CatalogKeyBridge`).
    /// Nil leaves them as they are (the sample catalog, tests).
    public var keyBridge: CatalogKeyBridge? {
        get { filterLock.withLock { bridgeValue } }
        set { filterLock.withLock { bridgeValue = newValue } }
    }
    private var bridgeValue: CatalogKeyBridge?

    /// True when `base` keys titles by TMDB ID, false for IMDb (Cinemeta), nil for neither.
    private var usesTMDBKeys: Bool? {
        if base is TMDBService { return true }
        if base is CinemetaMetadataProvider { return false }
        return nil
    }

    /// `key` in `base`'s catalog when it was saved under the other one.
    private func nativeKey(for key: MediaKey) async -> MediaKey? {
        guard let bridge = keyBridge, let tmdb = usesTMDBKeys else { return nil }
        return await bridge.key(for: key, toTMDB: tmdb)
    }

    // MARK: Add-on catalogs

    /// An answer from elsewhere (an add-on's catalog), kept as long as the
    /// lists and shared between callers like them.
    public func cached<T: Sendable>(_ cacheKey: String, fetch: @escaping @Sendable () async throws -> T) async throws -> T {
        try await store.value("other:\(cacheKey)", lifetime: lifetimes.lists, fetch: fetch)
    }

    /// `titles` without the ones the profile's limit leaves out of lists.
    public func allowed(_ titles: [Title]) -> [Title] {
        filtered(Page(items: titles, page: 1, totalPages: 1)).items
    }

    // MARK: Maturity

    private let filterLock = NSLock()
    private var filterValue: ContentFilter?
    /// Certifications seen on title pages, kept after the page leaves the cache.
    private var certifications: [MediaKey: String] = [:]

    /// The current profile's limit. Lists, search and Discover drop titles
    /// whose known certification is above it (the cache itself keeps everything,
    /// so switching profiles needs no new requests).
    public var contentFilter: ContentFilter? {
        get { filterLock.withLock { filterValue } }
        set { filterLock.withLock { filterValue = newValue } }
    }

    /// The certification Bluebox has seen for a title, if any.
    public func certification(for key: MediaKey) -> String? { filterLock.withLock { certifications[key] } }

    /// Records a certification learnt elsewhere (a title page, tests).
    public func noteCertification(_ certification: String?, for key: MediaKey) {
        guard let certification, !certification.isEmpty else { return }
        filterLock.withLock {
            if certifications.count > 5000 { certifications.removeAll(keepingCapacity: true) }
            certifications[key] = certification
        }
    }

    func filtered(_ page: Page<Title>) -> Page<Title> {
        guard let filter = contentFilter else { return page }
        let known = filterLock.withLock { certifications }
        return Page(items: page.items.filter { filter.allows($0, certification: known[$0.key]) },
                    page: page.page, totalPages: page.totalPages)
    }

    // MARK: Catalogue

    public func list(_ list: CatalogList, page: Int) async throws -> Page<Title> {
        filtered(try await store.value("list:\(list.rawValue):\(page)", lifetime: lifetimes.lists) { [base] in
            try await base.list(list, page: page)
        })
    }

    public func search(_ query: String, page: Int) async throws -> Page<Title> {
        filtered(try await store.value(Self.searchKey(query, page), lifetime: lifetimes.search) { [base] in
            try await base.search(query, page: page)
        })
    }

    /// A search answer still in memory, without asking: Search shows it as you
    /// type, with no debounce.
    public func cachedSearch(_ query: String, page: Int = 1) async -> Page<Title>? {
        let hit: Page<Title>? = await store.peek(Self.searchKey(query, page), lifetime: lifetimes.search)
        return hit.map(filtered)
    }

    private static func searchKey(_ query: String, _ page: Int) -> String {
        "search:\(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()):\(page)"
    }

    public func discover(genre: Genre, kind: TitleKind, page: Int) async throws -> Page<Title> {
        filtered(try await store.value("discover:\(genre.id):\(kind):\(page)", lifetime: lifetimes.lists) { [base] in
            try await base.discover(genre: genre, kind: kind, page: page)
        })
    }

    public func discover(_ query: DiscoverQuery, page: Int) async throws -> Page<Title> {
        let data = (try? JSONEncoder.sortedKeys.encode(query)) ?? Data()
        let key = "discover:q:\(String(decoding: data, as: UTF8.self)):\(page)"
        return filtered(try await store.value(key, lifetime: lifetimes.lists) { [base] in
            try await base.discover(query, page: page)
        })
    }

    public func genres() async throws -> [Genre] {
        try await store.value("genres", lifetime: lifetimes.genres) { [base] in try await base.genres() }
    }

    public func detail(for key: MediaKey) async throws -> TitleDetail {
        if let native = await nativeKey(for: key) {
            // Saved under the other catalog: this catalog's page, under the saved key,
            // so progress, downloads and My List stay with it.
            return try await detail(for: native).rekeyed(to: key)
        }
        let cacheKey = "detail:\(key.rawValue)"
        let detail: TitleDetail = try await store.value(cacheKey, lifetime: lifetimes.detail, disk: disk, diskLifetime: 24 * 3600) { [base] in
            try await base.detail(for: key)
        }
        noteCertification(detail.certification, for: key)
        guard let filter = contentFilter else { return detail }
        let known = filterLock.withLock { certifications }
        return TitleDetail(title: detail.title, tagline: detail.tagline, runtimeMinutes: detail.runtimeMinutes, genres: detail.genres,
                           cast: detail.cast, crew: detail.crew, logo: detail.logo, seasons: detail.seasons,
                           related: detail.related.filter { filter.allows($0, certification: known[$0.key]) },
                           certification: detail.certification, imdbID: detail.imdbID, collection: detail.collection,
                           originalLanguage: detail.originalLanguage, keywords: detail.keywords)
    }

    /// A title's detail from memory or the disk, whatever its age, without
    /// asking: taste learns directors, actors and keywords from title pages
    /// you've already opened, so learning sends nothing anywhere.
    public func storedDetail(for key: MediaKey) async -> TitleDetail? {
        let cacheKey = "detail:\(key.rawValue)"
        if let hit: TitleDetail = await store.peek(cacheKey, lifetime: .infinity) { return hit }
        return await disk?.load(TitleDetail.self, forKey: cacheKey)?.value
    }

    /// A title's detail still in memory, without asking (Home's next-episode
    /// cards use its seasons when they're there).
    public func cachedDetail(for key: MediaKey) async -> TitleDetail? {
        await store.peek("detail:\(key.rawValue)", lifetime: lifetimes.detail)
    }

    /// Airing info still in memory (the new-episode check fills it), without asking.
    public func cachedAiring(for seriesKey: MediaKey) async -> AiringInfo? {
        await store.peek("airing:\(seriesKey.rawValue)", lifetime: Self.airingLifetime * 24)
    }

    public func season(_ number: Int, of seriesKey: MediaKey) async throws -> Season {
        if let native = await nativeKey(for: seriesKey) {
            return try await season(number, of: native).rekeyed(to: seriesKey)
        }
        return try await store.value("season:\(seriesKey.rawValue):\(number)", lifetime: lifetimes.detail, disk: disk, diskLifetime: 24 * 3600) { [base] in
            try await base.season(number, of: seriesKey)
        }
    }

    public func imageURL(for artwork: Artwork, width: Int) -> URL? {
        base.imageURL(for: artwork, width: width)
    }

    /// Forgets everything (pull to refresh, a new credential).
    public func removeAll() async {
        await store.removeAll()
        await disk?.removeAll()
        if let cinemeta = base as? CinemetaMetadataProvider { await cinemeta.clearRecentCatalogs() }
    }

    /// Forgets the lists only (pull to refresh): Trending, Popular, Discover's
    /// genres, coming soon and add-on catalogs. Title pages, seasons, credits
    /// and people stay, since refreshing a list doesn't make them stale and
    /// asking for them all again is slow.
    public func removeLists() async {
        await store.remove { key in
            key == "genres" || ["list:", "discover:", "upcoming:", "other:"].contains { key.hasPrefix($0) }
        }
        if let cinemeta = base as? CinemetaMetadataProvider { await cinemeta.clearRecentCatalogs() }
    }

    private actor Store {
        private struct Entry { let value: any Sendable; let stored: Date; var used: Date }
        /// One request shared by everyone asking for the same key. It's
        /// cancelled when the last of them is (Search drops a query on the
        /// next keystroke), so abandoned requests don't keep the connection busy.
        private struct Flight { let id: UUID; let task: Task<any Sendable, Error>; var waiters: Int }
        private var entries: [String: Entry] = [:]
        private var inflight: [String: Flight] = [:]
        private let capacity: Int
        private let now: @Sendable () -> Date

        init(capacity: Int, now: @escaping @Sendable () -> Date) {
            self.capacity = capacity
            self.now = now
        }

        func peek<T: Sendable>(_ key: String, lifetime: TimeInterval) -> T? {
            let date = now()
            guard let hit = entries[key], let value = hit.value as? T, date.timeIntervalSince(hit.stored) < lifetime else { return nil }
            entries[key]?.used = date
            return value
        }

        func value<T: Sendable>(_ key: String, lifetime: TimeInterval,
                                fetch: @escaping @Sendable () async throws -> T) async throws -> T {
            if let hit: T = peek(key, lifetime: lifetime) { return hit }
            try Task.checkCancellation()
            let flight: Flight
            if var running = inflight[key] {
                running.waiters += 1
                inflight[key] = running
                flight = running
            } else {
                flight = Flight(id: UUID(), task: Task { try await fetch() as any Sendable }, waiters: 1)
                inflight[key] = flight
            }
            let id = flight.id
            do {
                let fetched = try await withTaskCancellationHandler {
                    try await flight.task.value
                } onCancel: {
                    Task { await self.leave(key, id: id) }
                }
                if inflight[key]?.id == id { inflight[key] = nil }
                guard let value = fetched as? T else { throw MetadataError.decoding("cache type mismatch") }
                entries[key] = Entry(value: value, stored: now(), used: now())
                trim()
                return value
            } catch {
                if inflight[key]?.id == id { inflight[key] = nil }
                // Offline or TMDB down: an old answer beats an error page.
                if Self.isConnectivity(error), let stale = entries[key]?.value as? T { return stale }
                throw error
            }
        }

        /// Disk-backed variant for `Codable` values (`TitleDetail`, `Season`) so
        /// reopening a title across launches or offline avoids waiting on the network.
        func value<T: Codable & Sendable>(_ key: String, lifetime: TimeInterval,
                                          disk: MetadataDiskCache?, diskLifetime: TimeInterval,
                                          fetch: @escaping @Sendable () async throws -> T) async throws -> T {
            if let hit: T = peek(key, lifetime: lifetime) { return hit }
            if let disk, let saved: (value: T, stored: Date) = await disk.load(T.self, forKey: key),
               now().timeIntervalSince(saved.stored) < diskLifetime {
                entries[key] = Entry(value: saved.value, stored: saved.stored, used: now())
                trim()
                return saved.value
            }
            do {
                let fresh: T = try await value(key, lifetime: lifetime, fetch: fetch)
                if let disk { Task.detached(priority: .utility) { await disk.save(fresh, forKey: key) } }
                return fresh
            } catch {
                if Self.isConnectivity(error), let disk,
                   let stale: (value: T, stored: Date) = await disk.load(T.self, forKey: key) {
                    return stale.value
                }
                throw error
            }
        }

        /// A caller stopped waiting; the request goes when nobody is left.
        private func leave(_ key: String, id: UUID) {
            guard var flight = inflight[key], flight.id == id else { return }
            flight.waiters -= 1
            if flight.waiters > 0 { inflight[key] = flight; return }
            inflight[key] = nil
            flight.task.cancel()
        }

        func removeAll() { entries = [:] }

        func remove(where matches: @Sendable (String) -> Bool) {
            entries = entries.filter { !matches($0.key) }
        }

        func put<T: Sendable>(_ key: String, _ value: T) {
            entries[key] = Entry(value: value, stored: now(), used: now())
            trim()
        }

        private func trim() {
            guard entries.count > capacity else { return }
            let excess = entries.count - capacity
            for key in entries.sorted(by: { $0.value.used < $1.value.used }).prefix(excess).map(\.key) {
                entries[key] = nil
            }
        }

        static func isConnectivity(_ error: Error) -> Bool {
            switch error as? MetadataError {
            case .offline, .transport, .rateLimited, .server: true
            default: error is URLError
            }
        }
    }
}

// MARK: - Extras (trailers, airing, people)

extension CachedMetadataProvider: MetadataExtras {
    private var extras: (any MetadataExtras)? { base as? any MetadataExtras }

    /// Videos rarely change; airing info changes when an episode is announced.
    static let videosLifetime: TimeInterval = 6 * 3600
    static let airingLifetime: TimeInterval = 3600
    static let peopleLifetime: TimeInterval = 24 * 3600
    static let recommendationsLifetime: TimeInterval = 24 * 3600

    public func videos(for key: MediaKey, season: Int?) async throws -> [TitleVideo] {
        guard let extras else { throw MetadataError.notFound }
        if let native = await nativeKey(for: key) { return try await videos(for: native, season: season) }
        return try await store.value("videos:\(key.rawValue):\(season.map(String.init) ?? "-")", lifetime: Self.videosLifetime) {
            try await extras.videos(for: key, season: season)
        }
    }

    public func airing(for seriesKey: MediaKey) async throws -> AiringInfo {
        guard let extras else { throw MetadataError.notFound }
        if let native = await nativeKey(for: seriesKey) { return try await airing(for: native).rekeyed(to: seriesKey) }
        return try await store.value("airing:\(seriesKey.rawValue)", lifetime: Self.airingLifetime) {
            try await extras.airing(for: seriesKey)
        }
    }

    /// Asks the service again (the new-episode check), keeping the old answer if that fails.
    public func freshAiring(for seriesKey: MediaKey) async throws -> AiringInfo {
        guard let extras else { throw MetadataError.notFound }
        if let native = await nativeKey(for: seriesKey) { return try await freshAiring(for: native).rekeyed(to: seriesKey) }
        let info = try await extras.airing(for: seriesKey)
        await store.put("airing:\(seriesKey.rawValue)", info)
        return info
    }

    public func upcomingMovies(page: Int) async throws -> Page<Title> {
        guard let extras else { return Page(items: [], page: 1, totalPages: 1) }
        let raw: Page<Title> = try await store.value("upcoming:\(page)", lifetime: lifetimes.lists) {
            try await extras.upcomingMovies(page: page)
        }
        return filtered(raw)
    }

    public func credits(for key: MediaKey) async throws -> TitleCredits {
        guard let extras else { throw MetadataError.notFound }
        if let native = await nativeKey(for: key) { return try await credits(for: native) }
        return try await store.value("credits:\(key.rawValue)", lifetime: lifetimes.detail) {
            try await extras.credits(for: key)
        }
    }

    public func person(id: Int) async throws -> Person {
        guard let extras else { throw MetadataError.notFound }
        return try await store.value("person:\(id)", lifetime: Self.peopleLifetime) { try await extras.person(id: id) }
    }

    public func searchPeople(_ query: String) async throws -> [Person] {
        guard let extras else { return [] }
        let key = "people:" + query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try await store.value(key, lifetime: lifetimes.search) { try await extras.searchPeople(query) }
    }

    /// A people search still in memory, without asking (shown as you type).
    public func cachedPeople(_ query: String) async -> [Person]? {
        await store.peek("people:" + query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), lifetime: lifetimes.search)
    }

    public func filmography(personID: Int) async throws -> Filmography {
        guard let extras else { throw MetadataError.notFound }
        return try await store.value("filmography:\(personID)", lifetime: Self.peopleLifetime) {
            try await extras.filmography(personID: personID)
        }
    }

    public func collection(id: Int) async throws -> FilmCollection {
        guard let extras else { throw MetadataError.notFound }
        let c = try await store.value("collection:\(id)", lifetime: lifetimes.detail) { try await extras.collection(id: id) }
        guard let filter = contentFilter else { return c }
        let known = filterLock.withLock { certifications }
        return FilmCollection(id: c.id, name: c.name, overview: c.overview, poster: c.poster, backdrop: c.backdrop,
                              parts: c.parts.filter { filter.allows($0, certification: known[$0.key]) })
    }

    public func recommendations(for key: MediaKey, page: Int = 1) async throws -> Page<Title> {
        guard let extras, !(base is CinemetaMetadataProvider) else {
            return Page(items: [], page: page, totalPages: 1)
        }
        if let native = await nativeKey(for: key) { return try await recommendations(for: native, page: page) }
        let raw: Page<Title> = try await store.value("recs:\(key.rawValue):\(page)", lifetime: Self.recommendationsLifetime) {
            try await extras.recommendations(for: key, page: page)
        }
        return filtered(raw)
    }

    public func cachedRecommendations(for key: MediaKey, page: Int = 1) async -> Page<Title>? {
        await store.peek("recs:\(key.rawValue):\(page)", lifetime: Self.recommendationsLifetime)
    }
}

extension TitleDetail {
    /// The same page under `key` (a key saved under the other catalog).
    func rekeyed(to key: MediaKey) -> TitleDetail {
        let t = title
        let renamed = Title(key: key, kind: t.kind, name: t.name, overview: t.overview, releaseDate: t.releaseDate,
                            genreIDs: t.genreIDs, voteAverage: t.voteAverage, voteCount: t.voteCount, poster: t.poster,
                            backdrop: t.backdrop, originalLanguage: t.originalLanguage)
        return TitleDetail(title: renamed, tagline: tagline, runtimeMinutes: runtimeMinutes, genres: genres, cast: cast,
                           crew: crew, logo: logo, seasons: seasons, related: related, certification: certification,
                           imdbID: imdbID ?? key.imdbID, collection: collection, originalLanguage: originalLanguage,
                           keywords: keywords)
    }
}

extension Episode {
    /// The same episode under `seriesKey`.
    func rekeyed(to seriesKey: MediaKey) -> Episode {
        Episode(key: seriesKey.episode(season: seasonNumber, episode: number) ?? key, seasonNumber: seasonNumber,
                number: number, name: name, overview: overview, airDate: airDate, runtimeMinutes: runtimeMinutes, still: still)
    }
}

extension AiringInfo {
    func rekeyed(to seriesKey: MediaKey) -> AiringInfo {
        AiringInfo(seriesKey: seriesKey, status: status, lastEpisode: lastEpisode?.rekeyed(to: seriesKey),
                   nextEpisode: nextEpisode?.rekeyed(to: seriesKey))
    }
}

extension Season {
    /// The same season with its episodes under `seriesKey` (a key saved under the other catalog).
    func rekeyed(to seriesKey: MediaKey) -> Season {
        Season(seriesKey: seriesKey, number: number, name: name, overview: overview,
               episodes: episodes.map { $0.rekeyed(to: seriesKey) })
    }
}

/// Bounded JSON cache in Caches for `TitleDetail` and `Season` across launches.
actor MetadataDiskCache {
    private struct Box<T: Codable>: Codable {
        let stored: Date
        let value: T
    }

    private let directory: URL
    private let maxFiles: Int
    private let now: @Sendable () -> Date
    private var writesSincePrune = 0

    init(directory: URL, maxFiles: Int = 120, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.maxFiles = maxFiles
        self.now = now
    }

    func load<T: Codable & Sendable>(_ type: T.Type, forKey key: String) -> (value: T, stored: Date)? {
        let url = fileURL(forKey: key)
        guard let data = try? Data(contentsOf: url),
              let box = try? JSONDecoder().decode(Box<T>.self, from: data) else { return nil }
        return (box.value, box.stored)
    }

    func save<T: Codable & Sendable>(_ value: T, forKey key: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(Box(stored: now(), value: value)) else { return }
        try? data.write(to: fileURL(forKey: key), options: .atomic)
        writesSincePrune += 1
        if writesSincePrune >= 20 {
            writesSincePrune = 0
            prune()
        }
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fileURL(forKey key: String) -> URL {
        let safe = key.map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }
        return directory.appending(path: String(safe) + ".json")
    }

    private func prune() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: .skipsHiddenFiles),
              urls.count > maxFiles else { return }
        let sorted = urls.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        for url in sorted.prefix(urls.count - maxFiles) { try? fm.removeItem(at: url) }
    }
}

private extension JSONEncoder {
    /// The same query always makes the same cache key.
    static let sortedKeys: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }()
}
