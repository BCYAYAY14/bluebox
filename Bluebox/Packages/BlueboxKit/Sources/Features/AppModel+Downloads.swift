import Addons
import Domain
import Downloads
import DownloadsActivity
import Foundation
import Observation
import Persistence
import Playback
import TorrentStreaming
#if os(iOS)
import BackgroundTasks
#endif

// MARK: - Downloads

extension AppModel {
    static let streamHoldReason = "Waits while you stream this release"

    /// Wires the queue to libtorrent (torrents) and the sources (fresh links). Called from init.
    func configureDownloads() {
        let manager = downloads
        let torrents = torrentDownloads
        let registry = registry
        let addonsID = addons.id
        let base = downloads.directory
        let addons = addons
        manager.resolveResource = { variant in
            // Debrid releases' IDs are their links; asking the add-on source
            // for anything else would start a stream.
            if variant.sourceID == addonsID {
                guard let url = URL(string: variant.id), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                    throw SourceError.notFound
                }
                try await addons.check(url, expectedBytes: variant.sizeBytes)
                return PlaybackResource(variant: variant, url: url)
            }
            return try await registry.resolve(variant)
        }
        manager.external = ExternalDownloadRunner(
            start: { record in
                guard let torrent = StremioSource.torrent(fromVariantID: record.origin.id) else {
                    manager.externalFailed(record.id, message: "This torrent link isn't valid.")
                    return
                }
                let id = record.id
                let folder = torrents.folder(for: id)
                // The episode picks its file out of a season pack (whose variants carry no file index).
                let episode = record.mediaKey?.episodeNumbers.map { EpisodeNumber(season: $0.season, episode: $0.episode) }
                await torrents.start(id: id, magnet: torrent.magnet, fileIndex: torrent.fileIndex, episode: episode) { event in
                    switch event {
                    case .connecting:
                        manager.externalConnecting(id)
                    case .progress(let p):
                        manager.externalProgress(id, receivedBytes: p.receivedBytes, totalBytes: p.totalBytes,
                                                 bytesPerSecond: p.bytesPerSecond, peers: p.peers)
                    case .completed(let relative):
                        let file = folder.appending(path: relative)
                        let name = String(file.path.dropFirst(base.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        manager.externalCompleted(id, fileName: name)
                    case .failed(let message):
                        manager.externalFailed(id, message: message)
                    case .gaveUp(let message):
                        manager.externalFailed(id, message: message, needsAnotherRelease: true)
                    }
                }
            },
            stop: { id in await torrents.pause(id) },
            delete: { id in await torrents.delete(id) })
    }

    /// Starts the queue (unfinished downloads resume) once sources are registered.
    func startDownloadQueue() {
        announceDownloadChanges()  // what finished or failed since the index was saved (a background launch)
        finishLeftoverDownloadDeletes()
        loadUpgradeOffers()
        let keep = Set(downloads.all().filter(\.isTorrent).map(\.id))
        let torrents = torrentDownloads
        let manager = downloads
        // Not delayed with the chores below: the prune works from the list
        // taken here, so it has to run before the queue starts adding to it.
        Task { [weak self] in
            await torrents.pruneFolders(keeping: keep)
            manager.activate()
            self?.finishUpgrades()  // swaps that completed while Bluebox wasn't running
        }
        // Housekeeping waits until launch has settled, at low priority, so
        // Home's reads of the library and the add-ons' first searches go first.
        let store = store
        Task(priority: .background) { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self else { return }
            // Once a launch: titles not seen for months leave the title cache,
            // except downloaded ones, whose rows and pages read it offline.
            let downloaded = Set(self.downloads.all().compactMap(\.mediaKey))
            _ = try? await store.pruneTitleCache(keeping: downloaded)
            await self.sweepWatchedFilms()
            await self.dailyUpgradeCheck()
        }
        DownloadPowerMonitor.shared.start(manager: downloads)
        downloadLifecycle.isPlaying = { [weak self] in self?.activePlayer?.snapshot.status.isActive == true }  // buffering too
        downloadLifecycle.isPlayerOpen = { [weak self] in self?.activePlayer != nil }
        downloadLifecycle.isServingExternalPlayer = { [weak self] in self?.isServingExternalPlayer == true }
        downloadLifecycle.start(manager: downloads)
        downloadsPresence.liveActivityEnabled = { [weak self] in self?.featureSwitches.liveActivity == true }
        downloadsPresence.currentState = { [manager] in DownloadsActivityState.summary(manager.all(), live: manager.liveStats) }
        downloadsPresence.start()
    }

    // MARK: Background (iOS)

    /// The processing task that resumes torrent downloads while the device
    /// charges (Info.plist › BGTaskSchedulerPermittedIdentifiers; DownloadLifecycle).
    public nonisolated static let downloadResumeTaskID = "app.bluebox.downloads.resume"

    /// Registers the download processing task. Call once, before the app
    /// finishes launching (the app delegate does).
    /// `nonisolated` so the BGTaskScheduler callback doesn't inherit `@MainActor`
    /// isolation and trap with `_dispatch_assert_queue_fail` on BGTaskScheduler's queue.
    public nonisolated static func registerBackgroundDownloadTask() {
        #if os(iOS)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: downloadResumeTaskID, using: nil) { task in
            nonisolated(unsafe) let task = task
            Task { @MainActor in
                guard let processing = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
                await handleBackgroundDownloads(processing)
            }
        }
        #endif
    }

    #if os(iOS)
    /// Runs the processing task: uses the running app, or opens the library
    /// and starts the download queue just for it.
    static func handleBackgroundDownloads(_ task: BGProcessingTask) async {
        let app: AppModel
        if let current { app = current } else {
            guard let fresh = try? await AppModel.liveReadingSecrets() else { task.setTaskCompleted(success: false); return }
            current = fresh
            app = fresh
        }
        app.downloadLifecycle.adoptProcessingTask(task)
        await app.bootstrap()  // starts the queue once; nothing if the app is already running
        app.downloadLifecycle.beginProcessing()
    }
    #endif

    public func setDownloadSettings(_ settings: DownloadSettings) {
        downloadSettings = settings
        prefs.set(settings, for: PreferenceKey.downloadSettings)
        downloads.update(settings: settings)
    }

    /// True when `key` (a movie or episode) is saved on this device and plays
    /// offline. For a series key, true when any of its episodes is. Views that
    /// call this refresh as downloads change.
    public func isDownloaded(_ key: MediaKey) -> Bool {
        _ = downloadsRevision
        return downloads.isDownloaded(key)
    }

    /// The newest download of `key`, in any state. Views that call this
    /// refresh when that key's downloads change, not on every other
    /// download's progress (`DownloadKeyRevisions`).
    public func download(for key: MediaKey) -> DownloadRecord? {
        downloadKeyRevisions.observe(key)
        return downloads.records(for: key).sorted { $0.createdAt > $1.createdAt }.first
    }

    /// The offline copy of `key`, if one is saved.
    func downloadedVariant(for key: MediaKey) -> MediaVariant? {
        downloads.completedRecord(for: key).map { DownloadsSource(manager: downloads).variant($0) }
    }

    /// The offline copy of exactly this release, if it was downloaded.
    func downloadedCopy(of variant: MediaVariant) -> MediaVariant? {
        guard variant.location != .downloaded, let r = downloads.record(for: variant), r.state == .completed else { return nil }
        return DownloadsSource(manager: downloads).variant(r)
    }

    /// The variant a download of `key` would use, if any source allows it.
    public func downloadableVariant(for key: MediaKey) async -> MediaVariant? {
        let candidates = await availability(for: key).variants.filter { $0.isDownloadable && $0.location == .remote }
        return chooseVariant(candidates, for: key)
    }

    /// - Parameter automatic: Bluebox is downloading this by itself (Smart
    ///   Downloads, new episodes): it keeps to the download window and Wi‑Fi,
    ///   only takes a release within the quality and size caps, and fails
    ///   quietly (in the log) instead of with an alert.
    /// - Parameter mobileData: as `DownloadManager.setMobileData`, set as it's queued.
    /// - Returns: true when it's in the queue (or already was).
    @discardableResult
    public func startDownload(key: MediaKey, title: String, subtitle: String? = nil, automatic: Bool = false,
                              mobileData: Bool? = nil) async -> Bool {
        // The button shows "preparing" at once, while a release is found.
        preparingDownloads.insert(key)
        defer { preparingDownloads.remove(key) }
        guard let variant = await downloadableVariant(for: key) else {
            if automatic {
                Log.sources.info("Automatic download skipped: nothing downloadable for \(key.rawValue, privacy: .public)")
            } else {
                alert = AppAlert(title: "Can't download", message: DownloadError.notDownloadable.localizedDescription)
            }
            return false
        }
        if variant.sourceID == addons.id {
            return await downloadFromAddons(key: key, title: title, subtitle: subtitle, automatic: automatic, mobileData: mobileData)
        }
        return await enqueueDownload(variant, key: key, title: title, subtitle: subtitle, automatic: automatic, mobileData: mobileData)
    }

    /// Downloads one release the user picked: debrid over HTTPS, torrents with libtorrent.
    @discardableResult
    public func download(_ release: AddonRelease, for item: NowPlayingItem) async -> Bool {
        await download(release, for: item, automatic: false)
    }

    /// The release picker's Download: says it's queued, and when the title
    /// already has a download of another release, asks whether this one
    /// replaces it rather than quietly adding a second copy.
    func downloadPicked(_ release: AddonRelease, for item: NowPlayingItem) async {
        let variant = await addons.variant(for: release, key: item.key)
        let existing = downloads.records(for: item.key).filter { !PendingDownloadDeletes.shared.contains($0.id) }
        if let same = existing.first(where: { $0.id == DownloadRecord.id(for: variant) }), !same.isFailed, same.state != .paused {
            showToast(AppToast(same.state == .completed ? "Already downloaded" : "Already downloading", verbatimMessage: item.title, style: .info))
            return
        }
        guard let current = existing.first(where: { $0.id != DownloadRecord.id(for: variant) }) else {
            await downloadPickedNow(release, for: item, replacing: nil)
            return
        }
        let finished = current.state == .completed
        let what = [current.releaseName, current.origin.resolution].compactMap { $0 }.first.map { " (\($0))" } ?? ""
        alert = AppAlert(
            title: String(localized: "Replace current download?"),
            message: finished
                ? "“\(item.title)” is already downloaded\(what). The one you have stays until this one is in."
                : "“\(item.title)” is already downloading\(what). Replacing cancels it.",
            actions: [
                .init(String(localized: "Replace"), role: .primary) { [weak self] in
                    Task { await self?.downloadPickedNow(release, for: item, replacing: current) }
                },
                .init(String(localized: "Keep Both"), role: .secondary) { [weak self] in
                    Task { await self?.downloadPickedNow(release, for: item, replacing: nil) }
                },
                .init(String(localized: "Cancel"), role: .cancel),
            ])
    }

    private func downloadPickedNow(_ release: AddonRelease, for item: NowPlayingItem, replacing current: DownloadRecord?) async {
        // A finished copy goes once the new one is in (as Swap does); an unfinished one goes now.
        let finished = current?.state == .completed
        if let current, !finished { deleteDownloads([current]) }
        guard await download(release, for: item, automatic: false, replaces: finished ? current?.id : nil) else { return }
        // Held for Wi‑Fi: "Will start on Wi‑Fi" (with Download Now) has already said so.
        let variant = await addons.variant(for: release, key: item.key)
        if let r = downloads.record(for: variant), mobileDataDownloadNotice(for: r, title: item.title) != nil { return }
        let name = item.subtitle.map { "\(item.title) · \($0)" } ?? item.title
        showToast(AppToast("Downloading", verbatimMessage: "\(name) · \(DownloadUpgrade.label(release))", style: .success))
    }

    /// - Parameter replaces: the download this one upgrades (Swap); it goes once this one finishes.
    /// - Returns: true when it's in the queue.
    @discardableResult
    func download(_ release: AddonRelease, for item: NowPlayingItem, automatic: Bool, replaces: String? = nil,
                  mobileData: Bool? = nil) async -> Bool {
        if release.magnet != nil, !release.isDebrid, !TorrentStreamer.isAvailable {
            if !automatic {
                alert = AppAlert(title: "Can't download", message: TorrentStreamError.unavailableOnThisPlatform.localizedDescription)
            }
            return false
        }
        // A link that leads to an add-on's notice clip (expired plan, not cached) isn't worth queueing.
        do {
            try await addons.check(release)
        } catch let error as DebridLinkError {
            if automatic {
                Log.sources.error("Automatic download skipped: debrid link is a notice clip (\(error.problem.rawValue, privacy: .public))")
            } else {
                alert = debridAlert(error, title: "Couldn't download “\(item.title)”", item: item)
            }
            return false
        } catch {}
        let variant = await addons.variant(for: release, key: item.key)
        let resource = release.url.map { PlaybackResource(variant: variant, url: $0) }
        return await enqueueDownload(variant, key: item.key, title: item.title, subtitle: item.subtitle, resource: resource,
                              automatic: automatic, replaces: replaces, mobileData: mobileData)
    }

    /// The release a download of `key` takes when Bluebox picks: the add-ons'
    /// order within the title's download rule (quality cap, size cap, audio
    /// language). `strict` (automatic downloads) gives nil rather than break the caps.
    func downloadRelease(for key: MediaKey, strict: Bool) async throws -> AddonRelease? {
        SmartDownloads.pickRelease(try await addons.releases(for: key), rule: downloadSettings.rule(for: key), strict: strict)
    }

    /// Downloads the best release for a title within its download rule: a
    /// debrid link if there is one, otherwise a torrent.
    @discardableResult
    func downloadFromAddons(key: MediaKey, title: String, subtitle: String?, automatic: Bool = false,
                            mobileData: Bool? = nil) async -> Bool {
        do {
            guard let release = try await downloadRelease(for: key, strict: automatic) else {
                if automatic {
                    Log.sources.info("Automatic download skipped: no release within the caps for \(key.rawValue, privacy: .public)")
                } else {
                    alert = AppAlert(title: "Can't download", message: "The add-ons didn't find a release of this.")
                }
                return false
            }
            return await download(release, for: NowPlayingItem(key: key, title: title, subtitle: subtitle), automatic: automatic,
                                  mobileData: mobileData)
        } catch {
            if automatic {
                Log.sources.error("Automatic download failed (\(key.rawValue, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                return false
            }
            report(error, title: "Couldn't download “\(title)”", context: .addons) { [weak self] in
                await self?.downloadFromAddons(key: key, title: title, subtitle: subtitle)
            }
            return false
        }
    }

    @discardableResult
    private func enqueueDownload(_ variant: MediaVariant, key: MediaKey, title: String, subtitle: String?,
                                 resource: PlaybackResource? = nil, automatic: Bool = false, replaces: String? = nil,
                                 mobileData: Bool? = nil) async -> Bool {
        let artwork = await self.title(for: key.seriesKey ?? key).flatMap { imageURL($0.poster, width: 120) }
        do {
            let record = try downloads.enqueue(variant, key: key, title: title, subtitle: subtitle, artworkURL: artwork,
                                               resource: resource, automatic: automatic, replaces: replaces, mobileData: mobileData)
            if automatic { return true }  // quiet: it waits for Wi‑Fi and the download window by design
            // No "Downloading…" toast: the button turns into progress and the tab's badge goes up.
            // Only the case where it won't start yet is worth saying.
            if let notice = mobileDataDownloadNotice(for: record, title: title) {  // "Will start on Wi‑Fi" (MobileData.swift)
                showToast(notice)
            }
            // The first download is when "Downloaded" alerts start to matter; iOS asks only once.
            Task { _ = await EpisodeNotifications.requestPermission() }
            return true
        } catch DownloadError.alreadyInQueue {
            // Already downloading: nothing changes, so nothing to say.
            return true
        } catch DownloadError.alreadyDownloaded {
            if !automatic { alert = AppAlert(title: "Already downloaded", message: "This release is already in Downloads.") }
            return false
        } catch {
            if automatic {
                Log.sources.error("Automatic download not queued (\(title, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            } else {
                report(error, title: "Couldn't start the download", context: .download)
            }
            return false
        }
    }

    /// Says when a download finishes or fails while you're elsewhere in the
    /// app, and with a notification when Bluebox is out of sight. The first
    /// look compares with the index as it was at launch, so a background
    /// launch for transfers that finished meanwhile still says so.
    /// `records`: the downloads already read, when the caller has them.
    func announceDownloadChanges(_ records: [DownloadRecord]? = nil) {
        let all = records ?? downloads.all()
        let before = lastDownloadStates ?? downloads.launchStates
        lastDownloadStates = Dictionary(all.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let outOfSight = DownloadLifecycle.isOutOfSight
        var failures: [(record: DownloadRecord, message: String)] = []
        for (record, news) in DownloadNews.changes(from: before, to: all) {
            let name = record.subtitle.map { "\(record.title) · \($0)" } ?? record.title
            switch news {
            case .finished:
                if record.replaces != nil {
                    finishUpgrades()
                } else {
                    // The name is shown as it is, never looked up in the translations.
                    showToast(AppToast("Downloaded", message: name, style: .success, verbatim: .message, actionTitle: "Play") { [weak self] in
                        Task { await self?.playDownload(record) }
                    })
                }
                if outOfSight { DownloadLifecycle.notifyFinished(record) }
                Task { await fetchSubtitles(for: record) }
            case .failed(let message):
                Log.sources.error("Download failed (\(record.title, privacy: .public)): \(message, privacy: .public)")
                failures.append((record, message))
                if outOfSight && record.isAutomatic != true { DownloadLifecycle.notifyFailed(record, message: message) }
            }
        }
        let spaceFailed = failures.filter { $0.record.failedForSpace == true }.map(\.record)
        if !spaceFailed.isEmpty, downloadSettings.deleteAfterWatching {
            Task { await self.recoverFromLowDiskSpace(failed: spaceFailed) }
        }
        announceFailures(failures)
    }

    /// Prunes the oldest watched downloads when a transfer fails for disk space
    /// and retries the failed download(s) if enough room was freed.
    private func recoverFromLowDiskSpace(failed: [DownloadRecord]) async {
        let storage = await Task.detached { [downloads] in downloads.storage() }.value
        guard let free = storage.freeBytes else { return }
        let needed = failed.reduce(Int64(0)) { $0 + max(0, SmartDownloads.size($1) - $1.receivedBytes) }
        guard needed > 0 else { return }
        let all = downloads.all()
        let recent = (try? await store.recent(limit: 1000)) ?? []
        let finishedAt = Dictionary(recent.filter(\.isCompleted).map { ($0.key, $0.updatedAt) }, uniquingKeysWith: { max($0, $1) })
        let watched: [(record: DownloadRecord, watchedAt: Date)] = all.compactMap { r in
            guard r.state == .completed, let key = r.mediaKey, let at = finishedAt[key] else { return nil }
            return (r, at)
        }
        guard let toRemove = SmartDownloads.makeDiskRoom(neededBytes: needed, freeBytes: free, watched: watched),
              !toRemove.isEmpty else { return }
        downloads.delete(toRemove.map(\.id))
        downloads.resume(failed.map(\.id))
        showToast(AppToast("Freed space for downloads",
                           message: "Removed \(toRemove.count) watched download\(toRemove.count == 1 ? "" : "s") and resumed."))
    }

    /// One notice for what failed together (a season short of space), not one per episode.
    private func announceFailures(_ failures: [(record: DownloadRecord, message: String)]) {
        guard let first = failures.first else { return }
        if failures.count == 1 {
            let record = first.record
            let name = record.subtitle.map { "\(record.title) · \($0)" } ?? record.title
            // A torrent nobody shares won't come back with a Retry: offer the next release instead.
            let another = record.suggestsAnotherRelease
            showToast(AppToast("Download failed", verbatimMessage: "\(name)\n\(AppToast.translated(first.message))", style: .error,
                               actionTitle: another ? "Try Another Release" : "Retry") { [weak self] in
                guard let self else { return }
                if another { Task { await self.tryAnotherRelease(record) } } else { self.downloads.resume(record.id) }
            })
            return
        }
        let ids = failures.map(\.record.id)
        showToast(AppToast(String(localized: "\(String(failures.count)) downloads failed"), message: first.message, style: .error, actionTitle: "Retry All") { [weak self] in
            self?.downloads.resume(ids)
        })
    }

    /// Try Another Release: a torrent download nobody shares makes way for
    /// the next release the add-ons offer (not the same torrent again),
    /// picked within the title's download rule like any download.
    func tryAnotherRelease(_ r: DownloadRecord) async {
        guard let key = r.mediaKey else { return }
        showToast(AppToast("Finding another release…", verbatimMessage: r.title, style: .info))
        do {
            let others = DownloadNews.otherReleases(try await addons.releases(for: key), than: r)
            guard let release = SmartDownloads.pickRelease(others, rule: downloadSettings.rule(for: key), strict: false) else {
                showToast(AppToast("No other release", verbatimMessage: "\(r.title)\n\(AppToast.translated("The add-ons didn't find another release."))", style: .info))
                return
            }
            // The old one stays until the new one is in the queue; then it goes, with Undo.
            let item = NowPlayingItem(key: key, title: r.title, subtitle: r.subtitle, artworkURL: r.artworkURL)
            let variant = await addons.variant(for: release, key: key)
            let wasThere = downloads.record(for: variant) != nil  // Undo leaves alone what was already queued
            guard await download(release, for: item, automatic: false) else { return }
            guard let new = downloads.record(for: variant), new.id != r.id else { return }
            let name = r.subtitle.map { "\(r.title) · \($0)" } ?? r.title
            replaceDownloadWithUndo(r, by: wasThere ? nil : new, title: "Downloading another release",
                                    verbatimMessage: "\(name) · \(DownloadUpgrade.label(release))")
        } catch {
            report(error, title: "Couldn't find another release", context: .addons)
        }
    }

    /// Queues the next `count` episodes after `key` that aren't downloaded or
    /// queued yet. Their lookups run side by side, like Download Season's,
    /// and they join the queue in episode order. Returns how many went in and
    /// what failed (an episode with no release counts there, not as added).
    @discardableResult
    public func downloadNextEpisodes(after key: MediaKey, count: Int = 3) async -> (added: Int, failed: [(MediaKey, Error)]) {
        guard let seriesKey = key.seriesKey, let start = key.episodeNumbers,
              let detail = try? await metadata.detail(for: seriesKey) else { return (0, []) }
        var (s, e) = start
        var wanted: [(key: MediaKey, subtitle: String)] = []
        var checked = 0
        while wanted.count < count, checked < count + 20, let (ns, ne) = SeriesCursor.next(after: s, e, seasons: detail.seasons) {
            (s, e) = (ns, ne)
            checked += 1
            guard let next = seriesKey.episode(season: ns, episode: ne) else { break }
            if downloads.records(for: next).contains(where: { $0.state != .paused && !$0.isFailed }) { continue }
            wanted.append((next, "S\(ns)·E\(ne)"))
        }
        guard !wanted.isEmpty else { return (0, []) }
        let keys = wanted.map(\.key)
        preparingDownloads.formUnion(keys)
        defer { preparingDownloads.subtract(keys) }
        let artwork = await self.title(for: seriesKey).flatMap { imageURL($0.poster, width: 120) }
        let lookups = keys.map { k in
            Task { [weak self] () -> Result<(MediaVariant, PlaybackResource?), Error> in
                guard let self else { return .failure(CancellationError()) }
                do { return .success(try await self.downloadTarget(for: k)) } catch { return .failure(error) }
            }
        }
        var added = 0
        var failed: [(MediaKey, Error)] = []
        for (i, want) in wanted.enumerated() {
            do {
                let (variant, resource) = try await lookups[i].value.get()
                try downloads.enqueue(variant, key: want.key, title: detail.title.name, subtitle: want.subtitle,
                                      artworkURL: artwork, resource: resource)
                added += 1
            } catch DownloadError.alreadyInQueue {
                added += 1
            } catch {
                failed.append((want.key, error))
            }
        }
        if added > 0 { Task { _ = await EpisodeNotifications.requestPermission() } }
        return (added, failed)
    }

    /// "Download Next 3 Episodes" from a menu: says what it did, so the tap
    /// never seems to do nothing (the queue may be on another tab, or the
    /// show may have nothing left).
    func downloadNextEpisodesAnnounced(after key: MediaKey, count: Int = 3, showTitle: String) async {
        showToast(AppToast("Finding the next episodes…", message: showTitle, style: .info, verbatim: .message))
        let (added, failed) = await downloadNextEpisodes(after: key, count: count)
        if let problem = failed.first {
            let reason = UserFacingError.message(for: problem.1, context: .download)
            showToast(AppToast(added == 0 ? "Couldn't download the next episodes" : "Downloading \(added) of \(added + failed.count) episodes",
                               message: "\(showTitle): \(AppToast.translated(reason))", style: added == 0 ? .error : .info, verbatim: .message))
        } else {
            showToast(added == 0
                      ? AppToast("Nothing more to download", message: "\(showTitle): \(AppToast.translated("The following episodes are already downloaded or not out yet."))",
                                 style: .info, verbatim: .message)
                      : AppToast("Downloading \(added) more episode\(added == 1 ? "" : "s")", message: showTitle, style: .success, verbatim: .message))
        }
    }

    public func pauseDownload(_ r: DownloadRecord) { downloads.pause(r.id) }

    /// Resumes a paused download or retries a failed one.
    public func resumeDownload(_ r: DownloadRecord) async { downloads.resume(r.id) }

    public func prioritizeDownload(_ r: DownloadRecord) { downloads.prioritize(r.id) }

    /// The queue screen's drag to reorder.
    func reorderDownloads(_ ids: [String]) { downloads.reorder(ids) }

    /// One index write and one queue pass for the lot, not one per download.
    public func pauseAllDownloads() { downloads.pause(downloads.queue().filter(\.isActive).map(\.id)) }

    public func resumeAllDownloads() {
        downloads.resume(downloads.queue().filter { $0.state == .paused || $0.isFailed }.map(\.id))
    }

    /// Finished downloads you've watched to the end.
    public func watchedDownloads() async -> [DownloadRecord] {
        var watched: [DownloadRecord] = []
        // Watched by this profile, so of its downloads (a download it shares with another stays for that one).
        for r in downloads.all() where r.state == .completed && r.isOwned(by: currentProfileID) {
            guard let key = r.mediaKey, let p = try? await store.progress(for: key), p.isCompleted else { continue }
            watched.append(r)
        }
        return watched
    }

    /// Plays a finished download from the device.
    public func playDownload(_ r: DownloadRecord, in external: ExternalPlayer? = nil) async {
        let key = r.mediaKey ?? MediaKey(rawValue: "url:\(r.id)")
        await play(NowPlayingItem(key: key, title: r.title, subtitle: r.subtitle, artworkURL: r.artworkURL),
                   variant: DownloadsSource(manager: downloads).variant(r), in: external)
    }

    /// The apps a finished download's Open In… offers: the installed ones.
    public var externalPlayersForDownloads: [ExternalPlayer] { ExternalPlayer.installed }

    // After watching: Smart Downloads (SmartDownloads.swift).

    /// A torrent download is queued or running (iOS, where they need the app running).
    public var torrentDownloadsActive: Bool {
        #if os(iOS) || os(tvOS)
        _ = downloadsRevision
        return downloads.hasActiveTorrents
        #else
        return false
        #endif
    }

    /// Torrent downloads only run while Bluebox is open (iOS, with Keep
    /// Downloading in the Background off).
    public var torrentDownloadsNeedApp: Bool {
        torrentDownloadsActive && !downloadSettings.keepDownloadingInBackground
    }

    /// Streaming and downloading the same release share one torrent in the
    /// engine (each asks for its own file), so downloads no longer step aside
    /// while a stream plays. Set to true to hold them anyway.
    static let holdDownloadsWhileStreaming = false

    /// Before streaming, downloads of the same release (or, for "best
    /// release", of the same title) can step aside; they continue when the
    /// player closes. Off: see `holdDownloadsWhileStreaming`.
    func holdTorrentDownloads(before variant: MediaVariant, key: MediaKey) async {
        guard Self.holdDownloadsWhileStreaming, variant.sourceID == addons.id else { return }
        let tokens: [String]
        if let hash = DownloadRecord.infoHash(fromVariantID: variant.id) {
            tokens = [hash]
        } else {
            tokens = downloads.records(for: key).filter { $0.isTorrent && $0.state != .completed }.map(\.id)
        }
        for token in tokens where !streamHolds.contains(token) {
            streamHolds.append(token)
            await downloads.hold(token, reason: Self.streamHoldReason)
        }
    }

    /// Once the stream's release is known, hold downloads of exactly it and let others go.
    func holdTorrentDownloads(streaming variant: MediaVariant) async {
        guard Self.holdDownloadsWhileStreaming else { return }
        let keep = DownloadRecord.infoHash(fromVariantID: variant.id).map { [$0] } ?? []
        for token in streamHolds where !keep.contains(token) { downloads.releaseHold(token) }
        streamHolds = keep
        for token in keep { await downloads.hold(token, reason: Self.streamHoldReason) }
    }

    func releaseTorrentDownloadHolds() {
        let tokens = streamHolds
        streamHolds = []
        tokens.forEach { downloads.releaseHold($0) }
    }
}

/// What changed between two looks at the downloads that's worth saying.
enum DownloadNews: Equatable {
    case finished
    case failed(String)

    /// Finishes and failures of downloads that were queued or running (or
    /// new: one can fail before the first look, say for space). `before` is
    /// the last look's states, or the index's at launch.
    static func changes(from before: [String: DownloadRecord.State], to now: [DownloadRecord]) -> [(DownloadRecord, DownloadNews)] {
        now.sorted { $0.sortOrder < $1.sortOrder }.compactMap { r in
            let old = before[r.id]
            guard old != r.state else { return nil }
            let wasWorking = old == nil || old == .queued || old == .downloading
            switch r.state {
            case .completed where old == .queued || old == .downloading: return (r, .finished)
            case .failed(let message) where wasWorking: return (r, .failed(message))
            default: return nil
            }
        }
    }

    /// The add-ons' releases minus the one a download already tried: the
    /// same release, or the same torrent under another file or debrid link.
    static func otherReleases(_ ranked: [AddonRelease], than r: DownloadRecord) -> [AddonRelease] {
        let hash = r.infoHash
            ?? URL(string: r.origin.id)?.pathComponents.first { $0.count == 40 && $0.allSatisfy(\.isHexDigit) }?.lowercased()
        return ranked.filter { c in c.id != r.origin.id && (hash == nil || c.contentHash != hash) }
    }
}

/// A change count per title or episode, for the views that show one key's
/// download (episode rows, the title page's Download button). Each reads
/// only its own key's count (`AppModel.download(for:)`), so one download's
/// progress redraws the rows showing it rather than every row on screen.
/// AppModel feeds it every change the download manager reports.
@MainActor
final class DownloadKeyRevisions {
    /// What a download looked like last time: the record, and why it waits
    /// (rows say "waiting for Wi‑Fi", which isn't in the record).
    private struct Seen: Equatable {
        var record: DownloadRecord
        var wait: DownloadWait?
    }

    private var counters: [MediaKey: DownloadKeyCounter] = [:]
    private var seen: [String: Seen] = [:]

    /// Makes the calling view's body depend on `key`'s downloads.
    func observe(_ key: MediaKey) {
        if let counter = counters[key] { _ = counter.value; return }
        let counter = DownloadKeyCounter()
        counters[key] = counter
        _ = counter.value
    }

    /// Bumps the keys whose downloads came, went or changed (progress
    /// included). Returns true when a download came, went, changed state or
    /// changed hands (its profiles), and false for a progress tick.
    func update(_ records: [DownloadRecord], wait: (String) -> DownloadWait?) -> Bool {
        var now: [String: Seen] = [:]
        now.reserveCapacity(records.count)
        var changedKeys: Set<MediaKey> = []
        var statesChanged = records.count != seen.count
        for r in records {
            let current = Seen(record: r, wait: r.isActive ? wait(r.id) : nil)
            now[r.id] = current
            guard let old = seen[r.id] else {
                statesChanged = true
                if let key = r.mediaKey { changedKeys.insert(key) }
                continue
            }
            if old.record.state != r.state || old.record.failedForSpace != r.failedForSpace || old.record.owners != r.owners {
                statesChanged = true
            }
            if old != current, let key = r.mediaKey { changedKeys.insert(key) }
        }
        for (id, old) in seen where now[id] == nil {
            statesChanged = true
            if let key = old.record.mediaKey { changedKeys.insert(key) }
        }
        seen = now
        for key in changedKeys { counters[key]?.value += 1 }
        return statesChanged
    }
}

/// One key's count in `DownloadKeyRevisions`.
@MainActor @Observable
final class DownloadKeyCounter {
    var value = 0
}
