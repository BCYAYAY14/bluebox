import Domain
import Foundation
import Persistence
@testable import Sync
import Testing

@Suite struct SyncAuditRegressionTests {
    @Test func adoptClearsSavedCursorsForReturningAccount() {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "bluebox.test.\(UUID().uuidString)")!)
        prefs.set("cursor-a", for: "bluebox.sync.cursor.user-a.watch_progress")
        prefs.set("cursor-b", for: "bluebox.sync.cursor.user-b.watchlist_entries")

        SyncEngine.adopt(user: "user-a", profileIDs: ["default"], prefs: prefs)

        #expect(prefs.keys(withPrefix: "bluebox.sync.cursor.").isEmpty)
    }

    @Test func settingsSyncInstanceResetLedgerClearsInMemoryEntries() {
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "bluebox.test.\(UUID().uuidString)")!)
        let secrets = MemorySecretStore()
        let sync = SettingsSync(prefs: prefs, secrets: secrets,
                                preferenceKeys: ["pref.theme"], profileKeySuffixes: [],
                                secretAccounts: [])
        prefs.set("amber", for: "pref.theme")
        sync.preferenceChanged("pref.theme")
        #expect(sync.pending().count == 1)

        sync.resetLedger()

        #expect(sync.pending().isEmpty)
        #expect(prefs.rawData(for: SettingsSync.ledgerKey) == nil)
    }

    @Test func connectLinkAndAuthCallbackHandleTripleSlashAndPunctuation() throws {
        let key = "sb_publishable_fake_test_key_000000000000"
        let triple = URL(string: "bluebox:///connect?url=https%3A%2F%2Fabcdefghijklmnopqrst.supabase.co&key=\(key)")!
        #expect(ConnectLink.matches(triple))
        let parsed = try ConnectLink.parse(triple)
        #expect(parsed?.config.url.absoluteString == "https://abcdefghijklmnopqrst.supabase.co")

        let pasted = "Here is the link: <bluebox://connect?url=https%3A%2F%2Fabcdefghijklmnopqrst.supabase.co&key=\(key)>."
        let fromText = try ConnectLink.parse(text: pasted)
        #expect(fromText.config.publishableKey == key)

        let authTriple = URL(string: "bluebox:///auth-callback#access_token=fake")!
        #expect(AuthCallback.matches(authTriple))
    }

    @Test func supabaseConfigAllowsIPv6LocalhostAndTrimsNewlines() {
        let v6 = SupabaseConfig(url: "http://[::1]:54321\n", publishableKey: "sb_publishable_abc\n")
        #expect(v6 != nil)
        #expect(v6?.publishableKey == "sb_publishable_abc")

        let badScheme = SupabaseConfig(url: "ftp://localhost:54321", publishableKey: "sb_publishable_abc")
        #expect(badScheme == nil)
    }

    @Test func togetherInvitePreservesPortLocalHTTPAndExtractsFromPunctuatedText() throws {
        let code = try #require(TogetherJoinCode("K7QM2XDP"))
        let local = TogetherInvite(code: code, projectURL: URL(string: "http://localhost:54321")!, publishableKey: "sb_publishable_local")
        let roundTrip = TogetherInvite(url: local.url)
        #expect(roundTrip?.projectURL.absoluteString == "http://localhost:54321")

        let customPort = TogetherInvite(code: code, projectURL: URL(string: "https://sync.example.com:8443")!, publishableKey: "sb_publishable_port")
        let portRoundTrip = TogetherInvite(url: customPort.url)
        #expect(portRoundTrip?.projectURL.absoluteString == "https://sync.example.com:8443")

        let pasted = "AB(\(customPort.webURL.absoluteString))!"
        let extracted = TogetherInvite(text: pasted)
        #expect(extracted == customPort)
    }

    @Test @MainActor func togetherTimecodeHandlesNonFiniteValues() {
        #expect(TogetherRoom.timecode(.nan) == "0:00")
        #expect(TogetherRoom.timecode(.infinity) == "0:00")
        #expect(TogetherRoom.timecode(-.infinity) == "0:00")
    }

    @Test func driftCorrectorRestoresAfterExternalNudge() {
        var drift = DriftCorrector()
        drift.markNudging()
        let correction = drift.correct(local: 100.05, anchor: 100.0, rate: 1.0)
        #expect(correction == .restore(rate: 1.0))
    }

    @Test @MainActor func hostOnlyControlsBlocksGuestWaitingBypassAndUnproposedUpNext() async {
        let hub = FakeTogetherHub()
        let t = Date(timeIntervalSince1970: 1_000)
        let alice = TogetherRoom(me: TogetherParticipant(id: "alice", name: "Alice", joinedAt: t),
                                 transport: hub.link(), now: { t })
        let bo = TogetherRoom(me: TogetherParticipant(id: "bo", name: "Bo", joinedAt: t.addingTimeInterval(5)),
                              transport: hub.link(), now: { t })
        alice.host(lobby: false)
        alice.setHostOnlyControls(true)
        await alice.join(); await bo.join()
        try? await Task.sleep(for: .milliseconds(30))

        var commandReceived = false
        alice.onCommand = { _ in commandReceived = true }
        var upNextDueFired = false
        alice.onUpNextDue = { _ in upNextDueFired = true }

        // Guest sends a forged waitingFor command: must be ignored when hostOnlyControls is on.
        let forged = TogetherCommand(action: .seek, playhead: TogetherPlayhead(position: 99, paused: false, sentAt: t),
                                     seq: 50, from: "bo", waitingFor: [])
        alice.receive(.command(forged))
        #expect(!commandReceived)

        // Guest sends unproposed .upNext(.now): must be ignored.
        let fakeItem = TogetherQueueItem(id: "q1", key: "movie:999", name: "Fake")
        var fakeUpNext = TogetherUpNext(item: fakeItem, fromQueue: false, from: "bo")
        fakeUpNext.phase = .now
        alice.receive(.upNext(fakeUpNext))
        #expect(!upNextDueFired)

        await alice.leave(); await bo.leave()
    }

    @Test @MainActor func togetherPeekReportsRemovedParticipant() async {
        let hub = FakeTogetherHub()
        let t = Date(timeIntervalSince1970: 1_000)
        let peek = TogetherPeek(id: "bo", transport: hub.link(), now: { t })
        let settings = TogetherPartySettings(host: "alice", lobby: false, removed: ["bo"], seq: 2, from: "alice")
        peek.receive(.settings(settings))
        #expect(peek.situation == .removed)
    }
}
