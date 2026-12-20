import Domain
@testable import Features
import Foundation
import Testing

// First run (design/mockups-onboarding-2026-12-11.html): who sees the
// welcome flow, what Finish Setting Up ticks, and taste picks as likes.

private func defaults() -> UserDefaults {
    let name = "setup-tests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

private let me = Profile(id: Profile.defaultID, name: "Me", updatedAt: .now)

@Suite struct SetupFlowTests {
    @MainActor @Test func dismissedSetupStaysHiddenAfterRelaunch() throws {
        let name = "setup-dismissal-\(UUID().uuidString)"
        let first = try #require(UserDefaults(suiteName: name))
        defer { first.removePersistentDomain(forName: name) }
        first.set(true, forKey: SetupFlow.cardClosedKey)
        let next = try #require(UserDefaults(suiteName: name))
        #expect(!SetupFlow.isFreshInstall(defaults: next, profiles: 1, hasLibrary: false))
        #expect(!SetupChecklistCard.isShown(closed: next.bool(forKey: SetupFlow.cardClosedKey)))
    }

    @Test func aFreshInstallSeesTheWelcomeFlow() {
        #expect(SetupFlow.isFreshInstall(defaults: defaults(), profiles: 1, hasLibrary: false))
    }

    @Test func anUpdatedDeviceGoesStraightToHome() {
        let closedCard = defaults(); closedCard.set(true, forKey: SetupFlow.legacyCardKey)
        let sawAI = defaults(); sawAI.set(1, forKey: AINotice.seenKey)
        let done = defaults(); done.set(true, forKey: SetupFlow.doneKey)
        #expect(!SetupFlow.isFreshInstall(defaults: closedCard, profiles: 1, hasLibrary: false))
        #expect(!SetupFlow.isFreshInstall(defaults: sawAI, profiles: 1, hasLibrary: false))
        #expect(!SetupFlow.isFreshInstall(defaults: done, profiles: 1, hasLibrary: false))
        #expect(!SetupFlow.isFreshInstall(defaults: defaults(), profiles: 2, hasLibrary: false))
        #expect(!SetupFlow.isFreshInstall(defaults: defaults(), profiles: 1, hasLibrary: true))
    }

    @Test func returningSkipsProfileAndTaste() {
        let returning = SetupFlow.steps(returning: true)
        #expect(!returning.contains(.profile) && !returning.contains(.taste))
        #expect(returning.first == .welcome && returning.last == .done)
        let new = SetupFlow.steps(returning: false)
        #expect(new.contains(.profile) && new.contains(.sources) && new.contains(.taste))
        #expect(!new.contains(.returning))
    }

    @Test func theChecklistTicksWhatsSetUp() {
        let fresh = SetupChecklist.make(profile: me, tastePicks: 0, hasRatings: false, liveCatalog: false, streams: false, synced: false)
        #expect(fresh.doneCount == 0 && fresh.remaining == 5 && !fresh.isComplete)

        var sam = me; sam.name = "Sam"
        let some = SetupChecklist.make(profile: sam, tastePicks: 3, hasRatings: false, liveCatalog: true, streams: false, synced: false)
        #expect(some.items.filter(\.done).map(\.id) == [.profile, .taste, .catalog])

        let all = SetupChecklist.make(profile: sam, tastePicks: 0, hasRatings: true, liveCatalog: true, streams: true, synced: true)
        #expect(all.isComplete)
    }

    @Test func aNewAvatarCountsAsNamingTheProfile() {
        var starred = me; starred.symbol = "star.fill"
        let c = SetupChecklist.make(profile: starred, tastePicks: 0, hasRatings: false, liveCatalog: false, streams: false, synced: false)
        #expect(c.items.first { $0.id == .profile }?.done == true)
    }

    @Test func fewerThanThreePicksIsntEnough() {
        let c = SetupChecklist.make(profile: me, tastePicks: 2, hasRatings: false, liveCatalog: false, streams: false, synced: false)
        #expect(c.items.first { $0.id == .taste }?.done == false)
    }

    @Test func picksAreKeptPerProfile() {
        let d = defaults()
        TastePicks.save([.movie(tmdbID: 1), .series(tmdbID: 2)], for: "a", defaults: d)
        #expect(TastePicks.load("a", defaults: d) == [.movie(tmdbID: 1), .series(tmdbID: 2)])
        #expect(TastePicks.load("b", defaults: d).isEmpty)
    }

    @Test func picksAreLikesUnderRealRatings() {
        let date = Date(timeIntervalSince1970: 0)
        let real = [MediaKey.movie(tmdbID: 1): RatingEntry(rating: 2, date: .now)]
        let out = TastePicks.asRatings([.movie(tmdbID: 1), .movie(tmdbID: 3)], over: real, at: date)
        #expect(out[.movie(tmdbID: 1)]?.rating == 2)  // Not for Me stays
        #expect(out[.movie(tmdbID: 3)] == RatingEntry(rating: RatingThumb.up.rating, date: date))
    }

    @Test func likedTitlesAloneMakeHomePersonal() {
        let likes = [MediaKey.movie(tmdbID: 1): RatingEntry(rating: 7, date: .now),
                     MediaKey.movie(tmdbID: 2): RatingEntry(rating: 7, date: .now)]
        #expect(TasteRules.hasEnoughHistory([], ratings: likes))
        #expect(!TasteRules.hasEnoughHistory([], ratings: [.movie(tmdbID: 1): RatingEntry(rating: 7, date: .now)]))
        // Not for Me isn't taste to build on.
        let dislikes = likes.mapValues { RatingEntry(rating: 2, date: $0.date) }
        #expect(!TasteRules.hasEnoughHistory([], ratings: dislikes))
    }
}
