import Domain
@testable import Features
import Foundation
import Metadata
import Persistence
import Playback
import Testing

@MainActor
@Suite struct ViewingDecisionsTests {
    @Test func resumePrecedesRetryAndDismissalEvenForADecision() {
        var calls: [String] = []
        let failure = AppAlert(title: "Unavailable", message: "Stopped", actions: [
            .init("Another", role: .primary) { calls.append("another") },
            .init("Cancel", role: .cancel) { calls.append("cancel") }
        ])
        let alert = failure.afterSwitchFailure(resume: { calls.append("resume") }, tryAgain: { calls.append("retry") })
        #expect(alert.actions.map(\.title) == ["Resume Previous Release", "Try Again", "Another", "Cancel"])
        #expect(alert.actions.filter { $0.role == .primary }.count == 1)
        for action in alert.actions { action.perform() }
        #expect(calls == ["resume", "retry", "another", "cancel"])
        let simple = AppAlert(title: "Error", message: "Lost").afterSwitchFailure(resume: {}, tryAgain: {})
        #expect(simple.actions.last?.role == .cancel)
    }

    @Test func undoHoldsOnlyTheLatestRoutineMessage() {
        let app = AppModel.demo(seed: false)
        let undo = AppToast("Removed", actionTitle: "Undo") {}
        let latest = AppToast("Saved", style: .success)
        app.showToast(undo)
        app.showToast(AppToast("First"))
        app.showToast(latest)
        #expect(app.toast == undo)
        #expect(undo.duration == .seconds(8))
        #expect(PlayerNotice(message: "Timed", actionTitle: "Undo", kind: "sync").duration == .seconds(8))
        app.dismissToast(undo)
        #expect(app.toast == latest)
        app.dismissToast(undo)
        #expect(app.toast == latest)
        app.dismissToast(latest)
        #expect(app.toast == nil)
    }

    @Test func urgentFailureInterruptsAndAStaleTimerCannotDismissIt() {
        let app = AppModel.demo(seed: false)
        let undo = AppToast("Removed", actionTitle: "Undo") {}
        let failure = AppToast("Failed", style: .error, actionTitle: "Try Again") {}
        app.showToast(undo)
        app.showToast(AppToast("Saved"))
        app.showToast(failure)
        app.dismissToast(undo)
        #expect(app.toast == failure)
        #expect(app.waitingToast == nil)
    }

    @Test func picksAreLocalUntilSavedAndOrdinaryEnglishIsAFallback() async throws {
        let app = AppModel.demo(seed: false)
        let engine = RemoteTestEngine()
        let session = PlayerSession(engine: engine, progress: try LibraryStore.make(inMemory: true))
        app.keepShowTracks(on: session)
        let show = MediaKey.series(tmdbID: 51)
        func play(_ episode: Int) async {
            let key = MediaKey.episode(seriesID: 51, season: 1, episode: episode)
            await session.start(NowPlayingItem(key: key, title: "Sintel"), resource: RemoteControlFlowTests.resource)
        }
        await play(1)
        session.selectAudio("a2")
        engine.snapshot.embeddedSubtitles.append(MediaTrack(id: "cc", kind: .subtitle, label: "English SDH", languageCode: "eng"))
        session.selectSubtitle(.embedded("cc"))
        let first = try #require(SeriesSubtitleOffer(session: session, app: app))
        #expect(first.choice.details == ["SDH"])
        #expect(app.showTrackMemory.entry(for: show.rawValue)?.subtitle == nil)
        first.apply(.once, session: session, app: app)
        await play(2)
        #expect(session.rememberedSubtitle == nil)
        #expect(session.episodeSubtitlePick == nil)
        #expect(app.showTrackMemory.entry(for: show.rawValue)?.subtitleDecision == .once)
        first.apply(.saved, session: session, app: app)
        #expect(app.showTrackMemory.entry(for: show.rawValue)?.subtitle == nil)
        engine.snapshot.embeddedSubtitles.append(MediaTrack(id: "cc", kind: .subtitle, label: "English SDH", languageCode: "eng"))
        session.selectSubtitle(.embedded("cc"))
        let saved = try #require(SeriesSubtitleOffer(session: session, app: app))
        saved.apply(.saved, session: session, app: app)
        await play(3)
        #expect(session.subtitleSelection == .embedded("s0"))
        #expect(session.episodeSubtitlePick == nil)
        #expect(session.rememberedSubtitle == TrackChoice(languageCode: "en", details: ["SDH"]))
        engine.snapshot.embeddedSubtitles.append(MediaTrack(id: "late", kind: .subtitle, label: "English SDH", languageCode: "en"))
        #expect(session.subtitleSelection == .embedded("late"))
        session.selectSubtitle(.off)
        engine.snapshot.embeddedSubtitles.removeLast()
        #expect(session.subtitleSelection == .off)
        await play(4)
        #expect(session.rememberedSubtitle?.isOff == true)
        app.updateShowTracks { $0.resetSubtitles(for: show.rawValue) }
        await play(5)
        #expect(session.rememberedSubtitle == nil)
        #expect(session.rememberedAudio?.languageCode == "fr")
        #expect(app.showTrackMemory.entry(for: show.rawValue)?.subtitleDecision == nil)
    }

    @Test func savedChoiceIsProfileScopedAndUsesLanguageNotIndex() async throws {
        let app = AppModel.demo(seed: false)
        let initial = app.currentProfileID
        let show = MediaKey.series(tmdbID: 10).rawValue
        let pick = TrackChoice(languageCode: "eng", details: ["SDH"], index: 2)
        app.updateShowTracks { $0.decide(.saved, choice: pick, for: show) }
        let other = app.addProfile(name: "Sam", symbol: "star", color: 2)
        await app.switchProfile(to: other.id, sync: false)
        #expect(app.showTrackMemory.entry(for: show) == nil)
        await app.switchProfile(to: initial, sync: false)
        let choice = try #require(app.showTrackMemory.entry(for: show)?.subtitle)
        #expect(choice.index == nil)
        #expect(choice.languageCode == "en")
        #expect(choice.details == ["SDH"])
        #expect(TrackChoice(languageCode: "und").seriesRule == nil)
        #expect(TrackChoice(languageCode: "fr", details: ["Forced"]).seriesRule == nil)
        #expect(TrackChoice.off.seriesRule == nil)
    }

    @Test func sdhPreferenceAlsoAppliesToOnlineMatches() {
        func candidate(_ language: String, _ sdh: Bool) -> OnlineSubtitle {
            OnlineSubtitle(site: .podnapisi, source: .url(URL(fileURLWithPath: "/demo"), headers: [:]),
                           language: language, release: sdh ? "SDH" : "Plain", hearingImpaired: sdh)
        }
        let plain = candidate("en", false), sdh = candidate("eng", true), french = candidate("fr", true)
        #expect(AutoSubtitleSearch.best([french, plain, sdh], language: "en", preferSDH: true)?.hearingImpaired == true)
        #expect(AutoSubtitleSearch.best([french, plain], language: "en", preferSDH: true)?.hearingImpaired == false)
    }
}
