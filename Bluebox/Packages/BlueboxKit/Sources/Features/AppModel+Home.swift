import Domain
import Foundation
import Metadata
import Persistence

// Not Interested (question 16 A) and Continue Watching's next-episode cards.

extension AppModel {
    /// A local, per-profile filter. Keeping progress untouched also keeps a
    /// hold off the watch history sent to Trakt.
    static func holdKey(_ profile: String) -> String { "bluebox.onHold." + profile }

    var heldShows: [Title] {
        _ = libraryRevision
        return prefs.value([Title].self, for: Self.holdKey(currentProfileID)) ?? []
    }

    func setOnHold(_ title: Title, held: Bool) {
        guard title.kind == .series else { return }
        var shows = heldShows.filter { $0.key != title.key }
        if held { shows.insert(title, at: 0) }
        let profile = currentProfileID
        prefs.set(shows, for: Self.holdKey(profile))
        libraryRevision += 1
        showToast(AppToast(title.name, message: held ? "On Hold" : "Returned to Continue Watching",
                           verbatim: .title, actionTitle: "Undo") { [weak self] in
            guard let self, currentProfileID == profile else { return }
            var current = heldShows.filter { $0.key != title.key }
            if !held { current.insert(title, at: 0) }
            prefs.set(current, for: Self.holdKey(profile))
            libraryRevision += 1
        })
    }

    func watchingProgress(limit: Int) async throws -> [WatchProgress] {
        let held = Set(heldShows.map(\.key))
        let progress = try await store.continueWatching(limit: limit + held.count)
        return Array(progress.filter { !held.contains($0.key.seriesKey ?? $0.key) }.prefix(limit))
    }

    /// The current profile's hidden titles, newest first.
    public func hiddenTitleList() -> [HiddenTitle] {
        _ = hiddenRevision
        return hiddenTitles.all(profileID: currentProfileID)
    }

    /// Keys of the current profile's hidden titles.
    func hiddenKeys() -> Set<MediaKey> {
        _ = hiddenRevision
        return hiddenTitles.keys(profileID: currentProfileID)
    }

    /// "Not Interested": leaves Home's rows at once, with Undo in a toast.
    public func hideTitle(_ title: Title) {
        let profile = currentProfileID
        hiddenTitles.hide(title, profileID: profile)
        hiddenRevision += 1
        showToast(AppToast(title.name, message: "Hidden from Home", verbatim: .title, actionTitle: "Undo") { [weak self] in
            self?.unhideTitle(title.key, profileID: profile)
        })
    }

    /// Settings › Hidden Titles: shows it on Home again.
    public func unhideTitle(_ key: MediaKey) {
        unhideTitle(key, profileID: currentProfileID)
    }

    private func unhideTitle(_ key: MediaKey, profileID: String) {
        hiddenTitles.unhide(key, profileID: profileID)
        hiddenRevision += 1
    }

    /// Remove from Row on a next-episode card: a reset record for the next
    /// episode takes the show out (as Remove does for one in progress), and
    /// syncs. Undo makes the finished episode the newest record again.
    func dismissUpNext(_ entry: WatchEntry) async {
        guard let next = entry.next?.key else { return }
        let finished = entry.progress
        _ = try? await store.save(WatchProgress(key: next, position: 0, duration: nil, updatedAt: .now, deviceID: prefs.deviceID))
        noteLibraryChanged()
        showToast(AppToast("Removed from Continue Watching", actionTitle: "Undo") { [weak self] in
            guard let self else { return }
            var restored = finished
            restored.updatedAt = .now
            restored.deviceID = self.prefs.deviceID
            Task {
                _ = try? await self.store.save(restored)
                self.noteLibraryChanged()
            }
        })
    }

    /// What Home knows about these shows without asking the network: seasons
    /// from a detail still in memory (the sample catalog answers locally) and
    /// the last aired episode from the new-episode tracker.
    func showInfo(for shows: [MediaKey]) async -> [MediaKey: ContinueWatchingRules.ShowInfo] {
        var out: [MediaKey: ContinueWatchingRules.ShowInfo] = [:]
        let cached = metadata as? CachedMetadataProvider
        for s in shows {
            var info = ContinueWatchingRules.ShowInfo()
            if let cached {
                info.seasons = await cached.cachedDetail(for: s)?.seasons
                if let airing = await cached.cachedAiring(for: s), let last = airing.lastEpisode,
                   let date = last.airDate, date <= .now {
                    info.lastAired = last.key
                    info.lastAiredDate = date
                }
            } else if catalogMode == .sample {
                info.seasons = try? await metadata.detail(for: s).seasons
            }
            if info.lastAired == nil, let raw = features.tracker.lastSeen[s.rawValue], !raw.isEmpty {
                info.lastAired = MediaKey(rawValue: raw)
            }
            out[s] = info
        }
        return out
    }

    /// Every rating, for Top Picks, with the taste step's picks as "I Like This"
    /// under them (a real rating of the same title wins). Trakt/SIMKL 1–10 ratings
    /// map smoothly onto the 0.5–5.0★ scale.
    func ratingEntries() -> [MediaKey: RatingEntry] {
        TastePicks.asRatings(TastePicks.load(currentProfileID),
                             over: trakt.allRatings().mapValues { RatingEntry(stars: Double($0.rating) / 2.0, date: $0.date) },
                             at: TastePicks.date(currentProfileID))
    }

    /// Reads locally cached `TitleTraits` for `keys` (prefers in-memory `TitleDetail`
    /// for directors, cast, keywords, runtime, and language; falls back to stored `Title`).
    /// Never makes a network request.
    func cachedTraits(for keys: [MediaKey]) async -> [MediaKey: TitleTraits] {
        guard !keys.isEmpty else { return [:] }
        var out: [MediaKey: TitleTraits] = [:]
        let stored = (try? await store.titles(for: keys)) ?? [:]
        for (k, title) in stored {
            out[k] = TitleTraits(title)
        }
        if let cached = metadata as? CachedMetadataProvider {
            for k in keys {
                if let detail = await cached.cachedDetail(for: k) {
                    out[k] = TitleTraits(detail)
                }
            }
        }
        return out
    }

    // MARK: - Home layout

    /// Add-on catalog row IDs currently enabled on Home for this profile.
    public func availableHomeAddonRowIDs() -> [HomeRowID] {
        addonSettings.homeCatalogs(debridKey: debridKey).map {
            .addonCatalog(addonID: $0.addon.id, catalogID: $0.catalog.id)
        }
    }

    /// Catalog display names for currently enabled add-on catalogs, keyed by `HomeRowID`.
    func availableHomeAddonTitles() -> [HomeRowID: String] {
        Dictionary(
            addonSettings.homeCatalogs(debridKey: debridKey).map {
                (HomeRowID.addonCatalog(addonID: $0.addon.id, catalogID: $0.catalog.id), $0.catalog.name)
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// External list display names for currently pinned MDBList & Trakt lists, keyed by `HomeRowID`.
    func availableHomeExternalListTitles() -> [HomeRowID: String] {
        externalLists.homeRowTitles
    }

    /// Reader for pinned MDBList & Trakt lists using the active catalog's bridge, cache, and maturity filter.
    var externalListReader: ExternalListReader {
        let traktModel = trakt
        return ExternalListReader(
            mdblist: mdblistClient,
            fetchTraktItems: { user, listID, limit in
                try await traktModel.fetchListItems(user: user, listID: listID, limit: limit)
            },
            preferTMDB: catalogMode == .live,
            bridge: catalogMode == .live ? keyBridge : nil,
            cache: metadata as? CachedMetadataProvider,
            contentFilter: currentProfile.contentFilter
        )
    }

    /// The current profile's Home layout reconciled against available add-on catalogs and external lists.
    public func reconciledHomeLayout(availableExternalLists: [HomeRowID]? = nil) -> HomeLayoutConfig {
        settings.homeLayout.reconciled(
            availableAddons: availableHomeAddonRowIDs(),
            availableExternalLists: availableExternalLists ?? externalLists.homeRowIDs
        )
    }

    /// Resets the current profile's Home layout to default, appending currently available add-ons and external lists.
    public func resetHomeLayout(availableExternalLists: [HomeRowID]? = nil) {
        settings.homeLayout = HomeLayoutConfig.defaultConfig().reconciled(
            availableAddons: availableHomeAddonRowIDs(),
            availableExternalLists: availableExternalLists ?? externalLists.homeRowIDs
        )
    }
}
