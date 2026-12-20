import Addons
import Domain
import Foundation
import Testing

/// Mock transport for deterministic Stremio account and directory tests.
private final class MockStremioTransport: AddonTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: (status: Int, body: Data)] = [:]
    private var recordedRequests: [URLRequest] = []
    private var forcedError: Error?

    func on(pathContaining fragment: String, status: Int = 200, json: String) {
        lock.withLock {
            handlers[fragment] = (status, Data(json.utf8))
        }
    }

    func fail(with error: Error) {
        lock.withLock { forcedError = error }
    }

    var requests: [URLRequest] {
        lock.withLock { recordedRequests }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (error, match) = lock.withLock { () -> (Error?, (Int, Data)?) in
            recordedRequests.append(request)
            if let forcedError { return (forcedError, nil) }
            let urlString = request.url?.absoluteString ?? ""
            let hit = handlers.first { urlString.contains($0.key) }?.value
            return (nil, hit)
        }
        if let error { throw error }
        let url = request.url ?? URL(string: "https://api.strem.io")!
        let status = match?.0 ?? 404
        let body = match?.1 ?? Data()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}

@Suite struct StremioImportAndDirectoryTests {

    // MARK: - Stremio Account Client (Login, addonCollectionGet, datastoreGet)

    @Test func loginReturnsAuthKeyAndHandlesError() async throws {
        let transport = MockStremioTransport()
        transport.on(
            pathContaining: "/api/login",
            json: #"{"result":{"authKey":"stremio-auth-token-123","user":{"email":"viewer@example.com"}}}"#
        )
        let client = StremioAccountClient(transport: transport)
        let session = try await client.login(email: "viewer@example.com", password: "secret-password")
        #expect(session.authKey == "stremio-auth-token-123")
        #expect(session.email == "viewer@example.com")

        // Verify request payload sent to /api/login
        let body = try #require(transport.requests.first?.httpBody)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["email"] as? String == "viewer@example.com")
        #expect(sent["type"] as? String == "Login")

        // Pasted authKey works without calling /api/login
        let pasted = try StremioAccountClient.session(fromAuthKey: "  pasted-key-999  ")
        #expect(pasted.authKey == "pasted-key-999")
        #expect(pasted.email == nil)
        #expect(throws: StremioAccountError.emptyAuthKey) {
            try StremioAccountClient.session(fromAuthKey: "   ")
        }

        // Rejected login returns invalidEmailOrPassword
        let badTransport = MockStremioTransport()
        badTransport.on(
            pathContaining: "/api/login",
            json: #"{"error":{"code":1,"message":"Invalid email or password"}}"#
        )
        let badClient = StremioAccountClient(transport: badTransport)
        await #expect(throws: StremioAccountError.invalidEmailOrPassword) {
            try await badClient.login(email: "viewer@example.com", password: "wrong")
        }
    }

    @Test func fetchAddonCollectionParsesValidAndSkipsMalformedEntries() async throws {
        let transport = MockStremioTransport()
        transport.on(
            pathContaining: "/api/addonCollectionGet",
            json: """
            {
              "result": {
                "addons": [
                  {
                    "transportUrl": "https://v3-cinemeta.strem.io/manifest.json",
                    "flags": { "official": true, "protected": true },
                    "manifest": {
                      "id": "com.linvo.cinemeta",
                      "name": "Cinemeta",
                      "version": "3.0.13",
                      "types": ["movie", "series"],
                      "resources": ["catalog", "meta"]
                    }
                  },
                  {
                    "transportUrl": "https://addon.example.com/cfg123/manifest.json",
                    "manifest": {
                      "id": "com.example.streams",
                      "name": "Example Streams",
                      "version": "1.2.0",
                      "types": ["movie", "series"],
                      "resources": ["stream"]
                    }
                  },
                  {
                    "transportUrl": "",
                    "manifest": { "id": "broken" }
                  },
                  "not-an-object"
                ]
              }
            }
            """
        )

        let client = StremioAccountClient(transport: transport)
        let addons = try await client.fetchAddonCollection(authKey: "key-1")
        #expect(addons.count == 2)
        #expect(addons[0].manifest.id == "com.linvo.cinemeta")
        #expect(addons[1].manifest.name == "Example Streams")
    }

    @Test func fetchLibraryItemsParsesWatchlistAndEpisodeProgress() async throws {
        let transport = MockStremioTransport()
        transport.on(
            pathContaining: "/api/datastoreGet",
            json: """
            {
              "result": [
                {
                  "_id": "tt0111161",
                  "name": "The Shawshank Redemption",
                  "type": "movie",
                  "poster": "https://img.example/shawshank.jpg",
                  "removed": false,
                  "temp": false,
                  "_mtime": "2025-02-01T12:00:00.000Z",
                  "state": {
                    "lastWatched": "2025-02-01T12:00:00.000Z",
                    "timeOffset": 8500000,
                    "duration": 8520000,
                    "timesWatched": 1,
                    "flaggedWatched": 1
                  }
                },
                {
                  "_id": "tt0944947",
                  "name": "Game of Thrones",
                  "type": "series",
                  "removed": false,
                  "temp": true,
                  "state": {
                    "lastWatched": "2025-03-10T20:00:00Z",
                    "timeOffset": 1200000,
                    "duration": 3600000,
                    "timesWatched": 0,
                    "video_id": "tt0944947:1:2"
                  }
                },
                {
                  "missing_id": true
                }
              ]
            }
            """
        )

        let client = StremioAccountClient(transport: transport)
        let items = try await client.fetchLibraryItems(authKey: "key-1")
        #expect(items.count == 2)
        #expect(items[0].id == "tt0111161")
        #expect(items[0].isInWatchlist == true)
        #expect(items[0].state?.timesWatched == 1)
        #expect(items[1].id == "tt0944947")
        #expect(items[1].isInWatchlist == false) // temp == true -> history only
        #expect(items[1].state?.videoID == "tt0944947:1:2")
    }

    // MARK: - Deduplication & Cinemeta Skipping

    @Test func addonPlannerSkipsCinemetaAlreadyInstalledAndBatchDuplicates() {
        var existing = AddonSettings()
        existing.addons = [
            .preset(.torrentio),
            InstalledAddon(id: "custom.1", kind: .custom(base: "https://existing.example.com"), name: "Existing"),
        ]
        existing.customLinks["custom.1"] = "https://existing.example.com/token"

        let cinemeta = StremioRemoteAddon(
            transportUrl: "https://v3-cinemeta.strem.io/manifest.json",
            manifest: AddonManifest(id: "com.linvo.cinemeta", name: "Cinemeta", types: ["movie", "series"], resources: [.init(name: "meta")]),
            flags: .init(official: true, protected: true)
        )
        let alreadyInstalled = StremioRemoteAddon(
            transportUrl: "https://existing.example.com/token/manifest.json",
            manifest: AddonManifest(id: "com.existing", name: "Existing", types: ["movie"], resources: [.init(name: "stream")])
        )
        let barePresetDup = StremioRemoteAddon(
            transportUrl: "https://torrentio.strem.fun/manifest.json",
            manifest: AddonManifest(id: "com.stremio.torrentio.addon", name: "Torrentio", types: ["movie"], resources: [.init(name: "stream")])
        )
        let freshAddon = StremioRemoteAddon(
            transportUrl: "https://mediafusion.elfhosted.com/usercfg/manifest.json",
            manifest: AddonManifest(id: "com.mediafusion", name: "MediaFusion", types: ["movie", "series"], resources: [.init(name: "stream")])
        )
        let batchDup = StremioRemoteAddon(
            transportUrl: "https://mediafusion.elfhosted.com/usercfg/manifest.json",
            manifest: AddonManifest(id: "com.mediafusion.dup", name: "MediaFusion Dup", types: ["movie"], resources: [.init(name: "stream")])
        )

        let planned = StremioImportPlanner.planAddons(
            remote: [cinemeta, alreadyInstalled, barePresetDup, freshAddon, batchDup],
            existing: existing
        )

        #expect(planned.count == 5)
        #expect(planned[0].skipReason == .builtInCinemeta)
        #expect(planned[1].skipReason == .alreadyInstalled)
        #expect(planned[2].skipReason == .alreadyInstalled)
        #expect(planned[3].skipReason == nil)
        #expect(planned[3].isSelectable == true)
        #expect(planned[4].skipReason == .alreadyInstalled)
    }

    // MARK: - Library Merge & Newer Local Progress Preservation

    @Test func libraryMergePreservesNewerLocalProgressAndMergesOlder() {
        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_750_000_000)

        let movieKeptLocal = StremioLibraryItem(
            id: "tt0111161",
            name: "The Shawshank Redemption",
            type: "movie",
            removed: false,
            temp: false,
            state: .init(lastWatched: olderDate, timeOffsetMs: 1_200_000, durationMs: 8_520_000)
        )
        let movieUpdatedFromStremio = StremioLibraryItem(
            id: "tt0068646",
            name: "The Godfather",
            type: "movie",
            removed: false,
            temp: false,
            state: .init(lastWatched: newerDate, timeOffsetMs: 10_000_000, durationMs: 10_500_000, timesWatched: 1)
        )
        let seriesEpisode = StremioLibraryItem(
            id: "tt0944947",
            name: "Game of Thrones",
            type: "series",
            removed: false,
            temp: true,
            state: .init(lastWatched: newerDate, timeOffsetMs: 1_500_000, durationMs: 3_600_000, videoID: "tt0944947:1:2")
        )
        let unsupportedChannel = StremioLibraryItem(
            id: "yt:channel123",
            name: "Some Channel",
            type: "channel"
        )

        // Simulate CatalogKeyBridge resolving tt0111161 -> tmdb:movie:278
        let resolvedShawshank = MediaKey.movie(tmdbID: 278)
        let godfatherKey = MediaKey.movie(imdbID: "tt0068646")
        let gotEpisodeKey = MediaKey.episode(imdbSeriesID: "tt0944947", season: 1, episode: 2)

        let existingLocal: [MediaKey: WatchProgress] = [
            resolvedShawshank: WatchProgress(key: resolvedShawshank, position: 5_000, duration: 8_520, isCompleted: false, updatedAt: newerDate),
            godfatherKey: WatchProgress(key: godfatherKey, position: 600, duration: 10_500, isCompleted: false, updatedAt: olderDate),
        ]

        let plan = StremioImportPlanner.planLibraryMerge(
            items: [movieKeptLocal, movieUpdatedFromStremio, seriesEpisode, unsupportedChannel],
            existingWatchlist: [resolvedShawshank],
            existingProgress: existingLocal,
            keyResolver: { key in
                key == .movie(imdbID: "tt0111161") ? resolvedShawshank : key
            }
        )

        // Shawshank already in watchlist -> only Godfather added to watchlist (GoT is temp == true)
        #expect(plan.watchlistToAdd.map(\.key) == [godfatherKey])
        #expect(plan.alreadyInWatchlistCount == 1)
        #expect(plan.skippedUnsupportedCount == 1)

        // Newer local Shawshank progress preserved; Godfather & GoT S1E2 merged
        #expect(plan.preservedLocalProgressCount == 1)
        #expect(plan.progressToSave.count == 2)
        #expect(plan.progressToSave.contains { $0.key == resolvedShawshank } == false)
        let savedGodfather = plan.progressToSave.first { $0.key == godfatherKey }
        #expect(savedGodfather?.isCompleted == true)
        let savedEpisode = plan.progressToSave.first { $0.key == gotEpisodeKey }
        #expect(savedEpisode?.position == 1_500)
        #expect(savedEpisode?.isCompleted == false)
    }

    // MARK: - Add-on Directory Parsing, Filtering & Configurable Detection

    @Test func directoryParsesArrayAndWrappedPayloadsAndHandlesMalformedManifests() throws {
        let arrayJSON = """
        [
          {
            "transportUrl": "https://streams.example.com/manifest.json",
            "manifest": {
              "id": "com.example.streams",
              "name": "Stream King",
              "version": "1.0.0",
              "description": "Fast movie streams",
              "types": ["movie", "series"],
              "resources": ["stream"],
              "behaviorHints": { "configurable": true, "configurationRequired": true }
            }
          },
          {
            "transportUrl": "https://subs.example.com/manifest.json",
            "manifest": {
              "id": "com.example.subs",
              "name": "Sub World",
              "types": ["movie"],
              "resources": ["subtitles"],
              "behaviorHints": { "configurable": false }
            }
          },
          {
            "transportUrl": "https://v3-cinemeta.strem.io/manifest.json",
            "manifest": {
              "id": "com.linvo.cinemeta",
              "name": "Cinemeta",
              "types": ["movie"],
              "resources": ["meta"]
            }
          },
          {
            "transportUrl": "not a valid url",
            "manifest": { "id": "bad.url", "name": "Bad URL", "resources": ["stream"] }
          },
          {
            "transportUrl": "https://broken.example.com/manifest.json",
            "manifest": "not-an-object"
          }
        ]
        """

        let fromArray = try AddonDirectory.parse(Data(arrayJSON.utf8))
        #expect(fromArray.count == 2) // Cinemeta, bad URL, and malformed manifest skipped

        let streamEntry = try #require(fromArray.first { $0.manifestID == "com.example.streams" })
        #expect(streamEntry.isConfigurable == true)
        #expect(streamEntry.configurationRequired == true)
        #expect(streamEntry.canDirectInstall == false)
        #expect(streamEntry.configureURL?.absoluteString == "https://streams.example.com/configure")
        #expect(streamEntry.categories == [.streams])

        let subEntry = try #require(fromArray.first { $0.manifestID == "com.example.subs" })
        #expect(subEntry.isConfigurable == false)
        #expect(subEntry.configureURL == nil)
        #expect(subEntry.categories == [.subtitles])

        // Also verify wrapped `{ "addons": [...] }` response
        let wrappedJSON = """
        {
          "addons": [
            {
              "transportUrl": "https://catalogs.example.com/manifest.json",
              "manifest": {
                "id": "com.example.catalogs",
                "name": "Curated Lists",
                "types": ["movie", "series"],
                "resources": ["catalog", "meta"],
                "catalogs": [{ "type": "movie", "id": "top", "name": "Top Picks" }]
              }
            }
          ]
        }
        """
        let fromWrapped = try AddonDirectory.parse(Data(wrappedJSON.utf8))
        #expect(fromWrapped.count == 1)
        #expect(fromWrapped[0].categories == [.catalogs, .metadata])
        #expect(fromWrapped[0].canDirectInstall == true)
        #expect(fromWrapped[0].isConfigurable == false)
    }

    @Test func directoryCategoryAndSearchFiltering() {
        let entries = AddonDirectory.curatedFallback
        #expect(!entries.isEmpty)

        let streamsOnly = AddonDirectory.filter(entries, category: .streams, query: "")
        #expect(!streamsOnly.isEmpty)
        #expect(streamsOnly.allSatisfy { $0.categories.contains(.streams) })

        let subtitlesOnly = AddonDirectory.filter(entries, category: .subtitles, query: "")
        #expect(!subtitlesOnly.isEmpty)
        #expect(subtitlesOnly.allSatisfy { $0.categories.contains(.subtitles) })

        let catalogsSearch = AddonDirectory.filter(entries, category: .catalogs, query: "trakt")
        #expect(catalogsSearch.count == 1)
        #expect(catalogsSearch.first?.name == "Trakt TV")
    }

    @Test func directoryFallsBackToCuratedWhenEndpointFails() async {
        let transport = MockStremioTransport()
        transport.fail(with: URLError(.notConnectedToInternet))
        let directory = AddonDirectory(transport: transport)
        let result = await directory.fetchWithFallback()
        #expect(result.usedFallback == true)
        #expect(result.entries == AddonDirectory.curatedFallback)
    }

    // MARK: - Install Callback & Clipboard Detection (Never Hijacks stremio://)

    @Test func installCallbackOnlyAcceptsBlueboxSchemeAndClipboardDetectsManifests() throws {
        let validCallback = try #require(URL(string: "bluebox://install-addon?manifest=https%3A%2F%2Ftorrentio.strem.fun%2Fcfg%2Fmanifest.json"))
        let parsed = AddonInstallLink.parseCallback(validCallback)
        #expect(parsed?.absoluteString == "https://torrentio.strem.fun/cfg")

        // Never hijack stremio:// as a callback scheme
        let stremioURL = try #require(URL(string: "stremio://torrentio.strem.fun/cfg/manifest.json"))
        #expect(AddonInstallLink.parseCallback(stremioURL) == nil)

        // Clipboard detection recognizes copied manifest URLs and ignores plain websites
        #expect(AddonInstallLink.detectManifestLink(in: "https://addon.example.com/abc/manifest.json")?.absoluteString == "https://addon.example.com/abc")
        #expect(AddonInstallLink.detectManifestLink(in: "stremio://addon.example.com/abc/manifest.json")?.absoluteString == "https://addon.example.com/abc")
        #expect(AddonInstallLink.detectManifestLink(in: "https://example.com/some-article") == nil)
        #expect(AddonInstallLink.detectManifestLink(in: "just some text") == nil)
    }
}
