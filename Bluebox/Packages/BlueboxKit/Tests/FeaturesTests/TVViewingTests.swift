import Domain
@testable import Features
import Foundation
import Testing

@Suite struct TVViewingTests {
    private static let show = Title(key: .series(tmdbID: 20), kind: .series, name: "Show")

    private func episode(_ number: Int) -> Episode {
        Episode(key: .episode(seriesID: 20, season: 1, episode: number), seasonNumber: 1, number: number, name: "Episode \(number)")
    }

    @Test func startsOnLastPlayedEvenWhenANewEpisodeLeads() {
        let now = Date()
        let old = WatchProgress(key: episode(1).key, position: 900, duration: 900,
                                isCompleted: true, updatedAt: now.addingTimeInterval(-600))
        let announced = WatchEntry(progress: old, title: Self.show,
                                   next: .init(key: episode(2).key, season: 1, episode: 2, isNew: true))
        let film = Title(key: .movie(tmdbID: 11), kind: .movie, name: "Film")
        let saved = WatchEntry(progress: WatchProgress(key: film.key, position: 200, duration: 800, updatedAt: now), title: film)
        let entries = [announced, saved]
        #expect(TVWatchSelection.entry(in: entries, keeping: nil) == saved)
        #expect(TVWatchSelection.entry(in: entries, keeping: .movie(tmdbID: 99)) == saved)
        #expect(TVWatchSelection.entry(in: [], keeping: film.key) == nil)
        #expect(TVWatchSelection.entry(in: entries, keeping: Self.show.key) == announced)
        let started = WatchEntry(progress: WatchProgress(key: episode(2).key, position: 45, duration: 900, updatedAt: now), title: Self.show)
        #expect(TVWatchSelection.entry(in: [saved, started], keeping: announced.title.key) == started)
    }

    @Test func episodeFocusDoesNotMoveTheResumeMarker() {
        let episodes = (1...4).map(episode)
        let target = episode(3).key
        #expect(TVEpisodeSelection.episode(in: episodes, keeping: nil, next: target)?.key == target)
        #expect(TVEpisodeSelection.episode(in: episodes, keeping: episode(4).key, next: target) == episode(4))
        #expect(TVEpisodeSelection.episode(in: [episode(1)], keeping: episode(4).key, next: target) == episode(1))
        #expect(TVEpisodeSelection.episode(in: [], keeping: nil, next: nil) == nil)
        var progress = WatchProgress(key: target, position: 0, duration: 120, updatedAt: .now)
        #expect(!TVEpisodeSelection.canResume(progress))
        progress.position = 65
        #expect(TVEpisodeSelection.canResume(progress))
        progress.isCompleted = true
        #expect(!TVEpisodeSelection.canResume(progress))
    }

    @MainActor @Test func savedTorrentsNeverMaskFailedAddonsOnTV() {
        let local = SourcesSettingsPage.SourceRow(id: SourceID("local"), name: "Torrents", kind: .torrent,
                                                 capabilities: [.play], enabled: true)
        let online = SourcesSettingsPage.SourceRow(id: SourceID("addons"), name: "Add-ons", kind: .addons,
                                                  capabilities: [.play], enabled: true)
        var tested = [local, online]
        tested[0].health = SourceHealth(ok: true, message: "Saved")
        tested[1].health = SourceHealth(ok: false, message: "Offline")
        let reloaded = SourcesSettingsPage.tvRows([online, local], retaining: tested)
        #expect(reloaded.map(\.id) == [online.id, local.id])
        #expect(reloaded.map(\.tvStatus) == ["Test failed", "Test passed"])
    }

    @MainActor @Test func sourceHealthLabelsKeepProviderDetailsPrivate() {
        var row = SourcesSettingsPage.SourceRow(id: SourceID("server"), name: "Library", kind: .jellyfin,
                                                capabilities: [.play], enabled: true)
        #expect(row.tvStatus == "Not tested")
        row.health = SourceHealth(ok: false, message: "Failed to reach https://example.invalid/private")
        #expect(row.tvStatus == "Test failed")
        row.health = SourceHealth(ok: true, message: "Signed in as Someone")
        #expect(row.tvStatus == "Test passed")
        #expect(row.tvName == "Library")
        let unnamed = SourcesSettingsPage.SourceRow(id: SourceID("unnamed"), name: "192.168.1.2", kind: .plex,
                                                    capabilities: [.play], enabled: true)
        #expect(unnamed.tvName == "Plex")
    }
}
