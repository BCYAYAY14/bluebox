@testable import Addons
import Foundation
import Testing

/// Add-ons installed once and chosen per profile (DECISIONS.md, add-ons per profile, question 7 A).
@Suite struct AddonProfileTests {
    private let me = AddonProfileScope(id: "me", isKids: false)
    private let partner = AddonProfileScope(id: "partner", isKids: false)
    private let kid = AddonProfileScope(id: "kid", isKids: true)

    private func settings() -> AddonSettings {
        var s = AddonSettings()
        s.addons = [InstalledAddon(id: "c1", kind: .custom(base: "https://one.example"), name: "One"),
                    InstalledAddon(id: "c2", kind: .custom(base: "https://two.example"), name: "Two")]
        s.customLinks = ["c1": "https://one.example/a", "c2": "https://two.example/b"]
        return s
    }

    @Test func addonsFromBeforeAreEveryonesButKids() {
        var s = settings()
        s.profileScope = me
        #expect(s.resolvedAddons(debridKey: "").map(\.id) == ["c1", "c2"])
        s.profileScope = kid
        #expect(s.resolvedAddons(debridKey: "").isEmpty)
        s.profileScope = nil
        #expect(s.resolvedAddons(debridKey: "").count == 2)
    }

    @Test func onlyTheProfilesChosenUseIt() {
        var s = settings()
        s.addons[1].profiles = ["partner"]
        s.profileScope = me
        #expect(s.resolvedAddons(debridKey: "").map(\.id) == ["c1"])
        s.profileScope = partner
        #expect(s.resolvedAddons(debridKey: "").map(\.id) == ["c1", "c2"])
    }

    @Test func turningOneOffStartsFromWhoUsesItNow() {
        var addon = settings().addons[0]
        addon.setUsed(false, by: me, all: [me, partner, kid])
        #expect(addon.profiles == ["partner"])
        addon.setUsed(true, by: kid, all: [me, partner, kid])
        #expect(addon.profiles == ["partner", "kid"])
        #expect(addon.isUsed(by: kid))
        #expect(!addon.isUsed(by: me))
    }

    @Test func theChoiceIsSavedAndTheScopeIsNot() throws {
        var s = settings()
        s.addons[0].profiles = ["me"]
        s.profileScope = me
        let round = try JSONDecoder().decode(AddonSettings.self, from: JSONEncoder().encode(s))
        #expect(round.addons[0].profiles == ["me"])
        #expect(round.addons[1].profiles == nil)
        #expect(round.profileScope == nil)
    }
}
