@testable import Addons
import Domain
import Foundation
import Testing

@Suite struct NuvioAndStremioCompatTests {
    @Test func nuvioManifestParsesObjectAndArrayFormats() throws {
        let objectJSON = """
        {
          "name": "Community Nuvio",
          "version": "1.2",
          "scrapers": [
            {
              "id": "vidsrc",
              "name": "VidSrc",
              "description": "Direct HLS",
              "supportedTypes": ["movie", "tv"],
              "filename": "providers/vidsrc.js",
              "enabled": true
            }
          ]
        }
        """
        let obj = try JSONDecoder().decode(NuvioRepositoryManifest.self, from: Data(objectJSON.utf8))
        #expect(obj.name == "Community Nuvio")
        #expect(obj.scrapers.count == 1)
        #expect(obj.scrapers[0].supports(mediaType: "series"))
        let resolved = obj.scrapers[0].scriptURL(relativeTo: URL(string: "https://raw.githubusercontent.com/u/r/main/manifest.json")!)
        #expect(resolved?.absoluteString == "https://raw.githubusercontent.com/u/r/main/providers/vidsrc.js")

        let arrayJSON = """
        [
          { "id": "p1", "name": "Provider 1", "filename": "p1.js", "supportedTypes": ["movie"] }
        ]
        """
        let arr = try JSONDecoder().decode(NuvioRepositoryManifest.self, from: Data(arrayJSON.utf8))
        #expect(arr.scrapers.count == 1)
        #expect(arr.scrapers[0].id == "p1")
    }

    @Test func nuvioRuntimeExecutesCommonJSScraperWithCheerioAndCryptoJS() async {
        let script = """
        const cheerio = require('cheerio-without-node-native');
        const CryptoJS = require('crypto-js');

        async function getStreams(tmdbId, mediaType, season, episode) {
          const html = '<div class="list"><a class="item" data-url="https://cdn.example.com/v/' + tmdbId + '.m3u8">1080p Fast</a></div>';
          const $ = cheerio.load(html);
          const hash = CryptoJS.SHA256('bluebox').toString();
          const out = [];
          $('.item').each(function(i, el) {
            out.push({
              name: 'DemoScraper',
              title: $(el).text() + ' ' + hash.slice(0, 6),
              url: $(el).attr('data-url'),
              quality: '1080p',
              headers: { 'Referer': 'https://player.example.com/', 'Origin': 'https://player.example.com' },
              subtitles: [{ id: 'en-1', url: 'https://cdn.example.com/en.vtt', lang: 'en' }]
            });
          });
          return out;
        }
        module.exports = { getStreams };
        """
        let releases = await NuvioRuntime.execute(
            script: script,
            tmdbID: "550",
            mediaType: "movie",
            season: nil,
            episode: nil,
            scraperID: "demo",
            scraperName: "DemoScraper"
        )
        #expect(releases.count == 1)
        let r = releases[0]
        #expect(r.url?.absoluteString == "https://cdn.example.com/v/550.m3u8")
        #expect(r.resolution == "1080p")
        #expect(r.requestHeaders["Referer"] == "https://player.example.com/")
        #expect(r.requestHeaders["Origin"] == "https://player.example.com")
        #expect(r.subtitles.count == 1)
        #expect(r.subtitles[0].lang == "en")
    }

    @Test func stremioURLStripsConfigureAndKeepsLANAndTailscaleHTTP() throws {
        #expect(try AddonURL.base(from: "https://torrentio.strem.fun/sort=seeders/configure").absoluteString
                == "https://torrentio.strem.fun/sort=seeders")
        #expect(try AddonURL.base(from: "http://192.168.1.42:8000/manifest.json").scheme == "http")
        #expect(try AddonURL.base(from: "http://10.0.0.12:3000/manifest.json").scheme == "http")
        #expect(try AddonURL.base(from: "http://100.88.1.5:7000/manifest.json").scheme == "http")
    }

    @Test func stremioParserHandlesNullStreamsSubtitlesVideoHashAndUncachedLabels() throws {
        let nullStreams = try StreamParser.parse(Data("{\"streams\":null}".utf8))
        #expect(nullStreams.releases.isEmpty)

        let payload = """
        {
          "streams": [
            {
              "name": "AIOStreams\\n❌ Uncached 1080p",
              "description": "Movie.2024.1080p.WEB-DL.mkv\\n💾 2.4 GB",
              "url": "https://proxy.example.com/resolve/abc",
              "subtitles": [
                { "id": "sub1", "url": "https://subs.example.com/en.srt", "lang": "eng" }
              ],
              "behaviorHints": {
                "filename": "Movie.2024.1080p.WEB-DL.mkv",
                "videoSize": 2400000000,
                "videoHash": "deadbeef01234567",
                "notWebReady": true,
                "proxyHeaders": {
                  "request": {
                    "Referer": "https://ref.example.com/",
                    "BadVal": 12345
                  }
                }
              }
            }
          ]
        }
        """
        let parsed = try StreamParser.parse(Data(payload.utf8))
        #expect(parsed.releases.count == 1)
        let release = parsed.releases[0]
        #expect(release.cache == .uncached)
        #expect(release.videoHash == "deadbeef01234567")
        #expect(release.notWebReady)
        #expect(release.requestHeaders["Referer"] == "https://ref.example.com/")
        #expect(release.subtitles.count == 1)
        #expect(release.subtitles[0].lang == "eng")
    }

    @Test func stremioSubtitleOnlyAddonPassesValidationAndNumericCatalogOptionsDecode() throws {
        let json = """
        {
          "id": "org.opensubtitles.v3",
          "name": "OpenSubtitles v3",
          "version": "1.0.0",
          "resources": ["subtitles"],
          "types": ["movie", "series"],
          "catalogs": [
            {
              "type": "movie",
              "id": "by-year",
              "name": "By Year",
              "extra": [{ "name": "genre", "isRequired": true, "options": [2025, 2024, "2023"] }]
            }
          ]
        }
        """
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(json.utf8))
        #expect(manifest.offersSubtitles)
        try AddonClient.validate(manifest)
        #expect(manifest.catalogs[0].extra("genre")?.options == ["2025", "2024", "2023"])
    }

    @Test func nuvioRuntimeSupportsBufferTextEncoderFormDataAbortControllerAndNodeFetch() async {
        let script = """
        const nodeFetch = require('node-fetch');
        const { Buffer: Buf } = require('buffer');

        async function getStreams(tmdbId, mediaType) {
          const encoded = new TextEncoder().encode('hello-' + tmdbId);
          const decoded = new TextDecoder().decode(encoded);
          const b64 = Buf.from(decoded, 'utf8').toString('base64');
          const roundtrip = Buffer.from(b64, 'base64').toString('utf8');
          const fd = new FormData();
          fd.append('id', roundtrip);
          const ctrl = new AbortController();
          const hasFetch = typeof nodeFetch === 'function';
          return [{
            name: 'ShimTest',
            title: fd.get('id') + ':' + String(!ctrl.signal.aborted) + ':' + String(hasFetch),
            url: 'https://cdn.example.com/' + roundtrip + '.m3u8',
            quality: '720p'
          }];
        }
        module.exports = { getStreams };
        """
        let releases = await NuvioRuntime.execute(
            script: script, tmdbID: "42", mediaType: "movie", season: nil, episode: nil,
            scraperID: "shim", scraperName: "ShimTest"
        )
        #expect(releases.count == 1)
        #expect(releases[0].title == "hello-42:true:true")
        #expect(releases[0].url?.absoluteString == "https://cdn.example.com/hello-42.m3u8")
    }

    @Test func addonSettingsBuildsConfigureURLForCustomAddon() throws {
        let manifestJSON = """
        {
          "id": "org.example.cfg",
          "name": "Configurable",
          "resources": ["stream"],
          "types": ["movie"],
          "behaviorHints": { "configurable": true }
        }
        """
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(manifestJSON.utf8))
        let base = URL(string: "https://example.com/myconfig")!
        let addon = InstalledAddon.custom(base: base, manifest: manifest)
        #expect(addon.configurable == true)
        var settings = AddonSettings()
        settings.addons = [addon]
        settings.customLinks[addon.id] = base.absoluteString
        #expect(settings.configureURL(for: addon.id)?.absoluteString == "https://example.com/myconfig/configure")
    }
}
