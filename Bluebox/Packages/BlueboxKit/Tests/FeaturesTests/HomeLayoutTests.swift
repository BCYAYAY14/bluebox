import Addons
import Domain
@testable import Features
import Foundation
import Persistence
import Testing

@MainActor
@Suite struct HomeLayoutTests {
    private func makePrefs() -> PreferencesStore {
        PreferencesStore(defaults: UserDefaults(suiteName: "homeLayout.\(UUID().uuidString)")!)
    }

    @Test func dragIsLocalAndMovesInBothDirections() throws {
        let drag = HomeRowDrag()
        let list = HomeRowID.mdblist(id: "private-list")
        var layout = HomeLayoutConfig(rows: [
            HomeRowDescriptor(id: list, customTitle: "Weekend", isVisible: false),
            HomeRowDescriptor(id: .continueWatching),
            HomeRowDescriptor(id: .myList)
        ])
        let token = drag.token(for: 0)
        #expect(!token.contains("private-list"))
        #expect(drag.source(for: [list.id], rows: layout.rows) == nil)
        #expect(drag.source(for: [token, token], rows: layout.rows) == nil)
        #expect(HomeRowDrag().source(for: [token], rows: layout.rows) == nil)
        let source = try #require(drag.source(for: [token], rows: layout.rows))
        let down = layout.moveRow(id: source, to: .myList)
        #expect(down)
        #expect(layout.rows.map(\.id) == [.continueWatching, .myList, list])
        let up = layout.moveRow(id: list, to: .continueWatching)
        #expect(up)
        #expect(layout.rows.first?.customTitle == "Weekend")
        #expect(!layout.isVisible(list))
    }

    // MARK: - Default migration

    @Test func freshProfileStartsWithDefaultBuiltInLayout() {
        let prefs = makePrefs()
        let settings = AppSettings(prefs: prefs)
        #expect(settings.homeLayout == .defaultConfig())
        #expect(settings.homeLayout.rows.map(\.id) == HomeLayoutConfig.builtInOrder)
        #expect(settings.homeLayout.rows.allSatisfy { $0.isVisible })
        #expect(settings.homeLayout.rows.allSatisfy { $0.customTitle == nil })
    }

    @Test func olderStoredLayoutAppendsMissingBuiltInRowsWhilePreservingOrderAndHiddenState() {
        let legacy = HomeLayoutConfig(rows: [
            HomeRowDescriptor(id: .myList, isVisible: true),
            HomeRowDescriptor(id: .continueWatching, isVisible: false),
        ])
        let reconciled = legacy.reconciled()
        #expect(reconciled.rows.prefix(2).map(\.id) == [.myList, .continueWatching])
        #expect(reconciled.isVisible(.myList) == true)
        #expect(reconciled.isVisible(.continueWatching) == false)
        #expect(Set(reconciled.rows.map(\.id)) == Set(HomeLayoutConfig.builtInOrder))
        // Newly migrated built-in rows default to visible at the end.
        for missing in HomeLayoutConfig.builtInOrder where missing != .myList && missing != .continueWatching {
            #expect(reconciled.isVisible(missing) == true)
        }
    }

    // MARK: - Reorder, hide, rename persistence

    @Test func reorderHideAndRenamePersistAcrossReload() {
        let prefs = makePrefs()
        let addonRow = HomeRowID.addonCatalog(addonID: "stremio.trakt", catalogID: "movie/trending")
        let mdblistRow = HomeRowID.mdblist(id: "42")
        let traktRow = HomeRowID.traktList(id: "oscars-2026")

        let settings = AppSettings(prefs: prefs)
        var layout = settings.homeLayout.reconciled(
            availableAddons: [addonRow],
            availableExternalLists: [mdblistRow, traktRow]
        )
        let movedMyList = layout.moveRow(id: .myList, direction: -1)
        let movedAddon = layout.moveRow(id: addonRow, to: .continueWatching)
        #expect(movedMyList)
        #expect(movedAddon)
        layout.setVisible(false, for: .genres)
        layout.setCustomTitle("  Weekend Picks  ", for: addonRow)
        layout.setCustomTitle("Oscar Winners", for: traktRow)
        layout.setCustomTitle("   ", for: mdblistRow)  // whitespace clears custom title
        settings.homeLayout = layout

        let reloaded = AppSettings(prefs: prefs)
        #expect(reloaded.homeLayout == layout)
        #expect(reloaded.homeLayout.rows.first?.id == addonRow)
        #expect(reloaded.homeLayout.isVisible(.genres) == false)
        #expect(reloaded.homeLayout.descriptor(for: addonRow)?.trimmedCustomTitle == "Weekend Picks")
        #expect(reloaded.homeLayout.descriptor(for: traktRow)?.trimmedCustomTitle == "Oscar Winners")
        #expect(reloaded.homeLayout.descriptor(for: mdblistRow)?.customTitle == nil)

        // Stored under the per-profile key.
        let stored = prefs.value(HomeLayoutConfig.self, for: ProfileSettingKey.homeLayout(Profile.defaultID))
        #expect(stored == layout)
    }

    @Test func moveFromOffsetsMatchesSwiftUISemantics() {
        var layout = HomeLayoutConfig.defaultConfig()
        let initial = layout.rows.map(\.id)
        layout.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(layout.rows[0].id == initial[1])
        #expect(layout.rows[1].id == initial[2])
        #expect(layout.rows[2].id == initial[0])
    }

    // MARK: - Removed add-on pruning & newly installed add-ons

    @Test func reconciliationPrunesRemovedAddonsAndListsAndAppendsNewOnes() {
        let keptAddon = HomeRowID.addonCatalog(addonID: "addon.a", catalogID: "movie/top")
        let removedAddon = HomeRowID.addonCatalog(addonID: "addon.removed", catalogID: "series/popular")
        let newAddon = HomeRowID.addonCatalog(addonID: "addon.new", catalogID: "movie/indie")
        let keptList = HomeRowID.mdblist(id: "top-scifi")
        let removedList = HomeRowID.traktList(id: "old-list")
        let newList = HomeRowID.traktList(id: "fresh-list")

        var layout = HomeLayoutConfig.defaultConfig().reconciled(
            availableAddons: [keptAddon, removedAddon],
            availableExternalLists: [keptList, removedList]
        )
        // Customise kept rows before reconciling.
        layout.moveRow(id: keptAddon, to: .continueWatching)
        layout.setVisible(false, for: keptAddon)
        layout.setCustomTitle("My Top Movies", for: keptAddon)
        layout.setCustomTitle("Sci-Fi Gems", for: keptList)

        let next = layout.reconciled(
            availableAddons: [keptAddon, newAddon],
            availableExternalLists: [keptList, newList]
        )

        // Removed add-on and removed external list are pruned.
        #expect(next.descriptor(for: removedAddon) == nil)
        #expect(next.descriptor(for: removedList) == nil)

        // Kept rows preserve exact position, hidden state, and custom titles.
        #expect(next.rows.first?.id == keptAddon)
        #expect(next.isVisible(keptAddon) == false)
        #expect(next.descriptor(for: keptAddon)?.trimmedCustomTitle == "My Top Movies")
        #expect(next.descriptor(for: keptList)?.trimmedCustomTitle == "Sci-Fi Gems")

        // Newly installed add-on and external list are appended at the end and visible.
        let tail = next.rows.suffix(2)
        #expect(tail.map(\.id) == [newAddon, newList])
        #expect(tail.allSatisfy { $0.isVisible })
    }

    // MARK: - Profile isolation & sync

    @Test func profilesKeepIndependentHomeLayouts() {
        let prefs = makePrefs()
        let settings = AppSettings(prefs: prefs, profileID: Profile.defaultID)

        // Customize default profile.
        var defaultLayout = settings.homeLayout
        defaultLayout.setVisible(false, for: .top10)
        defaultLayout.moveRow(id: .myList, to: .continueWatching)
        settings.homeLayout = defaultLayout

        // Switch to another profile: starts at default.
        settings.loadProfile("kids")
        #expect(settings.homeLayout == .defaultConfig())
        #expect(settings.homeLayout.isVisible(.top10) == true)

        // Customize kids profile differently.
        var kidsLayout = settings.homeLayout
        kidsLayout.setVisible(false, for: .becauseYouWatched)
        settings.homeLayout = kidsLayout

        // Switch back to default profile: its custom layout is intact.
        settings.loadProfile(Profile.defaultID)
        #expect(settings.homeLayout == defaultLayout)
        #expect(settings.homeLayout.isVisible(.top10) == false)
        #expect(settings.homeLayout.isVisible(.becauseYouWatched) == true)

        // Switch back to kids profile: its custom layout is intact.
        settings.loadProfile("kids")
        #expect(settings.homeLayout == kidsLayout)
        #expect(settings.homeLayout.isVisible(.becauseYouWatched) == false)
        #expect(settings.homeLayout.isVisible(.top10) == true)
    }

    @Test func homeLayoutKeyIsIncludedInProfileSyncSuffixes() {
        #expect(AppModel.syncedProfileKeySuffixes.contains(".homeLayout"))
        let key = ProfileSettingKey.homeLayout("profile-123")
        #expect(key.hasPrefix("bluebox.profile."))
        #expect(key.hasSuffix(".homeLayout"))
    }

    @Test func resetHomeLayoutRestoresDefaultsAndKeepsInstalledAddons() throws {
        let prefs = makePrefs()
        let app = AppModel(store: try LibraryStore.make(inMemory: true), secrets: MemorySecretStore(), prefs: prefs, forceSample: true)
        var addons = app.addonSettings
        var custom = InstalledAddon(id: "custom.catalogs", kind: .custom(base: "https://catalogs.example"), name: "Catalogs")
        custom.catalogs = [AddonCatalog(type: "movie", catalogID: "top", name: "Top Picks Catalog", isShown: true)]
        addons.addons.append(custom)
        addons.customLinks["custom.catalogs"] = "https://catalogs.example/manifest.json"
        app.setAddonSettings(addons)

        let addonRow = HomeRowID.addonCatalog(addonID: "custom.catalogs", catalogID: "movie/top")
        var customized = app.reconciledHomeLayout()
        #expect(customized.rows.last?.id == addonRow)
        customized.setVisible(false, for: .myList)
        customized.setCustomTitle("Renamed Catalog", for: addonRow)
        customized.moveRow(id: addonRow, to: .continueWatching)
        app.settings.homeLayout = customized

        app.resetHomeLayout()
        #expect(app.settings.homeLayout.rows.prefix(HomeLayoutConfig.builtInOrder.count).map(\.id) == HomeLayoutConfig.builtInOrder)
        #expect(app.settings.homeLayout.rows.last?.id == addonRow)
        #expect(app.settings.homeLayout.rows.allSatisfy { $0.isVisible })
        #expect(app.settings.homeLayout.descriptor(for: addonRow)?.customTitle == nil)
    }

    // MARK: - Settings page & search index

    @Test func homeLayoutPageIsProfileScopedAndSearchable() {
        #expect(SettingsPage.profileGroup.contains(.homeLayout))
        #expect(SettingsPage.homeLayout.isPersonal)
        #expect(!SettingsPage.homeLayout.summary.isEmpty)
        let hits = SettingsSearchIndex.search("home layout")
        #expect(hits.first?.page == .homeLayout)
        #expect(hits.first?.title == "Home Layout")
    }
}
