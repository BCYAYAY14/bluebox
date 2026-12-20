import Addons
import Domain
@testable import Features
import Foundation
import Persistence
import Playback
import Testing

@MainActor @Suite struct CombinedReleaseTests {
    @Test func oldLiveAnswersCannotReplaceANewerRequestOrUndoCancel() {
        let app = AppModel.demo(seed: false)
        let item = NowPlayingItem(key: MediaKey(rawValue: "live:sample"), title: "Sample", isLive: true)
        let first = app.beginLiveRequest(item)
        let second = app.beginLiveRequest(item)
        app.finishLiveRequest(first)
        #expect(!app.ownsLiveRequest(first))
        #expect(app.ownsLiveRequest(second))
        app.cancelPreparing()
        #expect(!app.ownsLiveRequest(second))
        #expect(app.preparingItem == nil)
    }

    @Test func restoringPreferencesCannotInstallPluginsOrResetDismissal() async throws {
        let name = "restore.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = PreferencesStore(defaults: defaults)
        let app = AppModel(store: try LibraryStore.make(inMemory: true), secrets: MemorySecretStore(), prefs: prefs, forceSample: true)
        let snapshot = BackupSnapshot(preferences: ["bluebox.localPlugins": "[]", SetupFlow.cardClosedKey: "false"])
        _ = await app.restoreBackupSnapshot(snapshot, mode: .merge, decryptedSecrets: nil)
        #expect(prefs.rawData(for: "bluebox.localPlugins") == nil)
        #expect(prefs.rawData(for: SetupFlow.cardClosedKey) == nil)
    }

    @Test func pluginApprovalDoesNotTravelWithSyncedAddons() throws {
        var settings = AddonSettings()
        settings.nuvioRepositories = [.init(name: "Test", manifestURL: "https://example.invalid/plugin.json",
                                            isEnabled: true, scrapers: [])]
        let encoded = try JSONEncoder().encode(settings)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("example.invalid"))
        let restored = try JSONDecoder().decode(AddonSettings.self, from: encoded)
        #expect(restored.nuvioRepositories.isEmpty)
    }
}
