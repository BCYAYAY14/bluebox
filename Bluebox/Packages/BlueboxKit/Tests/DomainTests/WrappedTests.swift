import Domain
import Foundation
import Testing

@Suite struct WrappedTests {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    // MARK: When

    @Test func decemberLeadsWithThisYearAndJanuaryWithLast() {
        #expect(WrappedRules.featuredYear(now: Self.date(2026, 12, 1, 0), calendar: Self.calendar) == 2026)
        #expect(WrappedRules.featuredYear(now: Self.date(2027, 1, 31, 23), calendar: Self.calendar) == 2026)
        #expect(WrappedRules.featuredYear(now: Self.date(2026, 11, 30, 23), calendar: Self.calendar) == nil)
        #expect(WrappedRules.featuredYear(now: Self.date(2027, 2, 1), calendar: Self.calendar) == nil)
        #expect(WrappedRules.pastYear(now: Self.date(2027, 6, 1), calendar: Self.calendar) == 2026)
    }

    // MARK: The face of your year

    func person(_ id: Int, _ name: String) -> CreditPerson { CreditPerson(id: id, name: name, role: "") }

    @Test func topActorIsWhoeverHasTheMostTimeAcrossTitles() {
        let lead = person(1, "Ada Lead"), regular = person(2, "Ben Regular"), star = person(3, "Cy Star")
        let actor = WrappedRules.topActor([
            (name: "Harbor Lights", seconds: 40 * 3600, cast: [star, lead]),
            (name: "Night Shift", seconds: 10 * 3600, cast: [regular, lead]),
            (name: "Tears of Steel", seconds: 2 * 3600, cast: [regular]),
        ])
        #expect(actor?.name == "Ada Lead")
        #expect(actor?.seconds == TimeInterval(50 * 3600))
        #expect(actor?.titles == ["Harbor Lights", "Night Shift"])
    }

    @Test func topActorNeedsTwoTitlesAndTopBilling() {
        // The star of only the top show isn't news; a guest far down the bill doesn't count.
        let star = person(1, "Solo Star")
        let guest = person(99, "Guest")
        let filler = (0..<WrappedRules.billing).map { person(100 + $0, "Filler \($0)") }
        #expect(WrappedRules.topActor([(name: "Only Show", seconds: 3600, cast: [star])]) == nil)
        let actor = WrappedRules.topActor([
            (name: "A", seconds: 3600, cast: filler + [guest]),
            (name: "B", seconds: 3600, cast: [guest]),
        ])
        // The guest is past the billing in A, so only in one title; the fillers are only in A.
        #expect(actor == nil)
    }

    @Test func aPersonListedTwiceInOneTitleCountsOnce() {
        let p = person(1, "Twice")
        let actor = WrappedRules.topActor([
            (name: "A", seconds: 100, cast: [p, p]),
            (name: "B", seconds: 100, cast: [p]),
        ])
        #expect(actor?.seconds == TimeInterval(200))
        #expect(actor?.titles == ["A", "B"])
    }

    // MARK: Clock and comparison

    @Test func clockFindsThePartOfTheDay() {
        var hours = [TimeInterval](repeating: 0, count: 24)
        #expect(WrappedRules.clock(byHour: hours) == nil)
        hours[23] = 3600; hours[1] = 3600; hours[20] = 1800
        #expect(WrappedRules.clock(byHour: hours) == .nightOwl)
        hours[8] = 9000
        #expect(WrappedRules.clock(byHour: hours) == .earlyBird)
        #expect(WrappedRules.peakHour(byHour: hours) == 8)
        // Every hour belongs to exactly one part of the day.
        #expect(WrappedRules.Clock.allCases.flatMap(\.hours).sorted() == Array(0..<24))
    }

    @Test func comparisonsGrowWithTheHours() {
        #expect(WrappedRules.comparison(seconds: 3 * 3600) == .films(2))
        #expect(WrappedRules.comparison(seconds: 1800) == .films(1))
        #expect(WrappedRules.comparison(seconds: 88 * 3600) == .flights(4))
        #expect(WrappedRules.comparison(seconds: 408 * 3600) == .days(17))
        #expect(WrappedRules.comparison(seconds: 1170 * 3600) == .moonTrips(6))
    }

    // MARK: Any year's figures

    @Test func aPastYearIsWorkedOutFromItsOwnRecords() {
        let show = MediaKey.series(tmdbID: 1), film = MediaKey.movie(tmdbID: 10)
        let titles: [MediaKey: WatchStatistics.TitleInfo] = [show: .init(name: "Harbor Lights", genreIDs: [18]),
                                                             film: .init(name: "Tears of Steel", genreIDs: [878])]
        let records = [
            WatchProgress(key: .episode(seriesID: 1, season: 1, episode: 1), position: 3000, duration: 3000, isCompleted: true,
                          updatedAt: Self.date(2025, 3, 4, 22)),
            WatchProgress(key: .episode(seriesID: 1, season: 1, episode: 2), position: 3000, duration: 3000, isCompleted: true,
                          updatedAt: Self.date(2025, 3, 4, 23)),
            WatchProgress(key: film, position: 6000, duration: 6000, isCompleted: true, updatedAt: Self.date(2026, 5, 1)),
        ]
        let y = WatchStatistics.year(2025, records: records, titles: titles, genreNames: [18: "Drama", 878: "Science Fiction"],
                                     calendar: Self.calendar)
        #expect(y.year == 2025)
        #expect(y.seconds == 6000)
        #expect(y.topShow?.name == "Harbor Lights")
        #expect(y.topFilm == nil)  // watched in 2026
        #expect(y.busiestMonth == 3)
        #expect(y.byMonth.count == 12 && y.byHour.count == 24)
        #expect(y.byHour[22] == 3000 && y.byHour[23] == 3000)
        #expect(y.longestBinge?.episodes == 2)
        #expect(Wrapped(figures: y, topActor: nil).hasStory)
    }

    @Test func aStoryNeedsAnHourOrSomethingFinished() {
        let empty = WatchStatistics.Year(year: 2026, seconds: 1200, filmsFinished: 0, episodesFinished: 0, topShows: [], topFilms: [],
                                         topGenres: [], byMonth: Array(repeating: 0, count: 12), byHour: Array(repeating: 0, count: 24),
                                         longestBinge: nil)
        #expect(!Wrapped(figures: empty, topActor: nil).hasStory)
    }

    static func figures(films: Int = 0, episodes: Int = 0, binge: Int? = nil, lateHours: Bool = true,
                        shows: Int = 3, filmsRanked: Int = 0) -> WatchStatistics.Year {
        var hours = [TimeInterval](repeating: 0, count: 24)
        hours[lateHours ? 23 : 9] = 3600
        let showList = (0..<shows).map { WatchStatistics.Ranked(id: "tmdb:tv:\($0)", name: "Show \($0)", seconds: Double(10 - $0) * 3600, count: 1) }
        let filmList = (0..<filmsRanked).map { WatchStatistics.Ranked(id: "tmdb:movie:\($0)", name: "Film \($0)", seconds: 3600, count: 1) }
        return WatchStatistics.Year(year: 2026, seconds: 36000, filmsFinished: films, episodesFinished: episodes,
                                    topShows: showList, topFilms: filmList, topGenres: [], byMonth: Array(repeating: 0, count: 12),
                                    byHour: hours,
                                    longestBinge: binge.map { .init(show: MediaKey(rawValue: "tmdb:tv:0"), name: "Show 0", episodes: $0, day: Date()) })
    }

    @Test func theWatcherTypeIsWhenAndHow() {
        #expect(WrappedRules.watcherType(Self.figures(episodes: 40, binge: 9)) == .init(clock: .nightOwl, habit: .binger))
        #expect(WrappedRules.watcherType(Self.figures(films: 12, episodes: 20, binge: 4, lateHours: false)) == .init(clock: .earlyBird, habit: .cinephile))
        #expect(WrappedRules.watcherType(Self.figures(films: 2, episodes: 30, binge: 3))?.habit == .steady)
        // A binge wins over films: five episodes in a day says more.
        #expect(WrappedRules.watcherType(Self.figures(films: 30, episodes: 10, binge: 5))?.habit == .binger)
        var empty = Self.figures()
        empty = WatchStatistics.Year(year: 2026, seconds: 0, filmsFinished: 0, episodesFinished: 0, topShows: [], topFilms: [], topGenres: [],
                                     byMonth: empty.byMonth, byHour: Array(repeating: 0, count: 24), longestBinge: nil)
        #expect(WrappedRules.watcherType(empty) == nil)
    }

    @Test func aGuessIsSpotOnCloseOrFar() {
        #expect(WrappedRules.verdict(guess: 400, actual: 412) == .spotOn)
        #expect(WrappedRules.verdict(guess: 320, actual: 412) == .close)
        #expect(WrappedRules.verdict(guess: 250, actual: 412) == .far)
        #expect(WrappedRules.verdict(guess: 0, actual: 0) == .spotOn)
    }

    @Test func theGuessOffersTheTopShowAndTwoOthers() throws {
        let choices = try #require(WrappedRules.guessChoices(Self.figures(shows: 5)))
        #expect(choices.count == 3)
        #expect(choices[2026 % 3].name == "Show 0")
        #expect(Set(choices.map(\.name)) == ["Show 0", "Show 1", "Show 2"])
        // Films make up the numbers when there are too few shows.
        #expect(WrappedRules.guessChoices(Self.figures(shows: 1, filmsRanked: 2))?.count == 3)
        #expect(WrappedRules.guessChoices(Self.figures(shows: 2)) == nil)
        #expect(WrappedRules.guessChoices(Self.figures(shows: 0, filmsRanked: 3)) == nil)
    }

    @Test func aKeptWrappedReadsBack() throws {
        let y = WatchStatistics.Year(year: 2025, seconds: 7200, filmsFinished: 1, episodesFinished: 0,
                                     topShows: [], topFilms: [.init(id: "tmdb:movie:10", name: "Tears of Steel", seconds: 7200, count: 1)],
                                     topGenres: [], byMonth: Array(repeating: 600, count: 12), byHour: Array(repeating: 300, count: 24),
                                     longestBinge: nil)
        let w = Wrapped(figures: y, topActor: .init(id: 1, name: "Ada Lead", profile: nil, seconds: 7200, titles: ["A", "B"]))
        #expect(try JSONDecoder().decode(Wrapped.self, from: JSONEncoder().encode(w)) == w)
    }
}
