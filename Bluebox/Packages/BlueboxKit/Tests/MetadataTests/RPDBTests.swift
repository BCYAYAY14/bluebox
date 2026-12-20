import Domain
import Foundation
@testable import Metadata
import Testing
import TestingSupport

@Suite struct RPDBTests {
    private let secretKey = "t1-super-secret-rpdb-key"
    private let standardPoster = URL(string: "https://image.tmdb.org/t/p/w500/matrix.jpg")!

    // MARK: - URL Building

    @Test func buildsIMDbPosterURLFromIMDbMediaKey() {
        let movie = Title(key: .movie(imdbID: "tt0133093"), kind: .movie, name: "The Matrix",
                          poster: Artwork(.poster, path: "/matrix.jpg"))
        let series = Title(key: .series(imdbID: "tt0944947"), kind: .series, name: "Game of Thrones",
                           poster: Artwork(.poster, path: "/got.jpg"))

        let movieURL = RPDBService.posterURL(apiKey: secretKey, key: movie.key, kind: movie.kind)
        let seriesURL = RPDBService.posterURL(apiKey: secretKey, key: series.key, kind: series.kind)

        #expect(movieURL?.absoluteString == "https://api.ratingposterdb.com/\(secretKey)/imdb/poster-default/tt0133093.jpg")
        #expect(seriesURL?.absoluteString == "https://api.ratingposterdb.com/\(secretKey)/imdb/poster-default/tt0944947.jpg")
    }

    @Test func explicitIMDbIDTakesPrecedenceOverTMDBKey() {
        let movie = Title(key: .movie(tmdbID: 603), kind: .movie, name: "The Matrix",
                          poster: Artwork(.poster, path: "/matrix.jpg"))
        let service = RPDBService(apiKey: secretKey, http: FixtureHTTPClient())

        let url = service.posterURL(for: movie, imdbID: "tt0133093")
        #expect(url?.absoluteString == "https://api.ratingposterdb.com/\(secretKey)/imdb/poster-default/tt0133093.jpg")
    }

    @Test func buildsTMDBPosterURLForMovieAndSeries() {
        let movie = Title(key: .movie(tmdbID: 603), kind: .movie, name: "The Matrix",
                          poster: Artwork(.poster, path: "/matrix.jpg"))
        let series = Title(key: .series(tmdbID: 1399), kind: .series, name: "Game of Thrones",
                           poster: Artwork(.poster, path: "/got.jpg"))
        let service = RPDBService(apiKey: secretKey, http: FixtureHTTPClient())

        #expect(service.posterURL(for: movie)?.absoluteString == "https://api.ratingposterdb.com/\(secretKey)/tmdb/poster-default/movie-603.jpg")
        #expect(service.posterURL(for: series)?.absoluteString == "https://api.ratingposterdb.com/\(secretKey)/tmdb/poster-default/series-1399.jpg")
    }

    @Test func returnsNilForBlankKeyOrUnmatchedLocalKey() {
        let movie = Title(key: .movie(imdbID: "tt0133093"), kind: .movie, name: "The Matrix")
        #expect(RPDBService.posterURL(apiKey: "   ", key: movie.key, kind: movie.kind) == nil)

        let local = Title(key: MediaKey(rawValue: "local:deadbeef"), kind: .movie, name: "Home Video")
        #expect(RPDBService.posterURL(apiKey: secretKey, key: local.key, kind: local.kind) == nil)
    }

    // MARK: - HTTP Resolution & Fallback

    @Test func resolvesRPDBPosterOnHTTP200AndCachesAvailability() async {
        let http = FixtureHTTPClient()
        http.on("imdb/poster-default/tt0133093.jpg", .init(status: 200))
        let service = RPDBService(apiKey: secretKey, http: http)
        let movie = Title(key: .movie(imdbID: "tt0133093"), kind: .movie, name: "The Matrix",
                          poster: Artwork(.poster, path: "/matrix.jpg"))

        let first = await service.resolvePosterURL(for: movie, fallback: standardPoster)
        let second = await service.resolvePosterURL(for: movie, fallback: standardPoster)

        #expect(first?.absoluteString == "https://api.ratingposterdb.com/\(secretKey)/imdb/poster-default/tt0133093.jpg")
        #expect(second == first)
        #expect(http.requests.count == 1)
        #expect(http.requests.first?.httpMethod == "HEAD")
    }

    @Test(arguments: [404, 403, 429, 500])
    func fallsBackToStandardPosterOnHTTPError(status: Int) async {
        let http = FixtureHTTPClient()
        http.on("tmdb/poster-default/movie-603.jpg", .init(status: status))
        let service = RPDBService(apiKey: secretKey, http: http)
        let movie = Title(key: .movie(tmdbID: 603), kind: .movie, name: "The Matrix",
                          poster: Artwork(.poster, path: "/matrix.jpg"))

        let resolved = await service.resolvePosterURL(for: movie, fallback: standardPoster)
        #expect(resolved == standardPoster)
    }

    @Test func fallsBackToStandardPosterOnTransportError() async {
        let http = FixtureHTTPClient()
        http.error = URLError(.notConnectedToInternet)
        let service = RPDBService(apiKey: secretKey, http: http)
        let movie = Title(key: .movie(tmdbID: 603), kind: .movie, name: "The Matrix",
                          poster: Artwork(.poster, path: "/matrix.jpg"))

        let resolved = await service.resolvePosterURL(for: movie, fallback: standardPoster)
        #expect(resolved == standardPoster)
    }

    @Test func cachesNotFoundFallbackToAvoidRepeatedRequests() async {
        let http = FixtureHTTPClient()
        http.on("tmdb/poster-default/movie-603.jpg", .init(status: 404))
        let service = RPDBService(apiKey: secretKey, http: http)
        let movie = Title(key: .movie(tmdbID: 603), kind: .movie, name: "The Matrix")

        let first = await service.resolvePosterURL(for: movie, fallback: standardPoster)
        let second = await service.resolvePosterURL(for: movie, fallback: standardPoster)

        #expect(first == standardPoster)
        #expect(second == standardPoster)
        #expect(http.requests.count == 1)
    }

    // MARK: - Key Validation

    @Test func validateKeyHandlesSuccessAndErrorStatuses() async throws {
        let okHTTP = FixtureHTTPClient()
        okHTTP.on("imdb/poster-default/tt0133093.jpg", .init(status: 200))
        try await RPDBService(apiKey: secretKey, http: okHTTP).validateKey()

        let unauthHTTP = FixtureHTTPClient()
        unauthHTTP.on("imdb/poster-default/tt0133093.jpg", .init(status: 403))
        await #expect(throws: MetadataError.unauthorized) {
            try await RPDBService(apiKey: secretKey, http: unauthHTTP).validateKey()
        }

        let limitedHTTP = FixtureHTTPClient()
        limitedHTTP.on("imdb/poster-default/tt0133093.jpg", .init(status: 429))
        await #expect(throws: MetadataError.rateLimited(retryAfter: nil)) {
            try await RPDBService(apiKey: secretKey, http: limitedHTTP).validateKey()
        }

        await #expect(throws: MetadataError.missingCredentials) {
            try await RPDBService(apiKey: "  ", http: FixtureHTTPClient()).validateKey()
        }
    }

    // MARK: - Key Redaction

    @Test func redactsAPIKeyInURLsAndDiagnosticStrings() throws {
        let service = RPDBService(apiKey: secretKey, http: FixtureHTTPClient())
        let rpdbURL = try #require(service.posterURL(for: .movie(imdbID: "tt0133093"), kind: .movie))

        let redactedURL = service.redacted(rpdbURL)
        #expect(!redactedURL.contains(secretKey))
        #expect(redactedURL == "https://api.ratingposterdb.com/<redacted>/imdb/poster-default/tt0133093.jpg")

        let diagnostic = "Failed loading \(rpdbURL.absoluteString) with key=\(secretKey)"
        let redactedLog = service.redacted(diagnostic)
        #expect(!redactedLog.contains(secretKey))
        #expect(redactedLog.contains("https://api.ratingposterdb.com/<redacted>/imdb/poster-default/tt0133093.jpg"))
        #expect(redactedLog.contains("key=<redacted>"))

        // Non-RPDB URLs are left intact.
        #expect(RPDBService.redact(url: standardPoster) == standardPoster.absoluteString)
    }

    // MARK: - Security: Title.poster & Standard imageURL Untouched

    @Test func titlePosterAndMetadataImageURLRemainUntouched() async {
        let originalPoster = Artwork(.poster, path: "/matrix.jpg")
        let movie = Title(key: .movie(tmdbID: 603), kind: .movie, name: "The Matrix",
                          voteAverage: 8.7, poster: originalPoster)
        let http = FixtureHTTPClient()
        http.on("tmdb/poster-default/movie-603.jpg", .init(status: 200))
        let rpdb = RPDBService(apiKey: secretKey, http: http)

        let resolved = await rpdb.resolvePosterURL(for: movie, fallback: standardPoster)
        #expect(resolved?.host == RPDBService.host)

        // Title.poster must never be mutated with an RPDB URL.
        #expect(movie.poster == originalPoster)
        #expect(movie.poster?.path.contains(RPDBService.host) == false)
        #expect(movie.poster?.path.contains(secretKey) == false)

        // Standard MetadataProvider.imageURL must never emit RPDB URLs or keys.
        let tmdb = TMDBService(credential: .readAccessToken("tok"), http: FixtureHTTPClient())
        let tmdbImageURL = tmdb.imageURL(for: originalPoster, width: 400)
        #expect(tmdbImageURL?.host == "image.tmdb.org")
        #expect(tmdbImageURL?.absoluteString.contains(secretKey) == false)
    }

    @Test func posterBadgeModeRoundTripsCodable() throws {
        for mode in PosterBadgeMode.allCases {
            let data = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(PosterBadgeMode.self, from: data)
            #expect(decoded == mode)
            #expect(!mode.title.isEmpty)
        }
    }
}
