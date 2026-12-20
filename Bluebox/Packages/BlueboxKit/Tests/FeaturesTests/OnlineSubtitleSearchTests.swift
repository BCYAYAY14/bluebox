import Addons
import Domain
@testable import Features
import Foundation
import Metadata
import Persistence
import Subtitles
import Testing
import TestingSupport

@Suite struct OnlineSubtitleSearchTests {
    private let server = SubtitleProvider(site: .jellyfin)
    private let site = SubtitleProvider(site: .podnapisi)

    private func file(_ release: String, language: String = "en", sdh: Bool = false) -> OnlineSubtitle {
        OnlineSubtitle(site: .podnapisi, source: .url(URL(string: "https://example.test/\(release)")!, headers: [:]),
                       language: language, release: release, hearingImpaired: sdh)
    }

    @Test func lateMatchesAndRetriesLeaveFocusedRowsInPlace() {
        var progress = SubtitleSearchProgress([server, site])
        let first = file("Web"), second = file("BluRay", language: "eng", sdh: true)
        progress.receive(.init(provider: server, results: [first]), release: second.release, languages: ["en"])
        #expect(progress.results == [first])
        #expect(progress.pending == [site])
        progress.receive(.init(provider: site, failure: .offline), release: second.release, languages: ["en"])
        #expect(progress.failures == [site.id: .offline])
        progress.retry(site)
        #expect(progress.pending == [site])
        progress.receive(.init(provider: site, results: [second, first]), release: second.release, languages: ["en"])
        #expect(progress.results == [first, second])
        #expect(progress.failures.isEmpty)
        #expect(progress.filtered(language: "en", filter: "blu", sdh: true) == [second])
    }

    @Test func previewUsesTheCurrentOrNearestLine() {
        let a = SubtitleCue(start: 10, end: 12, text: "First")
        let b = SubtitleCue(start: 20, end: 23, text: "Next")
        let preview = SubtitlePreview(file: file("Web"), url: URL(fileURLWithPath: "/demo.srt"),
                                      timeline: SubtitleTimeline(cues: [a, b]))
        #expect(preview.cue(at: 10) == a)
        #expect(preview.cue(at: 13) == a)
        #expect(preview.cue(at: 19) == b)
        #expect(preview.cue(at: 28) == b)
    }

    @Test func acceptsTextFormatsButRejectsEmptyCuesAndErrorPages() async throws {
        let srt = Data("1\n00:00:01,000 --> 00:00:02,000\nHello".utf8)
        let vtt = Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello".utf8)
        let ass = Data("[Events]\nFormat: Start, End, Text\nDialogue: 0:00:01.00,0:00:02.00,Hello".utf8)
        #expect(try await SubtitlePayload.verifiedFormat(srt, hint: "srt") == "srt")
        #expect(try await SubtitlePayload.verifiedFormat(vtt, hint: "srt") == "vtt")
        #expect(try await SubtitlePayload.verifiedFormat(ass, hint: "srt") == "ass")
        #expect(try await SubtitlePayload.verifiedFormat(ass, hint: "ssa") == "ssa")
        for body in ["", "<html>Sign in</html>", "1\n00:00:01,000 --> 00:00:01,000\nTitle"] {
            let format = try? await SubtitlePayload.verifiedFormat(Data(body.utf8), hint: "srt")
            #expect(format == nil)
        }
    }

    @MainActor @Test func badCachedFileAndOKErrorPageDoNotPoisonRetry() async throws {
        let http = FixtureHTTPClient()
        let app = AppModel(store: try LibraryStore.make(inMemory: true), secrets: MemorySecretStore(),
                           prefs: PreferencesStore(defaults: UserDefaults(suiteName: "captions.\(UUID().uuidString)")!),
                           http: http, forceSample: true)
        app.setSubtitleSite(.podnapisi, enabled: true)
        let name = UUID().uuidString
        let candidate = file(name)
        let body = Data("1\n00:00:01,000 --> 00:00:02,000\nHello".utf8)
        http.on(name, .init(body: Data("<html>Login required</html>".utf8)), .init(body: body), .init(body: body))
        let invalid = try? await app.downloadSubtitle(candidate)
        #expect(invalid == nil)
        let url = try await app.downloadSubtitle(candidate)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("No cues".utf8).write(to: url)
        let replacement = try await app.downloadSubtitle(candidate)
        #expect(try Data(contentsOf: replacement) == body)
        _ = try await app.downloadSubtitle(candidate)
        #expect(http.requests.filter { $0.url?.lastPathComponent == name }.count == 3)
    }

    @MainActor @Test func approvalIsPerProfileAndPerInstallation() async throws {
        let app = AppModel.demo(seed: false)
        let transport = Requests()
        app.addonCatalogClient = AddonClient(transport: transport)
        let key = MediaKey.movie(imdbID: "tt123")
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(
            #"{"id":"test","name":"Test","resources":["subtitles"],"types":["movie"]}"#.utf8))
        let base = URL(string: "https://example.test/app")!
        let addon = InstalledAddon.custom(base: base, manifest: manifest)
        var settings = app.addonSettings
        settings.isEnabled = true
        settings.addons = [addon]
        settings.customLinks[addon.id] = base.absoluteString
        app.setAddonSettings(settings)
        #expect(!app.subtitleProviders(for: key).contains { $0.site == .addon })
        app.allowSubtitleRequests(true, for: addon)
        let provider = try #require(app.subtitleProviders(for: key).first { $0.id == addon.id })
        var answers: [SubtitleReply] = []
        await app.searchSubtitles(for: key, title: "Private", languages: ["en"], providers: [provider]) { answers.append($0) }
        let result = try #require(answers.first?.results.first)
        #expect(result.providerName == addon.name)
        #expect(result.language == "en")
        #expect(result.hearingImpaired)
        #expect(app.canUseSubtitle(result))
        app.allowSubtitleRequests(false, for: addon)
        #expect(!app.canUseSubtitle(result))
        let denied = try? await app.downloadSubtitle(result)
        #expect(denied == nil)
        await app.searchSubtitles(for: key, title: "Private", languages: ["en"], providers: [provider]) { answers.append($0) }
        let received = await transport.received
        #expect(received == ["https://example.test/app/subtitles/movie/tt123.json"])
        #expect(answers.count == 1)
        app.allowSubtitleRequests(true, for: addon)
        settings.customLinks[addon.id] = "https://changed.example.test/app"
        app.setAddonSettings(settings)
        app.allowSubtitleRequests(true, for: addon)
        #expect(!app.canUseSubtitle(result))
        settings.customLinks[addon.id] = base.absoluteString
        app.setAddonSettings(settings)
        app.allowSubtitleRequests(true, for: addon)
        #expect(!app.allowsSubtitleRequests(InstalledAddon.custom(base: base, manifest: manifest)))
        let other = app.addProfile(name: "Sam", symbol: "star.fill", color: 2)
        await app.switchProfile(to: other.id, sync: false)
        #expect(!app.subtitleProviders(for: key).contains { $0.site == .addon })
        app.allowSubtitleRequests(true, for: addon)
        #expect(!app.canUseSubtitle(result))
    }

    private actor Requests: AddonTransport {
        var received: [String] = []

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try #require(request.url)
            received.append(url.absoluteString)
            let body = #"{"subtitles":[{"url":"https://example.test/a.srt","lang":"eng","label":"English SDH"}]}"#
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}
