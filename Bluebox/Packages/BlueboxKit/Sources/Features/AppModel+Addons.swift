//
//  AppModel+Addons.swift
//  Bluebox
//
//  Written for Bluebox from public documentation (the Stremio add-on SDK's
//  protocol docs). Your add-on list (add by link, presets, order, on and
//  off), their health, and what ranking needs from the rest of the app: the
//  device's decoders and screen, the audio language, and runtimes.
//

import Addons
import AVFoundation
import Domain
import Foundation
import Observation
import Persistence
import Playback

extension AppModel {
    /// Gives the add-on source what ranking needs, and keeps it current.
    /// Called once at start.
    func configureAddonRanking() async {
        airPlayRoute.onChange = { [weak self] _ in Task { await self?.updateRankingDevice() } }
        airPlayRoute.start()
        await updateRankingDevice()
        await addons.setAudioLanguage(settings.preferredAudioLanguage)
        await addons.setRuntimeProvider { [weak self] key in
            await self?.addonRuntimeMinutes(key)
        }
        observeAudioLanguageForRanking()
        // HDR eligibility changes with the screen (a Mac's external display, Low Power Mode).
        NotificationCenter.default.addObserver(forName: AVPlayer.eligibleForHDRPlaybackDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.updateRankingDevice() }
        }
    }

    /// What ranking knows of this device, AirPlay included: while a route is
    /// active, MP4 releases (which AVPlayer can send there) come first.
    func updateRankingDevice() async {
        await addons.setDevice(DeviceProfile.current(airPlaying: airPlayRoute.isActive || airPlayingVideo))
    }

    /// The player says whether AVPlayer is showing the video over AirPlay.
    func noteAirPlayingVideo(_ active: Bool) {
        guard active != airPlayingVideo else { return }
        airPlayingVideo = active
        Task { await updateRankingDevice() }
    }

    private func observeAudioLanguageForRanking() {
        withObservationTracking {
            _ = settings.preferredAudioLanguage
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                await self.addons.setAudioLanguage(self.settings.preferredAudioLanguage)
                self.observeAudioLanguageForRanking()
            }
        }
    }

    private func addonRuntimeMinutes(_ key: MediaKey) async -> Int? {
        // An episode's season is asked for alongside the show, not after it:
        // ranking waits on this when Play is tapped.
        async let season = Self.runtimeSeason(of: key, from: metadata)
        guard let detail = try? await metadata.detail(for: key.seriesKey ?? key) else { return nil }
        if let numbers = key.episodeNumbers, let season = await season,
           let episode = season.episodes.first(where: { $0.number == numbers.episode }), let minutes = episode.runtimeMinutes {
            return minutes
        }
        return detail.runtimeMinutes
    }

    /// The season an episode key is in (nil for a film or a failed lookup).
    private nonisolated static func runtimeSeason(of key: MediaKey, from metadata: any MetadataProvider) async -> Season? {
        guard let numbers = key.episodeNumbers else { return nil }
        return try? await metadata.season(numbers.season, of: key.seriesKey ?? key)
    }

    // MARK: Your add-ons

    /// The saved add-on settings with each add-on link read from the Keychain.
    /// Settings from before links moved there (1.0.14 and earlier) are fixed
    /// up on the way: each link goes to the Keychain and preferences keep
    /// only its origin (security review BB-06).
    static func loadAddonSettings(prefs: PreferencesStore, secrets: any SecretStore) -> AddonSettings {
        let saved = prefs.value(AddonSettings.self, for: PreferenceKey.addons) ?? AddonSettings()
        var (settings, moved) = saved.movingLinksOut()
        // Executable plugins and their approval never travel with synced add-ons.
        settings.nuvioRepositories = prefs.value([NuvioPluginRepository].self, for: "bluebox.localPlugins") ?? []
        for (id, link) in moved { try? secrets.write(link, for: SecretAccount.addonLink(id)) }
        if !moved.isEmpty { prefs.set(settings, for: PreferenceKey.addons) }
        for addon in settings.addons {
            guard case .custom = addon.kind,
                  let link = (try? secrets.read(SecretAccount.addonLink(addon.id))).flatMap({ $0 }), !link.isEmpty else { continue }
            settings.customLinks[addon.id] = link
        }
        return settings
    }

    /// Checks the add-on behind a pasted link (`stremio://…` or `https://…/manifest.json`)
    /// and adds it to the end of the list. Throws `AddonError` with a message to show.
    @discardableResult
    public func addAddon(link: String) async throws -> InstalledAddon {
        let (base, manifest) = try await addons.inspectAddon(link: link)
        let duplicate = addonSettings.addons.first { addonSettings.customLinks[$0.id] == base.absoluteString }
        if let duplicate { throw AddonError.alreadyInstalled(duplicate.name) }
        let addon = InstalledAddon.custom(base: base, manifest: manifest)
        try? secrets.write(base.absoluteString, for: SecretAccount.addonLink(addon.id))
        var settings = addonSettings
        settings.addons.append(addon.forProfileAdding(self))
        settings.customLinks[addon.id] = base.absoluteString
        // Its catalogs, for Home: shown while Home has fewer than six.
        settings.updateCatalogs(of: addon.id, from: manifest)
        setAddonSettings(settings)
        return settings.addons.last ?? addon
    }

    /// Installs an already-validated add-on (e.g. from Stremio account import) for the current profile.
    @discardableResult
    public func installImportedAddon(base: URL, manifest: AddonManifest) -> InstalledAddon {
        if let existing = addonSettings.addons.first(where: { addonSettings.customLinks[$0.id]?.lowercased() == base.absoluteString.lowercased() }) {
            return existing
        }
        let addon = InstalledAddon.custom(base: base, manifest: manifest)
        try? secrets.write(base.absoluteString, for: SecretAccount.addonLink(addon.id))
        var settings = addonSettings
        settings.addons.append(addon.forProfileAdding(self))
        settings.customLinks[addon.id] = base.absoluteString
        settings.updateCatalogs(of: addon.id, from: manifest)
        setAddonSettings(settings)
        return settings.addons.last ?? addon
    }

    /// Adds either a Stremio add-on or a Nuvio plugin repository from a pasted URL.
    /// Returns the display name of what was added.
    public func addAddonOrNuvioPlugin(link: String) async throws -> String {
        do {
            let addon = try await addAddon(link: link)
            return addon.name
        } catch let error as AddonError where error == .invalidManifest || {
            if case .noStreams = error { return true }
            return false
        }() {
            // Not a Stremio manifest: try parsing as a Nuvio plugin repository.
            let repo = try await addNuvioRepository(link: link)
            return "\(repo.name) (\(repo.scrapers.count) plugins)"
        }
    }

    /// Fetches and installs a Nuvio plugin repository (`manifest.json` indexing JS scrapers).
    @discardableResult
    public func addNuvioRepository(link: String) async throws -> NuvioPluginRepository {
        let (url, manifest) = try await addons.inspectNuvioRepository(link: link)
        if let dup = addonSettings.nuvioRepositories.first(where: { $0.manifestURL == url.absoluteString }) {
            throw AddonError.alreadyInstalled(dup.name)
        }
        let trimmedName = manifest.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let repoName = trimmedName.flatMap { $0.isEmpty ? nil : $0 }
            ?? AddonURL.displayHost(url.absoluteString)
        let profileID = currentProfile.id
        let repo = NuvioPluginRepository(
            name: repoName,
            version: manifest.version,
            manifestURL: url.absoluteString,
            isEnabled: false,
            scrapers: manifest.scrapers,
            profiles: profiles.filter { !$0.isRemoved }.count > 1 ? [profileID] : nil
        )
        var settings = addonSettings
        settings.nuvioRepositories.append(repo)
        setAddonSettings(settings)
        return repo
    }

    public func setNuvioRepository(_ id: String, enabled: Bool) {
        var settings = addonSettings
        guard let i = settings.nuvioRepositories.firstIndex(where: { $0.id == id }) else { return }
        settings.nuvioRepositories[i].isEnabled = enabled
        setAddonSettings(settings)
    }

    public func setNuvioScraper(_ scraperID: String, in repoID: String, enabled: Bool) {
        var settings = addonSettings
        guard let r = settings.nuvioRepositories.firstIndex(where: { $0.id == repoID }),
              let s = settings.nuvioRepositories[r].scrapers.firstIndex(where: { $0.id == scraperID }) else { return }
        settings.nuvioRepositories[r].scrapers[s].enabled = enabled
        setAddonSettings(settings)
    }

    public func removeNuvioRepository(_ id: String) {
        var settings = addonSettings
        settings.nuvioRepositories.removeAll { $0.id == id }
        setAddonSettings(settings)
    }

    /// Gives an add-on added by link its link again, on a device that has the
    /// add-on but not the link (Sync API Keys off). The link must be for the
    /// same host. Throws `AddonError` with a message to show.
    public func setAddonLink(_ id: String, link: String) async throws {
        guard let addon = addonSettings.addons.first(where: { $0.id == id }), case .custom(let origin) = addon.kind else { return }
        let (base, manifest) = try await addons.inspectAddon(link: link)
        guard AddonURL.origin(base.absoluteString) == origin else { throw AddonError.wrongAddonHost(AddonURL.displayHost(origin)) }
        try? secrets.write(base.absoluteString, for: SecretAccount.addonLink(id))
        var settings = addonSettings
        settings.customLinks[id] = base.absoluteString
        settings.updateCatalogs(of: id, from: manifest)
        setAddonSettings(settings)
    }

    public func addPreset(_ preset: AddonPreset) {
        var settings = addonSettings
        let isNew = !settings.addons.contains { $0.preset == preset }
        settings.addPreset(preset)
        if isNew, let i = settings.addons.firstIndex(where: { $0.preset == preset }) {
            settings.addons[i] = settings.addons[i].forProfileAdding(self)
        }
        setAddonSettings(settings)
    }

    public func removeAddon(_ id: String) {
        var settings = addonSettings
        settings.addons.removeAll { $0.id == id }
        if settings.customLinks.removeValue(forKey: id) != nil { try? secrets.write(nil, for: SecretAccount.addonLink(id)) }
        setAddonSettings(settings)
        Task { await addons.resetHealth(id) }
    }

    /// The profiles on this device, for an add-on's "Used by" row.
    var addonProfileScopes: [AddonProfileScope] {
        profiles.filter { !$0.isRemoved }.map { AddonProfileScope(id: $0.id, isKids: $0.isKids) }
    }

    /// Settings › Add-ons › "Used by": an add-on on or off for one profile
    /// (DECISIONS.md, add-ons per profile, question 7 A).
    public func setAddon(_ id: String, usedBy profileID: String, _ used: Bool) {
        var settings = addonSettings
        guard let i = settings.addons.firstIndex(where: { $0.id == id }),
              let profile = addonProfileScopes.first(where: { $0.id == profileID }) else { return }
        settings.addons[i].setUsed(used, by: profile, all: addonProfileScopes)
        setAddonSettings(settings)
    }

    public func setAddon(_ id: String, enabled: Bool) {
        var settings = addonSettings
        guard let i = settings.addons.firstIndex(where: { $0.id == id }) else { return }
        settings.addons[i].isEnabled = enabled
        setAddonSettings(settings)
    }

    public func moveAddons(from offsets: IndexSet, to destination: Int) {
        var settings = addonSettings
        settings.addons.move(fromOffsets: offsets, toOffset: destination)
        setAddonSettings(settings)
    }

    /// How each add-on has answered since launch, by `InstalledAddon.id`.
    public func addonHealth() async -> [String: AddonHealth] {
        await addons.addonHealth()
    }

    /// Ends a skip so the add-on is asked again on the next search.
    public func retryAddon(_ id: String) async {
        await addons.resetHealth(id)
    }

    /// The release group and resolution last played for this show, for the picker's "Same group" badge.
    public func showChoice(for key: MediaKey) async -> ShowChoice? {
        await addons.showChoice(for: key)
    }

    public func forgetShowChoices() {
        let addons = addons
        Task { await addons.forgetShowChoices() }
    }
}

extension InstalledAddon {
    /// A new add-on is on for the profile that added it (DECISIONS.md, add-ons
    /// per profile, question 7 A). With one profile on the device it follows
    /// the default instead, so profiles made later (but not Kids ones) have it too.
    @MainActor func forProfileAdding(_ app: AppModel) -> InstalledAddon {
        guard app.addonProfileScopes.count > 1 else { return self }
        var copy = self
        copy.profiles = [app.currentProfileID]
        return copy
    }
}
