import Domain
@testable import Features
import Foundation
import Metadata
import Persistence
import Sync
import Testing

@MainActor
@Suite struct ViewingTests {
    @Test func holdDoesNotResetTheEpisodeOrAffectOtherProfiles() async throws {
        let app = AppModel.demo()
        let profile = app.currentProfileID
        let show = Title(key: .series(tmdbID: 922), kind: .series, name: "Harbor Lights")
        let episode = MediaKey.episode(seriesID: 922, season: 2, episode: 3)
        let progress = WatchProgress(key: episode, position: 350, duration: 2400, updatedAt: .now)
        _ = try await app.store.save(progress)
        app.setOnHold(show, held: true)
        let visible = try await app.watchingProgress(limit: 20)
        #expect(!visible.contains { $0.key == episode })
        let second = app.addProfile(name: "Other", symbol: "star", color: 2)
        await app.switchProfile(to: second.id)
        #expect(app.heldShows.isEmpty)
        await app.switchProfile(to: profile)
        #expect(app.heldShows.map(\.key) == [show.key])
        app.setOnHold(show, held: false)
        let restored = try await app.watchingProgress(limit: 20)
        #expect(restored.first { $0.key == episode }?.position == 350)
    }

    @Test func unknownTracksAndWeakMatchesNeedReview() {
        #expect(OfflineCaptionCheck.coverage(nil, language: "en") == .unknown)
        #expect(OfflineCaptionCheck.coverage(["fr", nil], language: "en") == .unknown)
        #expect(OfflineCaptionCheck.coverage(["eng"], language: "en-US") == .saved)
        #expect(OfflineCaptionCheck.coverage(["fr"], language: "en") == .missing)
        let check = OfflineCaptionCheck(id: "a", created: .now, profile: "alex", language: "en")
        let file = OnlineSubtitle(site: .podnapisi, source: .url(URL(fileURLWithPath: "/sample"), headers: [:]),
                                  language: "en", release: "Film.2021.WEB")
        #expect(!check.matches(file, release: nil))
        #expect(!check.matches(file, release: "Film.2021.BluRay"))
        #expect(check.matches(file, release: file.release))
        #expect(!OfflineCaptionCheck.Status.review([file], unchecked: false).retryable)
    }

    @Test func requestDestinationStaysOnThePhone() throws {
        #expect(RequestSite.url("https://house.local/requests") != nil)
        #expect(RequestSite.url("http://house.local:6262") != nil)
        for value in ["file:///title", "https://user:password@example.invalid", "https://test.invalid/?token=fake", "bluebox://play"] {
            #expect(RequestSite.url(value) == nil)
        }
        let message = RemoteMessage.requestTitle(from: "living-room", to: "phone", title: "Sintel")
        let encoded = try message.jsonObject()
        #expect(Set(encoded.keys) == ["type", "device", "to", "title"])
        #expect(try RemoteMessage.decode(jsonObject: encoded) == message)
    }
}
