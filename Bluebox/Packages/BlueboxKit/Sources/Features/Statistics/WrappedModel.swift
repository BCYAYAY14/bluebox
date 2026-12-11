import Domain
import Foundation
import Persistence

/// Everything one Wrapped story shows: the year, and the posters and photo
/// its slides put behind themselves (looked up when it opens, not kept).
struct WrappedStoryData: Sendable, Equatable {
    let wrapped: Wrapped
    /// Poster by ranked id (a show or film's media key).
    let posters: [String: Artwork]
}

/// Past years' Wrapped, kept per profile the first time each is made, so a
/// rewatch in the new year can't rewrite last year's story. Application
/// Support, beside the library (Caches on Apple TV, which has nothing else).
enum WrappedArchive {
    static func url(profileID: String) -> URL {
        let safe = String(profileID.map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" })
        #if os(tvOS)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return base.appending(path: "Bluebox/Wrapped-\(safe).json")
    }

    static func load(profileID: String) -> [Int: Wrapped] {
        guard let data = try? Data(contentsOf: url(profileID: profileID)),
              let list = try? JSONDecoder().decode([Wrapped].self, from: data) else { return [:] }
        return Dictionary(list.map { ($0.year, $0) }) { a, _ in a }
    }

    static func save(_ wrapped: Wrapped, profileID: String) {
        var all = load(profileID: profileID)
        // Unchanged since it was last kept: nothing to write.
        if all[wrapped.year] == wrapped { return }
        all[wrapped.year] = wrapped
        let url = url(profileID: profileID)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(all.values.sorted { $0.year < $1.year }) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

extension AppModel {
    /// Wrapped shows at all: both its switch and Statistics are on.
    var wrappedEnabled: Bool { featureSwitches.statistics && featureSwitches.wrapped }

    /// The year My Bluebox and Home lead with now, if any (December and January).
    func featuredWrappedYear(now: Date = Date()) -> Int? {
        wrappedEnabled ? WrappedRules.featuredYear(now: now) : nil
    }

    /// One year's story for the current profile. The current year is worked
    /// out afresh; a past year comes from the archive, or is worked out once
    /// and kept. Nil when there's too little watching for a story.
    ///
    /// Worked out once per profile, year and library change, and shared:
    /// Home's banner, My Bluebox and the story all ask for it, often at once.
    /// It runs at the asker's priority (the banner asks at a low one), raised
    /// when a more urgent asker waits for it.
    func wrappedStory(year: Int, now: Date = Date()) async -> WrappedStoryData? {
        let key = "\(currentProfileID)|\(year)|\(Calendar.current.component(.year, from: now))|\(libraryRevision)"
        if let cached = wrappedStoryCache, cached.key == key { return await cached.task.value }
        let task = Task(priority: Task.currentPriority) { await self.makeWrappedStory(year: year, now: now) }
        wrappedStoryCache = (key, task)
        return await task.value
    }

    private func makeWrappedStory(year: Int, now: Date) async -> WrappedStoryData? {
        let profile = currentProfileID
        let calendar = Calendar.current
        let isPast = year < calendar.component(.year, from: now)
        let priority = Task.currentPriority
        // Only a past year is ever read back from the archive.
        let archived = isPast ? await Task.detached(priority: priority) { WrappedArchive.load(profileID: profile)[year] }.value : nil
        let wrapped: Wrapped
        if let archived {
            wrapped = archived
        } else {
            let store = self.store
            // Only that year's records: Wrapped counts a record in the year it was last watched.
            let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .distantPast
            let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? .distantFuture
            let records = (try? await store.progress(updatedFrom: start, to: end)) ?? []
            let cached = (try? await store.titles(for: Array(Set(records.map { $0.key.seriesKey ?? $0.key })))) ?? [:]
            let titles = cached.mapValues { WatchStatistics.TitleInfo(name: $0.name, genreIDs: $0.genreIDs) }
            let names = await statisticsGenreNames()
            let figures = await Task.detached(priority: priority) {
                WatchStatistics.year(year, records: records, titles: titles, genreNames: names)
            }.value
            wrapped = Wrapped(figures: figures, topActor: await wrappedTopActor(figures))
            guard profile == currentProfileID else { return nil }
            // Kept so the story stays as it was once the year is over.
            if wrapped.hasStory { Task.detached(priority: .utility) { WrappedArchive.save(wrapped, profileID: profile) } }
        }
        guard wrapped.hasStory else { return nil }
        let keys = (wrapped.figures.topShows + wrapped.figures.topFilms).map { MediaKey(rawValue: $0.id) }
        let posters = ((try? await store.titles(for: keys)) ?? [:]).reduce(into: [String: Artwork]()) { out, pair in
            if let poster = pair.value.poster { out[pair.key.rawValue] = poster }
        }
        return WrappedStoryData(wrapped: wrapped, posters: posters)
    }

    /// The actor across the year's top shows and films, from their cast lists
    /// (title details are cached, so this rarely reaches the network). Nil
    /// when nobody is in two of them, or the details can't be had.
    private func wrappedTopActor(_ figures: WatchStatistics.Year) async -> Wrapped.Actor? {
        let ranked = figures.topShows + figures.topFilms
        guard ranked.count >= 2 else { return nil }
        let metadata = self.metadata
        let casts = await withTaskGroup(of: (Int, [CreditPerson]).self) { group in
            for (i, item) in ranked.enumerated() {
                group.addTask { (i, (try? await metadata.detail(for: MediaKey(rawValue: item.id)))?.cast ?? []) }
            }
            var out = [Int: [CreditPerson]]()
            for await (i, cast) in group { out[i] = cast }
            return out
        }
        return WrappedRules.topActor(ranked.enumerated().map { i, item in (item.name, item.seconds, casts[i] ?? []) })
    }

    // MARK: Home banner

    private func wrappedBannerKey(_ year: Int) -> String {
        FeatureSwitches.Key.profile(currentProfileID, "wrappedBannerSeen.\(year)")
    }

    /// Home's banner shows once per profile per year: until it's opened or closed.
    func wrappedBannerYear(now: Date = Date()) -> Int? {
        guard let year = featuredWrappedYear(now: now), prefs.value(Bool.self, for: wrappedBannerKey(year)) != true else { return nil }
        return year
    }

    func dismissWrappedBanner(year: Int) {
        prefs.set(true, for: wrappedBannerKey(year))
        wrappedRevision += 1
    }
}
