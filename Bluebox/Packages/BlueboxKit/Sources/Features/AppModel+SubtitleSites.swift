import Addons
import Domain
import Foundation
import MediaSources
import Metadata
import Persistence
import Subtitles

// Each enabled site and approved subtitle add-on can answer independently.
// Automatic searches still need a final ranking across providers.
extension AppModel {
    /// Sites switched on in Settings.
    var enabledSubtitleSites: [SubtitleSite] {
        SubtitleSite.allCases.filter { $0 != .addon && !settings.subtitleSitesOff.contains($0.rawValue) }
    }

    func setSubtitleSite(_ site: SubtitleSite, enabled: Bool) {
        var off = Set(settings.subtitleSitesOff)
        if enabled { off.remove(site.rawValue) } else { off.insert(site.rawValue) }
        settings.subtitleSitesOff = SubtitleSite.allCases.map(\.rawValue).filter(off.contains)
    }

    /// True when a site is on and can be asked (OpenSubtitles and Subdl need keys).
    func canAsk(_ site: SubtitleSite) -> Bool {
        guard site == .addon || enabledSubtitleSites.contains(site) else { return false }
        switch site {
        case .openSubtitles: return hasOpenSubtitlesKey
        case .subdl: return hasSubdlKey
        case .podnapisi: return true
        case .addon: return subtitleAddons.contains(where: allowsSubtitleRequests)
        case .jellyfin: return sourceConfigurations.contains { ($0.kind == .jellyfin || $0.kind == .emby) && $0.isEnabled }
        }
    }

    func canSearchSubtitlesOnline(for key: MediaKey?) -> Bool {
        guard let key else { return false }
        return !subtitleProviders(for: key).isEmpty
    }

    func subtitleProviders(for key: MediaKey) -> [SubtitleProvider] {
        var providers = enabledSubtitleSites.filter(canAsk).map(SubtitleProvider.init(site:))
        let type = key.episodeNumbers == nil ? "movie" : "series"
        for addon in subtitleAddons where addon.subtitleTypes?.contains(type) == true && allowsSubtitleRequests(addon) {
            providers.append(SubtitleProvider(id: addon.id, name: addon.name, site: .addon))
        }
        return providers
    }

    /// Automatic and offline searches still wait for the final ranking.
    func searchAllSubtitles(for key: MediaKey, release: String?, title: String?, preferred: String? = nil) async -> (results: [OnlineSubtitle], failures: [String]) {
        var languages = subtitleSearchLanguages
        if let preferred {
            languages.removeAll { Self.sameLanguage($0, preferred) }
            languages.insert(preferred, at: 0)
        }
        var lists: [[OnlineSubtitle]] = [], failures: [String] = []
        await searchSubtitles(for: key, title: title, languages: languages, providers: subtitleProviders(for: key)) { reply in
            lists.append(reply.results)
            if reply.failure != nil { failures.append(reply.provider.name) }
        }
        return (SubtitleSearchMerge.merge(lists, release: release, languages: languages), failures.sorted())
    }

    /// Deliver one site's results at a time. An IMDb lookup shouldn't hold
    /// up providers that can already search by the title's own key.
    func searchSubtitles(for key: MediaKey, title: String?, languages: [String], providers: [SubtitleProvider],
                         correctedTitle: String? = nil, receive: @MainActor (SubtitleReply) -> Void) async {
        let profileID = currentProfileID
        let allowed = subtitleProviders(for: key)
        let episode = key.episodeNumbers
        let parent = key.seriesKey ?? key
        let needsDetail = providers.contains {
            ($0.site == .podnapisi && correctedTitle == nil) || (parent.imdbID == nil && [.addon, .subdl].contains($0.site))
        }
        let details = Task { needsDetail ? try? await self.metadata.detail(for: parent) : nil }
        defer { details.cancel() }
        let open = subtitleSearch, subdl = self.subdl, http = self.http, client = addonCatalogClient
        let timeout = TimeInterval(max(5, addonSettings.addonTimeoutSeconds))
        let op = DiagnosticTrail.operation()
        DiagnosticTrail.shared.record(.subtitles, .search, .started, operation: op, count: providers.count)
        await withTaskGroup(of: SubtitleReply.self) { group in
            for provider in providers where allowed.contains(provider) {
                let base = addonSettings.customLinks[provider.id].flatMap(URL.init(string:))
                group.addTask {
                    let started = ContinuousClock.now
                    let site = DiagnosticTrail.Site(rawValue: provider.site.rawValue)
                    do {
                        let files: [OnlineSubtitle]
                        switch provider.site {
                        case .openSubtitles:
                            guard let open else { throw SubtitleSearchError.missingKey }
                            files = try await open.search(key, languages: languages).map(OnlineSubtitle.init)
                        case .podnapisi:
                            let detail = correctedTitle == nil ? await details.value : nil
                            guard let name = correctedTitle ?? detail?.title.name ?? title else { throw SubtitleLookupError.missingTitle }
                            files = try await PodnapisiService(http: http).search(title: name, year: episode == nil ? detail?.title.year : nil,
                                                                                episode: episode, languages: languages)
                        case .jellyfin:
                            let sources = await self.jellyfinSubtitleSources()
                            guard !sources.isEmpty else { throw SubtitleSearchError.offline }
                            var gathered: [OnlineSubtitle] = [], answered = false
                            for source in sources {
                                if let subtitles = try? await Self.jellyfinSubtitles(source, key: key) {
                                    answered = true
                                    gathered += subtitles
                                }
                            }
                            guard answered else { throw SubtitleSearchError.offline }
                            files = gathered
                        case .subdl, .addon:
                            let detail = parent.imdbID == nil ? await details.value : nil
                            guard let imdb = parent.imdbID ?? detail?.imdbID else { throw SubtitleLookupError.missingTitle }
                            try Task.checkCancellation()
                            if provider.site == .subdl {
                                guard let subdl else { throw SubtitleSearchError.missingKey }
                                files = try await subdl.search(imdbID: imdb, episode: episode, languages: languages)
                            } else {
                                guard let base, await self.currentProfileID == profileID,
                                      await self.subtitleProviders(for: key).contains(provider),
                                      await self.addonSettings.customLinks[provider.id] == base.absoluteString else {
                                    throw CancellationError()
                                }
                                let request = StreamRequest(imdbID: imdb, season: episode?.season, episode: episode?.episode)
                                let found = try await client.subtitles(base: base, request: request, timeout: timeout)
                                let origin = AddonURL.origin(base.absoluteString)
                                files = found.map { provider.file($0, episode: episode, profile: profileID, origin: origin) }
                            }
                        }
                        DiagnosticTrail.shared.record(.subtitles, .search, files.isEmpty ? .empty : .ok, operation: op,
                                                      since: started, count: files.count, site: site)
                        return SubtitleReply(provider: provider, results: files)
                    } catch {
                        DiagnosticTrail.shared.record(.subtitles, .search, SubtitleLookupError.diagnosis(error),
                                                      operation: op, since: started, site: site)
                        return SubtitleReply(provider: provider, failure: SubtitleLookupError(error))
                    }
                }
            }
            for await reply in group {
                guard !Task.isCancelled, currentProfileID == profileID else { group.cancelAll(); break }
                if !reply.results.allSatisfy({ canUseSubtitle($0) }) {
                    receive(SubtitleReply(provider: reply.provider, failure: .unavailable))
                    continue
                }
                receive(reply)
            }
        }
    }

    private func jellyfinSubtitleSources() async -> [JellyfinSource] {
        var out: [JellyfinSource] = []
        for source in await registry.all() {
            if let jf = source as? JellyfinSource, await registry.isEnabled(jf.id) { out.append(jf) }
        }
        return out
    }

    /// The server's text subtitles for this title, as files to fetch.
    nonisolated static func jellyfinSubtitles(_ source: JellyfinSource, key: MediaKey) async throws -> [OnlineSubtitle] {
        let variants = try await source.variants(for: key)
        var out: [OnlineSubtitle] = [], resolved = false
        for variant in variants.prefix(2) {
            guard let resource = try? await source.resolve(variant) else { continue }
            resolved = true
            for sub in resource.externalSubtitles {
                out.append(OnlineSubtitle(site: .jellyfin, source: .url(sub.url, headers: resource.httpHeaders),
                                          language: sub.languageCode, release: sub.label, format: sub.format.isEmpty ? "srt" : sub.format))
            }
        }
        guard resolved || variants.isEmpty else { throw SubtitleSearchError.offline }
        return out
    }

    /// A result's download host can be a CDN. Check the add-on that supplied
    /// it against the profile's current approval, not the file's host.
    func canUseSubtitle(_ result: OnlineSubtitle) -> Bool {
        guard result.site == .addon else { return canAsk(result.site) }
        guard let scope = result.addonScope, scope.profile == currentProfileID, !scope.origin.isEmpty,
              let addon = subtitleAddons.first(where: { $0.id == scope.installation }),
              let link = addonSettings.customLinks[addon.id], AddonURL.origin(link) == scope.origin,
              addon.subtitleTypes?.contains(result.episode == nil ? "movie" : "series") == true else { return false }
        return allowsSubtitleRequests(addon)
    }

    /// Downloads a found subtitle (the right file out of a ZIP) to the caches folder; returns its file URL.
    /// Reuses an existing cached file for the same result to skip re-downloading and save API quota.
    func downloadSubtitle(_ result: OnlineSubtitle) async throws -> URL {
        let started = ContinuousClock.now
        let site = DiagnosticTrail.Site(rawValue: result.site.rawValue)
        do {
            let url = try await cachedOrDownloadedSubtitle(result)
            DiagnosticTrail.shared.record(.subtitles, .download, .ok, since: started, site: site)
            return url
        } catch {
            DiagnosticTrail.shared.record(.subtitles, .download, SubtitleLookupError.diagnosis(error), since: started, site: site)
            throw error
        }
    }

    private func cachedOrDownloadedSubtitle(_ result: OnlineSubtitle) async throws -> URL {
        guard canUseSubtitle(result) else { throw SubtitleLookupError.unavailable }
        let profile = currentProfileID
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Subtitles", directoryHint: .isDirectory)
        let preferredFormat = SubtitleFileName.extensions.contains(result.format) ? result.format : "srt"
        let cached = ([preferredFormat] + SubtitleFileName.extensions.sorted().filter { $0 != preferredFormat }).map {
            dir.appending(path: Self.subtitleFileName(result, format: $0))
        }
        if let cachedURL = await SubtitlePayload.validCache(in: cached) {
            try Task.checkCancellation()
            guard currentProfileID == profile, canUseSubtitle(result) else { throw SubtitleLookupError.unavailable }
            return cachedURL
        }
        try Task.checkCancellation()
        guard currentProfileID == profile, canUseSubtitle(result) else { throw SubtitleLookupError.unavailable }
        let data: Data, hint: String
        switch result.source {
        case .openSubtitles(let r):
            guard let subtitleSearch else { throw SubtitleSearchError.missingKey }
            data = try await subtitleSearch.download(r); hint = "srt"
        case .url(let url, let headers):
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let (body, response): (Data, HTTPURLResponse)
            do { (body, response) = try await http.send(req) } catch { throw SubtitleSearchError.offline }
            guard (200..<300).contains(response.statusCode), body.count < 20_000_000 else { throw SubtitleSearchError.server(response.statusCode) }
            guard let file = OnlineSubtitleFile.extract(body, episode: result.episode) else { throw SubtitleSearchError.decoding }
            data = file.data
            hint = file.data == body ? preferredFormat :
                (SubtitleFileName.extensions.contains(file.format) ? file.format : preferredFormat)
        }
        let format = try await SubtitlePayload.verifiedFormat(data, hint: hint)
        try Task.checkCancellation()
        guard currentProfileID == profile, canUseSubtitle(result) else { throw SubtitleLookupError.unavailable }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: Self.subtitleFileName(result, format: format))
        try data.write(to: url, options: .atomic)
        return url
    }

    /// "Movie.2019.WEB-opensubtitles123456.en.srt": the release, the site and a
    /// tag from the result's ID, the same on every launch (Swift's `hashValue`
    /// isn't), so the same subtitle lands in the same file.
    nonisolated static func subtitleFileName(_ result: OnlineSubtitle, format: String) -> String {
        let safe = result.release.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? String($0) : "_" }.joined().prefix(80)
        var hash = HomeHistory.FNV()
        hash.add(result.id)
        if let scope = result.addonScope {
            hash.add(scope.installation)
            hash.add(scope.origin)
            hash.add(scope.profile)
        }
        let tag = String(hash.value % 1_000_000)
        let language = (result.language ?? "und").filter { $0.isLetter || $0 == "-" }.prefix(16)
        return "\(safe)-\(result.site.rawValue)\(tag).\(language).\(format)"
    }

    // MARK: Subdl key

    /// Checks a Subdl key with a search, then stores it in the Keychain.
    public func saveSubdlKey(_ raw: String) async throws {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw SubtitleSearchError.missingKey }
        let service = SubdlService(apiKey: key, http: http)
        _ = try await service.search(imdbID: "tt0133093", episode: nil, languages: ["en"])
        try secrets.write(key, for: SecretAccount.subdl)
        subdl = service
        hasSubdlKey = true
    }

    public func removeSubdlKey() {
        try? secrets.write(nil, for: SecretAccount.subdl)
        subdl = nil
        hasSubdlKey = false
    }
}
