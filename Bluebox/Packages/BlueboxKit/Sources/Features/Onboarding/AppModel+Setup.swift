import Domain
import Foundation

extension AppModel {
    /// Whether the welcome flow opens at launch: a fresh install, outside UI
    /// tests unless `-welcome` asks for it. A device that's already in use
    /// is marked done here, so it's never asked again.
    func shouldShowWelcome() async -> Bool {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-welcome") { return true }
        guard !args.contains("-ui-testing") else { return false }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: SetupFlow.doneKey) else { return false }
        let recent = (try? await store.recent(limit: 1)) ?? []
        // Counted, not decoded: only whether there's anything matters.
        let hasList = (try? await store.hasWatchlist()) ?? false
        let hasLibrary = !recent.isEmpty || hasList
        let fresh = SetupFlow.isFreshInstall(defaults: defaults, profiles: profiles.filter { !$0.isRemoved }.count,
                                             hasLibrary: hasLibrary)
        if !fresh {
            defaults.set(true, forKey: SetupFlow.doneKey)
            // Closed the old welcome card: Finish Setup waits in the profile menu instead.
            if defaults.bool(forKey: SetupFlow.legacyCardKey) { defaults.set(true, forKey: SetupFlow.cardClosedKey) }
        }
        return fresh
    }

    /// Finish Setting Up, as things stand.
    func setupChecklist() async -> SetupChecklist {
        let servers = await mediaServers()
        let streams = !debridKey.isEmpty || !servers.isEmpty
        return SetupChecklist.make(profile: currentProfile, tastePicks: TastePicks.load(currentProfileID).count,
                                   hasRatings: !trakt.allRatings().isEmpty, liveCatalog: catalogMode == .live,
                                   streams: streams, synced: account.isSignedIn || trakt.isConnected)
    }

    /// Changes whenever something the checklist reads might have, so its
    /// `.task(id:)` works it out again. Ratings have their own revision, and
    /// the taste step refreshes the list as it closes, so a library change
    /// (every watch, download or sync) doesn't. Once it's all done and its
    /// card closed it stops looking, until the profile changes.
    var setupFingerprint: String {
        let defaults = UserDefaults.standard
        if SetupStatus.shared.checklist?.isComplete == true, defaults.bool(forKey: SetupFlow.cardClosedKey) {
            return "complete|\(currentProfileID)"
        }
        return "\(currentProfileID)|\(currentProfile.name)|\(currentProfile.symbol)|\(catalogMode == .live)|\(debridKey.isEmpty)"
            + "|\(sourcesRevision)|\(account.isSignedIn)|\(trakt.isConnected)|\(trakt.ratingsRevision)"
            + "|\(TastePicks.load(currentProfileID).count)"
    }

    /// The taste step's picks: kept for the profile, and Home rebuilds with them.
    func saveTastePicks(_ keys: [MediaKey]) {
        TastePicks.save(keys, for: currentProfileID)
        libraryRevision += 1
    }
}
