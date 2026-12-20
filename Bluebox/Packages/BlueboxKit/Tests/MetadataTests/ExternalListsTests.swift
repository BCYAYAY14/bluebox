import Domain
import Foundation
@testable import Metadata
import Persistence
@testable import Sync
import Testing
import TestingSupport

@Suite struct ExternalListsTests {
    // MARK: - MDBList URL & ID Parsing

    @Test func parsesMDBListURLsNumericIDsAndShorthand() {
        #expect(MDBListReference.parse("12345") == .id(12345))
        #expect(MDBListReference.parse("  98765  ") == .id(98765))
        #expect(MDBListReference.parse("https://mdblist.com/lists/4242") == .id(4242))
        #expect(MDBListReference.parse("https://api.mdblist.com/lists/4242/items") == .id(4242))
        #expect(MDBListReference.parse("https://mdblist.com/lists/garycrawfordgc/latest-releases") ==
            .userSlug(username: "garycrawfordgc", slug: "latest-releases"))
        #expect(MDBListReference.parse("https://www.mdblist.com/lists/gary/top-scifi/json") ==
            .userSlug(username: "gary", slug: "top-scifi"))
        #expect(MDBListReference.parse("mdblist.com/lists/cinephile/noir-classics") ==
            .userSlug(username: "cinephile", slug: "noir-classics"))
        #expect(MDBListReference.parse("cinephile/noir-classics") ==
            .userSlug(username: "cinephile", slug: "noir-classics"))

        // Reject invalid / unrelated inputs
        #expect(MDBListReference.parse("") == nil)
        #expect(MDBListReference.parse("   ") == nil)
        #expect(MDBListReference.parse("0") == nil)
        #expect(MDBListReference.parse("https://example.com/lists/user/slug") == nil)
        #expect(MDBListReference.parse("https://mdblist.com/movies/tt0133093") == nil)
        #expect(MDBListReference.parse("https://mdblist.com/lists/only-one-segment") == nil)
    }

    // MARK: - MDBList JSON Decoding

    @Test func decodesMDBListSummariesAndGroupedV2Items() throws {
        let summariesJSON = """
        [
            {
                "id": 4201,
                "name": "Top Sci-Fi 2026",
                "slug": "top-scifi-2026",
                "user_name": "gary",
                "description": "Curated sci-fi",
                "items": 48,
                "likes": 312,
                "dynamic": true,
                "mediatype": "movie"
            }
        ]
        """
        let summaries = try MDBListClient.decodeListSummaries(from: Data(summariesJSON.utf8))
        #expect(summaries.count == 1)
        #expect(summaries[0].numericID == 4201)
        #expect(summaries[0].name == "Top Sci-Fi 2026")
        #expect(summaries[0].owner == "gary")
        #expect(summaries[0].itemCount == 48)
        #expect(summaries[0].isDynamic == true)
        #expect(summaries[0].reference == .id(4201))

        let groupedJSON = """
        {
            "movies": [
                {
                    "id": 603,
                    "rank": 2,
                    "title": "The Matrix",
                    "release_year": 1999,
                    "imdb_id": "tt0133093",
                    "mediatype": "movie",
                    "certification": "R"
                }
            ],
            "shows": [
                {
                    "id": 1396,
                    "rank": 1,
                    "title": "Breaking Bad",
                    "release_year": 2008,
                    "imdb_id": "tt0903747",
                    "mediatype": "show",
                    "certification": "TV-MA"
                }
            ]
        }
        """
        let items = try MDBListClient.decodeListItems(from: Data(groupedJSON.utf8))
        #expect(items.count == 2)
        // Sorted by rank across movies and shows
        #expect(items[0].title == "Breaking Bad")
        #expect(items[0].kind == .series)
        #expect(items[0].toTitle(preferTMDB: true)?.key == .series(tmdbID: 1396))
        #expect(items[0].toTitle(preferTMDB: false)?.key == .series(imdbID: "tt0903747"))
        #expect(items[1].title == "The Matrix")
        #expect(items[1].kind == .movie)
        #expect(items[1].certification == "R")
    }

    @Test func decodesMDBListPublicJSONArrayAndFetchesWithoutAPIKey() async throws {
        let publicJSON = """
        [
            {
                "id": 129,
                "imdb_id": "tt0245429",
                "title": "Spirited Away",
                "release_year": 2001,
                "mediatype": "movie",
                "certification": "PG",
                "genre": [16, 10751]
            },
            {
                "title": "Unmatched Entry",
                "mediatype": "movie"
            }
        ]
        """
        let http = FixtureHTTPClient()
        http.on("lists/studio/ghibli/json", .init(body: Data(publicJSON.utf8)))
        let client = MDBListClient(apiKey: nil, http: http)

        let ref = try #require(MDBListReference.parse("https://mdblist.com/lists/studio/ghibli"))
        let titles = try await client.resolvedTitles(for: ref, preferTMDB: true)

        #expect(titles.count == 1)
        #expect(titles[0].key == .movie(tmdbID: 129))
        #expect(titles[0].name == "Spirited Away")
        #expect(titles[0].year == 2001)
    }

    // MARK: - Trakt User & Liked Lists Decoding & Fetching

    @Test func decodesAndFetchesTraktUserLikedListsAndItems() async throws {
        let userListsJSON = """
        [
            {
                "name": "Weekend Noir",
                "description": "Classic noir films",
                "privacy": "private",
                "item_count": 14,
                "likes": 0,
                "ids": { "trakt": 1001, "slug": "weekend-noir" },
                "user": { "username": "alice", "ids": { "slug": "alice" } }
            }
        ]
        """
        let likedListsJSON = """
        [
            {
                "liked_at": "2026-10-01T12:00:00.000Z",
                "type": "list",
                "list": {
                    "name": "Oscar Best Picture Winners",
                    "description": "Every winner",
                    "privacy": "public",
                    "item_count": 96,
                    "likes": 850,
                    "ids": { "trakt": 2002, "slug": "oscar-winners" },
                    "user": { "username": "academyfan", "ids": { "slug": "academyfan" } }
                }
            }
        ]
        """
        let listItemsJSON = """
        [
            {
                "rank": 1,
                "type": "movie",
                "movie": {
                    "title": "Chinatown",
                    "year": 1974,
                    "ids": { "trakt": 700, "imdb": "tt0071315", "tmdb": 829 }
                }
            },
            {
                "rank": 2,
                "type": "show",
                "show": {
                    "title": "True Detective",
                    "year": 2014,
                    "ids": { "trakt": 701, "imdb": "tt2356777", "tmdb": 46648 }
                }
            },
            {
                "rank": 3,
                "type": "person"
            }
        ]
        """

        let http = FixtureHTTPClient()
        http.on("users/me/lists", .init(body: Data(userListsJSON.utf8)))
        http.on("users/likes/lists", .init(body: Data(likedListsJSON.utf8)))
        http.on("users/academyfan/lists/oscar-winners/items", .init(body: Data(listItemsJSON.utf8)))

        let secrets = MemorySecretStore()
        let token = TraktTokens(
            accessToken: "trakt-access-token",
            refreshToken: "trakt-refresh-token",
            expiresAt: Date().addingTimeInterval(3600),
            username: "alice"
        )
        let encodedToken = String(decoding: try JSONEncoder().encode(token), as: UTF8.self)
        try secrets.write(encodedToken, for: SecretAccount.traktTokens)

        let config = try #require(TraktConfig(clientID: "cid", clientSecret: "csec"))
        let client = TraktClient(config: config, http: http, secrets: secrets)

        let own = try await client.userLists()
        #expect(own.count == 1)
        #expect(own[0].id == "alice/weekend-noir")
        #expect(own[0].isLiked == false)
        #expect(own[0].itemCount == 14)

        let liked = try await client.likedLists()
        #expect(liked.count == 1)
        #expect(liked[0].id == "academyfan/oscar-winners")
        #expect(liked[0].isLiked == true)
        #expect(liked[0].owner == "academyfan")

        let items = try await client.listItems(user: "academyfan", listID: "oscar-winners")
        #expect(items.count == 2)
        #expect(items[0].toTitle(preferTMDB: true)?.key == .movie(tmdbID: 829))
        #expect(items[1].toTitle(preferTMDB: false)?.key == .series(imdbID: "tt2356777"))
    }

    // MARK: - Maturity Filter Enforcement

    @Test func enforcesMaturityContentFilterOnExternalListItems() async throws {
        let mixedJSON = """
        [
            {
                "id": 129,
                "imdb_id": "tt0245429",
                "title": "Spirited Away",
                "release_year": 2001,
                "mediatype": "movie",
                "certification": "PG",
                "genre": [16, 10751]
            },
            {
                "id": 603,
                "imdb_id": "tt0133093",
                "title": "The Matrix",
                "release_year": 1999,
                "mediatype": "movie",
                "certification": "R",
                "genre": [28, 878]
            },
            {
                "id": 550,
                "imdb_id": "tt0137523",
                "title": "Unrated Drama",
                "release_year": 1999,
                "mediatype": "movie",
                "genre": [18]
            }
        ]
        """
        let http = FixtureHTTPClient()
        http.on("lists/curator/mixed/json", .init(body: Data(mixedJSON.utf8)))
        let client = MDBListClient(apiKey: nil, http: http)
        let ref = MDBListReference.userSlug(username: "curator", slug: "mixed")

        let cache = CachedMetadataProvider(SampleMetadataProvider())
        // Kids profile: max 7+, family-only when unrated
        cache.contentFilter = ContentFilter(maximum: .age7, familyOnlyWhenUnrated: true, blocksUnrated: true)

        let kidsTitles = try await client.resolvedTitles(for: ref, preferTMDB: true, cache: cache)
        #expect(kidsTitles.map(\.name) == ["Spirited Away"])

        // 13+ profile (allows unrated rows): excludes R ("The Matrix"), keeps PG & unrated
        cache.contentFilter = ContentFilter(maximum: .age13, familyOnlyWhenUnrated: false, blocksUnrated: false)
        let teenTitles = try await client.resolvedTitles(for: ref, preferTMDB: true, cache: cache)
        #expect(teenTitles.map(\.name) == ["Spirited Away", "Unrated Drama"])
    }

    // MARK: - Caching

    @Test func cachesExternalListFetchesViaCachedMetadataProvider() async throws {
        let json = """
        [
            {
                "id": 603,
                "imdb_id": "tt0133093",
                "title": "The Matrix",
                "release_year": 1999,
                "mediatype": "movie"
            }
        ]
        """
        let http = FixtureHTTPClient()
        http.on("lists/1234/items", .init(body: Data(json.utf8)))
        let client = MDBListClient(apiKey: "test-key", http: http)
        let cache = CachedMetadataProvider(SampleMetadataProvider())
        let ref = MDBListReference.id(1234)

        let first = try await client.resolvedTitles(for: ref, limit: 20, preferTMDB: true, cache: cache)
        let second = try await client.resolvedTitles(for: ref, limit: 20, preferTMDB: true, cache: cache)

        #expect(first == second)
        #expect(first.count == 1)
        #expect(http.requests.count == 1)
    }

    // MARK: - HomeRowConfig Reconciliation

    @Test func reconcilesHomeLayoutWithMDBListAndTraktRows() {
        let mdbRow = HomeRowID.mdblist(id: "gary/latest-releases")
        let traktRow = HomeRowID.traktList(id: "academyfan/oscar-winners")
        let newTraktRow = HomeRowID.traktList(id: "alice/weekend-noir")

        var layout = HomeLayoutConfig.defaultConfig().reconciled(
            availableExternalLists: [mdbRow, traktRow]
        )
        #expect(layout.rows.suffix(2).map(\.id) == [mdbRow, traktRow])

        // Customize order, visibility, and title
        layout.moveRow(id: mdbRow, to: .myList)
        layout.setCustomTitle("Friday Releases", for: mdbRow)
        layout.setVisible(false, for: traktRow)

        // Reconcile after unpinning `traktRow` and pinning `newTraktRow`
        let next = layout.reconciled(availableExternalLists: [mdbRow, newTraktRow])
        #expect(next.descriptor(for: traktRow) == nil)
        #expect(next.descriptor(for: mdbRow)?.trimmedCustomTitle == "Friday Releases")
        #expect(next.rows.last?.id == newTraktRow)
        #expect(next.isVisible(newTraktRow) == true)
        #expect(mdbRow.kindBadge == "MDBList")
        #expect(traktRow.kindBadge == "Trakt")
    }
}
