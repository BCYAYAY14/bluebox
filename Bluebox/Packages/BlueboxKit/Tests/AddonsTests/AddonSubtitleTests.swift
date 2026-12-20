@testable import Addons
import Foundation
import Testing

@Suite struct AddonSubtitleTests {
    @Test func subtitleOnlyManifestIsNeverAskedForStreams() throws {
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(#"""
        {"id":"demo","name":"Captions","types":["movie","series"],
         "resources":[{"name":"subtitles","types":["series"],"idPrefixes":["tt"]}]}
        """#.utf8))
        try AddonClient.validate(manifest)
        let base = URL(string: "https://example.test/app")!
        let addon = InstalledAddon.custom(base: base, manifest: manifest)
        var settings = AddonSettings()
        settings.addons = [addon]
        settings.customLinks[addon.id] = base.absoluteString
        #expect(addon.subtitleTypes == ["series"])
        #expect(settings.resolvedAddons(debridKey: "").isEmpty)
    }

    @Test func onlySendsTheEpisodeIDAndSkipsUnreadableRows() async throws {
        let transport = FakeTransport(["example.test": .init(body: #"""
        {"subtitles":[{"url":"https://captions.test/01.srt","lang":"eng","label":"English SDH"},
        {"url":"file:///local.srt","lang":"eng"},{"url":"http://bad.test/insecure.srt","lang":"eng"},4]}
        """#)])
        let client = AddonClient(transport: transport)
        let request = StreamRequest(imdbID: "tt123", season: 1, episode: 2)
        let found = try await client.subtitles(base: URL(string: "https://example.test/app")!, request: request, timeout: 3)
        #expect(found.count == 1)
        #expect(found.first?.label == "English SDH")
        let url = try #require(transport.requests.first?.url)
        #expect(url.path == "/app/subtitles/series/tt123:1:2.json")
        #expect(url.query == nil)
    }
}
