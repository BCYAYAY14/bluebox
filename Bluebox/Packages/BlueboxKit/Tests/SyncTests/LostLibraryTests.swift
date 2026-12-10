import Domain
import Foundation
import Persistence
@testable import Sync
import Testing

/// A library store lost while preferences stayed (an Apple TV clearing its
/// cache): sync must pull everything again, and Trakt must not read the empty
/// store as everything removed.
@Suite struct LostLibraryTests {
    private func prefs() -> PreferencesStore {
        PreferencesStore(defaults: UserDefaults(suiteName: "bluebox.lost.\(UUID().uuidString)")!)
    }

    @Test func forgettingCursorsLeavesTheAccountAlone() {
        let p = prefs()
        p.set("cursor", for: "bluebox.sync.cursor.u1.progress")
        p.set("cursor", for: "bluebox.sync.cursor.u1.kids.watchlist")
        p.set("u1", for: "bluebox.sync.lastAccountID")
        SyncEngine.forgetCursors(p)
        #expect(p.keys(withPrefix: "bluebox.sync.cursor.").isEmpty)
        // Still the same account, so the next pass pulls rather than re-uploading as a new device.
        #expect(SyncEngine.previousAccount(p) == "u1")
    }

    @Test func traktForgetsWhatWasAgreedButKeepsTheOutboxAndRatings() {
        let p = prefs()
        let keys = ["bluebox.trakt.watchlistBase", "bluebox.trakt.historyCursor", "bluebox.trakt.historyBase",
                    "bluebox.trakt.listBases", "bluebox.trakt.activities"]
        for key in keys { p.set("x", for: key) }
        p.set("pending", for: "bluebox.trakt.outbox")
        p.set("base", for: "bluebox.trakt.ratingsBase")
        TraktSync.forgetLibraryState(p)
        for key in keys { #expect(p.rawData(for: key) == nil, "\(key) should be forgotten") }
        #expect(p.value(String.self, for: "bluebox.trakt.outbox") == "pending")
        #expect(p.value(String.self, for: "bluebox.trakt.ratingsBase") == "base")
    }

    /// With no agreed watchlist, an empty library and a full Trakt watchlist
    /// agree on Trakt's: nothing is removed there.
    @Test func anEmptyLibraryWithNoBaseRemovesNothingFromTrakt() {
        let remote: Set<MediaKey> = [.movie(tmdbID: 1), .movie(tmdbID: 2)]
        let plan = WatchlistReconcile.plan(local: [], remote: remote, base: nil)
        #expect(plan.removeRemote.isEmpty)
        #expect(plan.addLocal == remote)
    }
}
