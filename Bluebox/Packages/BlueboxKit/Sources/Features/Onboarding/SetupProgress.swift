import Domain
import Foundation

// First run (design/mockups-onboarding-2026-12-11.html, all A): a welcome
// flow over the whole window on a fresh install, then a Finish Setting Up
// card on Home for whatever was skipped, which moves to the profile menu when
// it's closed and goes away for good once everything is done.

/// Whether the welcome flow has run, and the checklist's place.
enum SetupFlow {
    /// Bool: the welcome flow finished or was skipped on this device.
    static let doneKey = "bluebox.onboarding.done"
    /// Bool: the Home card was closed; the list lives in the profile menu.
    static let cardClosedKey = "bluebox.setupChecklist.closed"
    /// Bool: today's welcome card was closed. A device that closed it was set
    /// up before the flow existed, so it never sees the flow.
    static let legacyCardKey = "bluebox.firstRunCardDismissed"

    /// A fresh install: nothing says Bluebox was used here before. Someone
    /// updating from an older version has closed the old card, seen the AI
    /// sheet, made profiles or has a library, and goes straight to Home.
    static func isFreshInstall(defaults: UserDefaults = .standard, profiles: Int, hasLibrary: Bool) -> Bool {
        !defaults.bool(forKey: doneKey) && !defaults.bool(forKey: legacyCardKey)
            && defaults.integer(forKey: AINotice.seenKey) == 0 && profiles <= 1 && !hasLibrary
    }

    /// Steps of the welcome flow, in order. Someone who brought their library
    /// back from another device already has a profile and a taste.
    enum Step: Hashable, CaseIterable {
        case welcome, returning, profile, sources, taste, notifications, done
    }

    static func steps(returning: Bool) -> [Step] {
        #if os(tvOS)
        // Apple TV: notifications don't exist, and the iPhone sends the rest.
        returning ? [.welcome, .returning, .sources, .done] : [.welcome, .profile, .sources, .taste, .done]
        #else
        returning ? [.welcome, .returning, .sources, .notifications, .done]
            : [.welcome, .profile, .sources, .taste, .notifications, .done]
        #endif
    }
}

/// One line of Finish Setting Up.
struct SetupItem: Identifiable, Equatable {
    enum ID: String, CaseIterable { case profile, taste, catalog, streams, sync }
    let id: ID
    let title: String
    let done: Bool
}

/// The checklist's state, worked out from the app each time it's drawn, so
/// something set up in Settings ticks here too.
struct SetupChecklist: Equatable {
    var items: [SetupItem]
    var doneCount: Int { items.filter(\.done).count }
    var isComplete: Bool { items.allSatisfy(\.done) }
    var remaining: Int { items.count - doneCount }

    /// - Parameters:
    ///   - profile: the profile watching; "Me" is the name it starts with.
    ///   - tastePicks: titles picked in the taste step.
    ///   - hasRatings: any title rated on this profile (that's taste too).
    ///   - liveCatalog: a TMDB token is in.
    ///   - streams: a debrid key or a media server.
    ///   - synced: signed in to the account or connected to Trakt.
    static func make(profile: Profile, tastePicks: Int, hasRatings: Bool, liveCatalog: Bool,
                     streams: Bool, synced: Bool) -> SetupChecklist {
        SetupChecklist(items: [
            SetupItem(id: .profile, title: "Name your profile", done: profile.name != "Me" || profile.symbol != "person.fill"),
            SetupItem(id: .taste, title: "Pick a few you like", done: tastePicks >= TastePicks.enough || hasRatings),
            SetupItem(id: .catalog, title: "Full catalogue (TMDB)", done: liveCatalog),
            SetupItem(id: .streams, title: "Debrid or a media server", done: streams),
            SetupItem(id: .sync, title: "Sync with your other devices", done: synced),
        ])
    }
}

/// The titles picked in the taste step, per profile, kept on this device.
/// They count as "I Like This" for Top Picks until the title is rated for
/// real, so Home is personal before anything has been watched.
enum TastePicks {
    /// Continue asks for this many before it says "Continue · 3 Picked".
    static let enough = 3
    static func key(_ profileID: String) -> String { "bluebox.tastePicks.\(profileID)" }

    static func load(_ profileID: String, defaults: UserDefaults = .standard) -> [MediaKey] {
        (defaults.stringArray(forKey: key(profileID)) ?? []).map { MediaKey(rawValue: $0) }
    }

    static func save(_ keys: [MediaKey], for profileID: String, defaults: UserDefaults = .standard) {
        defaults.set(keys.map(\.rawValue), forKey: key(profileID))
        defaults.set(Date.now, forKey: key(profileID) + ".date")
    }

    /// When they were picked: they fade from Top Picks like any rating does,
    /// so what's really watched takes over.
    static func date(_ profileID: String, defaults: UserDefaults = .standard) -> Date {
        defaults.object(forKey: key(profileID) + ".date") as? Date ?? .now
    }

    /// Picks as ratings, under the real ones: a real rating always wins.
    static func asRatings(_ picks: [MediaKey], over ratings: [MediaKey: RatingEntry], at date: Date) -> [MediaKey: RatingEntry] {
        var out = ratings
        for key in picks where out[key] == nil { out[key] = RatingEntry(rating: RatingThumb.up.rating, date: date) }
        return out
    }
}
