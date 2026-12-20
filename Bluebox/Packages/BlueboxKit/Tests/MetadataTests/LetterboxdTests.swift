import Domain
import Foundation
@testable import Metadata
import Testing
import TestingSupport

@Suite struct LetterboxdTests {

    // MARK: - Helpers

    private struct StubMetadataProvider: MetadataProvider {
        var searchResults: [String: [Title]] = [:]
        var details: [MediaKey: TitleDetail] = [:]
        var delay: Duration = .zero

        func list(_ list: CatalogList, page: Int) async throws -> Page<Title> {
            Page(items: [], page: 1, totalPages: 1)
        }

        func search(_ query: String, page: Int) async throws -> Page<Title> {
            if delay > .zero { try await Task.sleep(for: delay) }
            let key = query.lowercased()
            return Page(items: searchResults[key] ?? [], page: 1, totalPages: 1)
        }

        func discover(genre: Genre, kind: TitleKind, page: Int) async throws -> Page<Title> {
            Page(items: [], page: 1, totalPages: 1)
        }

        func genres() async throws -> [Genre] { [] }

        func detail(for key: MediaKey) async throws -> TitleDetail {
            if let d = details[key] { return d }
            throw MetadataError.notFound
        }

        func season(_ number: Int, of seriesKey: MediaKey) async throws -> Season {
            throw MetadataError.notFound
        }

        func imageURL(for artwork: Artwork, width: Int) -> URL? { nil }
    }

    private func makeTitle(
        tmdbID: Int,
        name: String,
        year: Int?,
        kind: TitleKind = .movie,
        voteCount: Int = 1000
    ) -> Title {
        let key: MediaKey = kind == .movie ? .movie(tmdbID: tmdbID) : .series(tmdbID: tmdbID)
        let date = year.flatMap { LetterboxdDate.parseYMD("\($0)-06-15") }
        return Title(key: key, kind: kind, name: name, releaseDate: date, voteCount: voteCount)
    }

    /// Builds a minimal stored (method 0) ZIP archive in memory for testing `ZipArchive` integration.
    private func makeStoredZip(files: [(path: String, content: String)]) -> Data {
        var body = Data()
        var centralDir = Data()

        func appendU16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendU32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF))
            d.append(UInt8((v >> 24) & 0xFF))
        }

        for file in files {
            let nameData = Data(file.path.utf8)
            let fileData = Data(file.content.utf8)
            let localOffset = UInt32(body.count)

            // Local file header
            appendU32(&body, 0x0403_4B50)
            appendU16(&body, 20) // version needed
            appendU16(&body, 0)  // flags
            appendU16(&body, 0)  // method: stored
            appendU16(&body, 0)  // mod time
            appendU16(&body, 0)  // mod date
            appendU32(&body, 0)  // crc32 (unused by ZipArchive)
            appendU32(&body, UInt32(fileData.count))
            appendU32(&body, UInt32(fileData.count))
            appendU16(&body, UInt16(nameData.count))
            appendU16(&body, 0)  // extra length
            body.append(nameData)
            body.append(fileData)

            // Central directory header
            appendU32(&centralDir, 0x0201_4B50)
            appendU16(&centralDir, 20)
            appendU16(&centralDir, 20)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0) // method: stored
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU32(&centralDir, 0)
            appendU32(&centralDir, UInt32(fileData.count))
            appendU32(&centralDir, UInt32(fileData.count))
            appendU16(&centralDir, UInt16(nameData.count))
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU32(&centralDir, 0)
            appendU32(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(body.count)
        let cdSize = UInt32(centralDir.count)
        var out = body
        out.append(centralDir)

        // End of central directory
        appendU32(&out, 0x0605_4B50)
        appendU16(&out, 0)
        appendU16(&out, 0)
        appendU16(&out, UInt16(files.count))
        appendU16(&out, UInt16(files.count))
        appendU32(&out, cdSize)
        appendU32(&out, cdOffset)
        appendU16(&out, 0)
        return out
    }

    // MARK: - CSV Quoting & Unicode

    @Test func csvRFC4180QuotingCommasEscapesAndUnicode() {
        let csv = "\u{FEFF}Date,Name,Year,Letterboxd URI\r\n" +
            "2024-03-10,\"The Good, the Bad and the Ugly\",1966,https://boxd.it/29R6\r\n" +
            "2024-04-01,\"He Said \"\"Hello\"\", World\",2020,https://boxd.it/abcd\r\n" +
            "2024-05-12,Amélie,2001,https://boxd.it/2aW8\r\n" +
            "2024-06-18,千と千尋の神隠し,2001,https://boxd.it/2b4m\r\n" +
            "2024-07-02,\"Line One\nLine Two\",2022,https://boxd.it/nl12\r\n"

        let rows = LetterboxdCSV.parse(csv, kind: .watched)
        #expect(rows.count == 5)
        #expect(rows[0].title == "The Good, the Bad and the Ugly")
        #expect(rows[0].year == 1966)
        #expect(rows[0].letterboxdURI == "https://boxd.it/29R6")
        #expect(rows[1].title == "He Said \"Hello\", World")
        #expect(rows[2].title == "Amélie")
        #expect(rows[3].title == "千と千尋の神隠し")
        #expect(rows[4].title == "Line One\nLine Two")
    }

    @Test func diaryAndRatingsCSVParseWatchedDateAndRewatch() {
        let diaryCSV = """
        Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date
        2025-01-15,Dune: Part Two,2024,https://boxd.it/dune2,4.5,Yes,"imax, sci-fi",2025-01-10
        2025-02-01,Parasite,2019,https://boxd.it/para,5.0,,,
        """
        let rows = LetterboxdCSV.parse(diaryCSV, kind: .diary)
        #expect(rows.count == 2)
        #expect(rows[0].title == "Dune: Part Two")
        #expect(rows[0].starRating == 4.5)
        #expect(rows[0].tenPointRating == 9)
        #expect(rows[0].rewatch == true)
        #expect(rows[0].date == LetterboxdDate.parseYMD("2025-01-10"))

        #expect(rows[1].title == "Parasite")
        #expect(rows[1].tenPointRating == 10)
        #expect(rows[1].rewatch == false)
        // Falls back to Date when Watched Date is blank.
        #expect(rows[1].date == LetterboxdDate.parseYMD("2025-02-01"))
    }

    // MARK: - Ratings Conversion

    @Test func ratingsConversionAllHalfStarStepsAndBounds() {
        let expected: [(Double, Int)] = [
            (0.5, 1), (1.0, 2), (1.5, 3), (2.0, 4), (2.5, 5),
            (3.0, 6), (3.5, 7), (4.0, 8), (4.5, 9), (5.0, 10),
        ]
        for (stars, tenPoint) in expected {
            #expect(LetterboxdRating.toTenPointScale(stars) == tenPoint)
        }
        #expect(LetterboxdRating.toTenPointScale(0.0) == nil)
        #expect(LetterboxdRating.toTenPointScale(-0.5) == nil)
        #expect(LetterboxdRating.toTenPointScale(5.5) == nil)
        #expect(LetterboxdRating.toTenPointScale(.nan) == nil)
        #expect(LetterboxdRating.toTenPointScale(.infinity) == nil)
    }

    // MARK: - ZIP Archive Extraction & Consolidation

    @Test func zipExportExtractsStandardCSVsAndIgnoresDeletedAndMacOSX() throws {
        let zip = makeStoredZip(files: [
            ("letterboxd-user-2026/watched.csv", """
            Date,Name,Year,Letterboxd URI
            2024-01-01,Arrival,2016,https://boxd.it/arr
            """),
            ("letterboxd-user-2026/ratings.csv", """
            Date,Name,Year,Letterboxd URI,Rating
            2024-01-02,Arrival,2016,https://boxd.it/arr,4.5
            """),
            ("letterboxd-user-2026/watchlist.csv", """
            Date,Name,Year,Letterboxd URI
            2025-03-01,The Brutalist,2024,https://boxd.it/brut
            """),
            ("letterboxd-user-2026/diary.csv", """
            Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date
            2025-01-05,Arrival,2016,https://boxd.it/arr,5.0,Yes,,2025-01-04
            """),
            ("letterboxd-user-2026/deleted/watched.csv", """
            Date,Name,Year,Letterboxd URI
            2020-01-01,Deleted Film,2000,https://boxd.it/del
            """),
            ("__MACOSX/letterboxd-user-2026/watched.csv", "garbage"),
        ])

        let export = try LetterboxdClient.parseExport(data: zip, fileName: "letterboxd-export.zip")
        #expect(export.watched.count == 1)
        #expect(export.ratings.count == 1)
        #expect(export.watchlist.count == 1)
        #expect(export.diary.count == 1)

        // Consolidated deduplicates Arrival across watched, ratings, and diary.
        let films = export.consolidatedFilms()
        #expect(films.count == 2)
        let arrival = try #require(films.first { $0.title == "Arrival" })
        #expect(arrival.isWatched == true)
        #expect(arrival.isWatchlisted == false)
        // Latest diary watch date & rating win.
        #expect(arrival.watchedDate == LetterboxdDate.parseYMD("2025-01-04"))
        #expect(arrival.rating == 10)

        let brutalist = try #require(films.first { $0.title == "The Brutalist" })
        #expect(brutalist.isWatched == false)
        #expect(brutalist.isWatchlisted == true)
    }

    // MARK: - Year Disambiguation & Matching

    @Test func yearDisambiguationPicksExactRemakeAndRejectsWrongEra() {
        let dune1984 = makeTitle(tmdbID: 841, name: "Dune", year: 1984, voteCount: 3000)
        let dune2021 = makeTitle(tmdbID: 438631, name: "Dune", year: 2021, voteCount: 12000)
        let duneSeries = makeTitle(tmdbID: 90228, name: "Dune", year: 2021, kind: .series, voteCount: 500)

        let match1984 = LetterboxdMatcher.bestMatch(title: "Dune", year: 1984, candidates: [dune2021, dune1984, duneSeries])
        #expect(match1984?.key == .movie(tmdbID: 841))

        let match2021 = LetterboxdMatcher.bestMatch(title: "Dune", year: 2021, candidates: [duneSeries, dune1984, dune2021])
        #expect(match2021?.key == .movie(tmdbID: 438631))

        // Festival premiere year off by 1 still matches.
        let festivalMatch = LetterboxdMatcher.bestMatch(title: "Dune", year: 2020, candidates: [dune1984, dune2021])
        #expect(festivalMatch?.key == .movie(tmdbID: 438631))

        // Completely different era is rejected instead of false-matching.
        let noMatch = LetterboxdMatcher.bestMatch(title: "Dune", year: 1965, candidates: [dune1984, dune2021])
        #expect(noMatch == nil)
    }

    @Test func titleNormalizationHandlesDiacriticsAndAmpersands() {
        let amelie = makeTitle(tmdbID: 194, name: "Amelie", year: 2001)
        let pride = makeTitle(tmdbID: 4348, name: "Pride and Prejudice", year: 2005)

        #expect(LetterboxdMatcher.bestMatch(title: "Amélie", year: 2001, candidates: [amelie])?.key == .movie(tmdbID: 194))
        #expect(LetterboxdMatcher.bestMatch(title: "Pride & Prejudice", year: 2005, candidates: [pride])?.key == .movie(tmdbID: 4348))
    }

    // MARK: - Diary RSS XML Parsing & Fetch

    @Test func diaryRSSParsesFilmsTmdbMovieIdAndSkipsLists() throws {
        let rssXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:letterboxd="https://letterboxd.com" xmlns:tmdb="https://themoviedb.org">
          <channel>
            <title>Letterboxd - cinephile</title>
            <item>
              <title>Anora, 2024 - ★★★★½</title>
              <link>https://letterboxd.com/cinephile/film/anora/</link>
              <pubDate>Mon, 12 Jan 2026 14:30:00 +1300</pubDate>
              <letterboxd:watchedDate>2026-01-11</letterboxd:watchedDate>
              <letterboxd:rewatch>No</letterboxd:rewatch>
              <letterboxd:filmTitle>Anora</letterboxd:filmTitle>
              <letterboxd:filmYear>2024</letterboxd:filmYear>
              <letterboxd:memberRating>4.5</letterboxd:memberRating>
              <tmdb:movieId>1064213</tmdb:movieId>
            </item>
            <item>
              <title>My Top 10 of 2025</title>
              <link>https://letterboxd.com/cinephile/list/top-10-2025/</link>
              <description>A user list without filmTitle</description>
            </item>
            <item>
              <title>In the Mood for Love, 2000 - ★★★★★</title>
              <link>https://letterboxd.com/cinephile/film/in-the-mood-for-love/</link>
              <letterboxd:watchedDate>2026-01-05</letterboxd:watchedDate>
              <letterboxd:rewatch>Yes</letterboxd:rewatch>
              <letterboxd:filmTitle>In the Mood for Love</letterboxd:filmTitle>
              <letterboxd:filmYear>2000</letterboxd:filmYear>
              <letterboxd:memberRating>5.0</letterboxd:memberRating>
              <tmdb:movieId>843</tmdb:movieId>
            </item>
          </channel>
        </rss>
        """

        let items = try LetterboxdClient.parseDiaryRSS(Data(rssXML.utf8))
        #expect(items.count == 2)

        #expect(items[0].filmTitle == "Anora")
        #expect(items[0].filmYear == 2024)
        #expect(items[0].watchedDate == LetterboxdDate.parseYMD("2026-01-11"))
        #expect(items[0].memberRating == 4.5)
        #expect(items[0].tenPointRating == 9)
        #expect(items[0].tmdbMovieID == 1064213)
        #expect(items[0].rewatch == false)

        #expect(items[1].filmTitle == "In the Mood for Love")
        #expect(items[1].filmYear == 2000)
        #expect(items[1].tmdbMovieID == 843)
        #expect(items[1].tenPointRating == 10)
        #expect(items[1].rewatch == true)
    }

    @Test func diaryRSSFetchUsesExpectedURLAndHandles404() async throws {
        let http = FixtureHTTPClient()
        let xml = """
        <rss version="2.0" xmlns:letterboxd="https://letterboxd.com" xmlns:tmdb="https://themoviedb.org">
          <channel>
            <item>
              <letterboxd:filmTitle>Stalker</letterboxd:filmTitle>
              <letterboxd:filmYear>1979</letterboxd:filmYear>
              <letterboxd:watchedDate>2026-02-01</letterboxd:watchedDate>
              <tmdb:movieId>1398</tmdb:movieId>
            </item>
          </channel>
        </rss>
        """
        http.on("/cinephile/rss", .init(status: 200, body: Data(xml.utf8)))
        http.on("/nobody/rss", .init(status: 404))

        let client = LetterboxdClient(http: http, sleep: { _ in })
        let items = try await client.fetchDiaryRSS(username: "https://letterboxd.com/cinephile/")
        #expect(items.count == 1)
        #expect(items[0].tmdbMovieID == 1398)
        #expect(http.requests.first?.url?.absoluteString == "https://letterboxd.com/cinephile/rss/")

        await #expect(throws: LetterboxdError.rssNotFound("nobody")) {
            _ = try await client.fetchDiaryRSS(username: "@nobody")
        }
    }

    @Test func resolveUsesTmdbMovieIdDirectlyWithoutSearch() async throws {
        let anoraTitle = makeTitle(tmdbID: 1064213, name: "Anora", year: 2024)
        let metadata = StubMetadataProvider(
            searchResults: [:],
            details: [.movie(tmdbID: 1064213): TitleDetail(title: anoraTitle)]
        )
        let rssItem = LetterboxdRSSItem(
            filmTitle: "Anora",
            filmYear: 2024,
            watchedDate: LetterboxdDate.parseYMD("2026-01-11"),
            memberRating: 4.5,
            tmdbMovieID: 1064213
        )
        let client = LetterboxdClient(http: FixtureHTTPClient(), sleep: { _ in })
        let result = try await client.resolve(films: [rssItem.asFilm()], using: metadata, delayBetweenRequests: .zero)
        #expect(result.matched.count == 1)
        #expect(result.matched[0].key == .movie(tmdbID: 1064213))
        #expect(result.unmatched.isEmpty)
    }

    // MARK: - Idempotent Merge

    @Test func mergeIsIdempotentAndRespectsNewerLocalRatings() {
        let t1 = makeTitle(tmdbID: 100, name: "Arrival", year: 2016)
        let t2 = makeTitle(tmdbID: 200, name: "The Brutalist", year: 2024)
        let watchDate = LetterboxdDate.parseYMD("2025-01-10")!
        let olderDate = LetterboxdDate.parseYMD("2024-06-01")!
        let newerDate = LetterboxdDate.parseYMD("2026-02-01")!

        let resolved: [LetterboxdResolvedFilm] = [
            LetterboxdResolvedFilm(
                film: LetterboxdFilm(title: "Arrival", year: 2016, isWatched: true, watchedDate: watchDate, rating: 9, ratingDate: watchDate),
                title: t1
            ),
            LetterboxdResolvedFilm(
                film: LetterboxdFilm(title: "The Brutalist", year: 2024, isWatchlisted: true),
                title: t2
            ),
        ]

        // First import into empty library.
        let first = LetterboxdMerge.plan(
            resolved: resolved,
            existingWatched: [],
            existingWatchlist: [],
            existingRatings: [:],
            now: watchDate
        )
        #expect(first.watchedToAdd == [t1.key: watchDate])
        #expect(first.watchlistToAdd == [t2])
        #expect(first.ratingsToSet[t1.key]?.rating == 9)
        #expect(first.alreadyPresentCount == 0)

        // Second identical import after applying first -> zero changes (idempotent).
        let second = LetterboxdMerge.plan(
            resolved: resolved,
            existingWatched: Set(first.watchedToAdd.keys),
            existingWatchlist: Set(first.watchlistToAdd.map(\.key)),
            existingRatings: first.ratingsToSet.mapValues {
                LetterboxdMerge.ExistingRating(rating: $0.rating, updatedAt: $0.date)
            },
            now: watchDate
        )
        #expect(second.isEmpty)
        #expect(second.totalChanges == 0)
        #expect(second.alreadyPresentCount == 2)

        // Newer local rating (8 at 2026-02-01) is preserved against older Letterboxd rating (9 at 2025-01-10).
        let preserveLocal = LetterboxdMerge.plan(
            resolved: [resolved[0]],
            existingWatched: [t1.key],
            existingWatchlist: [],
            existingRatings: [t1.key: LetterboxdMerge.ExistingRating(rating: 8, updatedAt: newerDate)],
            now: newerDate
        )
        #expect(preserveLocal.ratingsToSet.isEmpty)

        // Older local rating (7 at 2024-06-01) is updated by newer Letterboxd rating (9 at 2025-01-10).
        let updateFromImport = LetterboxdMerge.plan(
            resolved: [resolved[0]],
            existingWatched: [t1.key],
            existingWatchlist: [],
            existingRatings: [t1.key: LetterboxdMerge.ExistingRating(rating: 7, updatedAt: olderDate)],
            now: newerDate
        )
        #expect(updateFromImport.ratingsToSet[t1.key]?.rating == 9)
    }

    // MARK: - Unmatched Reporting & Cancellation

    @Test func resolveSeparatesMatchedAndUnmatchedFilms() async throws {
        let arrival = makeTitle(tmdbID: 329865, name: "Arrival", year: 2016)
        let metadata = StubMetadataProvider(searchResults: [
            "arrival": [arrival],
            "nonexistent indie short": [],
        ])
        let films = [
            LetterboxdFilm(title: "Arrival", year: 2016, isWatched: true),
            LetterboxdFilm(title: "Nonexistent Indie Short", year: 1999, isWatched: true),
        ]

        let client = LetterboxdClient(http: FixtureHTTPClient(), sleep: { _ in })
        let result = try await client.resolve(films: films, using: metadata, concurrency: 2, delayBetweenRequests: .zero)
        #expect(result.matched.map(\.key) == [.movie(tmdbID: 329865)])
        #expect(result.unmatched.count == 1)
        #expect(result.unmatched[0].title == "Nonexistent Indie Short")
        #expect(result.unmatched[0].year == 1999)
    }
}
