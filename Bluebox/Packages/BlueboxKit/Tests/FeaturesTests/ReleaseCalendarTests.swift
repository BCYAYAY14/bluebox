import Domain
@testable import Features
import Foundation
import Testing

@Suite struct ReleaseCalendarTests {
    // MARK: - Fixtures

    private static func utcCalendar(firstWeekday: Int = 1) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = firstWeekday
        return cal
    }

    private static func calendar(timeZoneID: String, firstWeekday: Int = 1) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: timeZoneID)!
        cal.firstWeekday = firstWeekday
        return cal
    }

    private static func iso(_ string: String) -> Date {
        ISO8601DateFormatter().date(from: string)!
    }

    private static func makeEpisodeItem(
        seriesID: Int,
        seriesName: String,
        season: Int,
        episode: Int,
        episodeName: String,
        overview: String = "",
        date: Date,
        isYours: Bool = true
    ) -> ComingSoonItem {
        let seriesKey = MediaKey.series(tmdbID: seriesID)
        let title = Title(key: seriesKey, kind: .series, name: seriesName, overview: "Series overview")
        let ep = Episode(
            key: seriesKey.episode(season: season, episode: episode)!,
            seasonNumber: season,
            number: episode,
            name: episodeName,
            overview: overview,
            airDate: date
        )
        return ComingSoonItem(title: title, kind: .episode(ep), date: date, isYours: isYours)
    }

    private static func makeMovieItem(
        movieID: Int,
        name: String,
        overview: String = "",
        date: Date,
        isYours: Bool = true
    ) -> ComingSoonItem {
        let title = Title(key: .movie(tmdbID: movieID), kind: .movie, name: name, overview: overview, releaseDate: date)
        return ComingSoonItem(title: title, kind: .movie, date: date, isYours: isYours)
    }

    // MARK: - Date Bucketing & Indicators

    @Test func bucketsReleasesByDayAndSortsDeterministically() {
        let cal = Self.utcCalendar()
        let day1Morning = Self.iso("2026-10-30T08:00:00Z")
        let day1Evening = Self.iso("2026-10-30T21:00:00Z")
        let day2 = Self.iso("2026-10-31T12:00:00Z")

        let generalMovie = Self.makeMovieItem(movieID: 10, name: "Alpha Film", date: day1Morning, isYours: false)
        let yourMovie = Self.makeMovieItem(movieID: 11, name: "Zeta Film", date: day1Evening, isYours: true)
        let yourEpisodeB = Self.makeEpisodeItem(seriesID: 20, seriesName: "Beta Show", season: 2, episode: 1, episodeName: "Return", date: day1Evening, isYours: true)
        let yourEpisodeA = Self.makeEpisodeItem(seriesID: 21, seriesName: "Apex Show", season: 1, episode: 4, episodeName: "Spark", date: day1Morning, isYours: true)
        let nextDayMovie = Self.makeMovieItem(movieID: 12, name: "Halloween Special", date: day2, isYours: true)

        let buckets = ReleaseCalendarModel.bucket(
            [generalMovie, yourMovie, yourEpisodeB, yourEpisodeA, nextDayMovie],
            calendar: cal
        )

        let oct30 = CalendarDay(year: 2026, month: 10, day: 30)
        let oct31 = CalendarDay(year: 2026, month: 10, day: 31)

        #expect(buckets.keys.count == 2)
        // Within Oct 30: yours first, episodes before movies, alphabetical by title name.
        #expect(buckets[oct30]?.map(\.title.name) == ["Apex Show", "Beta Show", "Zeta Film", "Alpha Film"])
        #expect(buckets[oct31]?.map(\.title.name) == ["Halloween Special"])

        let oct30Indicators = ReleaseCalendarModel.indicators(for: buckets[oct30] ?? [])
        #expect(oct30Indicators == .init(episodeCount: 2, movieCount: 2))
        #expect(oct30Indicators.hasEpisodes && oct30Indicators.hasMovies && oct30Indicators.totalCount == 4)

        let oct31Indicators = ReleaseCalendarModel.indicators(for: buckets[oct31] ?? [])
        #expect(oct31Indicators == .init(episodeCount: 0, movieCount: 1))
        #expect(!oct31Indicators.hasEpisodes && oct31Indicators.hasMovies)
    }

    @Test func nextReleaseDayFindsEarliestOnOrAfterReference() {
        let cal = Self.utcCalendar()
        let past = Self.makeMovieItem(movieID: 1, name: "Past", date: Self.iso("2026-10-10T12:00:00Z"))
        let futureLate = Self.makeMovieItem(movieID: 2, name: "Later", date: Self.iso("2026-11-05T12:00:00Z"))
        let futureSoon = Self.makeMovieItem(movieID: 3, name: "Soon", date: Self.iso("2026-10-25T12:00:00Z"))
        let buckets = ReleaseCalendarModel.bucket([past, futureLate, futureSoon], calendar: cal)

        let next = ReleaseCalendarModel.nextReleaseDay(in: buckets, from: Self.iso("2026-10-20T00:00:00Z"), calendar: cal)
        #expect(next == CalendarDay(year: 2026, month: 10, day: 25))

        let none = ReleaseCalendarModel.nextReleaseDay(in: buckets, from: Self.iso("2026-12-01T00:00:00Z"), calendar: cal)
        #expect(none == nil)
    }

    // MARK: - Timezones & Calendar Grid Math

    @Test func timezoneAwareBucketingSplitsMidnightBoundariesCorrectly() {
        // 2026-10-30 23:30 UTC is Oct 30 in UTC/Los Angeles, but Oct 31 in Tokyo (+09:00).
        let lateUTC = Self.iso("2026-10-30T23:30:00Z")
        let itemLate = Self.makeMovieItem(movieID: 100, name: "Late Night Premiere", date: lateUTC)

        let utcBuckets = ReleaseCalendarModel.bucket([itemLate], calendar: Self.utcCalendar())
        let tokyoBuckets = ReleaseCalendarModel.bucket([itemLate], calendar: Self.calendar(timeZoneID: "Asia/Tokyo"))
        let laBuckets = ReleaseCalendarModel.bucket([itemLate], calendar: Self.calendar(timeZoneID: "America/Los_Angeles"))

        #expect(utcBuckets[CalendarDay(year: 2026, month: 10, day: 30)]?.count == 1)
        #expect(tokyoBuckets[CalendarDay(year: 2026, month: 10, day: 31)]?.count == 1)
        #expect(laBuckets[CalendarDay(year: 2026, month: 10, day: 30)]?.count == 1)

        // 2026-10-30 01:30 UTC is Oct 29 in New York (-04:00 EDT), Oct 30 in UTC.
        let earlyUTC = Self.iso("2026-10-30T01:30:00Z")
        let itemEarly = Self.makeMovieItem(movieID: 101, name: "Early Bird", date: earlyUTC)
        let nyBuckets = ReleaseCalendarModel.bucket([itemEarly], calendar: Self.calendar(timeZoneID: "America/New_York"))
        #expect(nyBuckets[CalendarDay(year: 2026, month: 10, day: 29)]?.count == 1)
    }

    @Test func monthGridRespectsFirstWeekdayAndLeapYears() {
        // October 2026 starts on Thursday (weekday = 5).
        let oct2026 = Self.iso("2026-10-15T12:00:00Z")

        let sundayGrid = ReleaseCalendarModel.monthGrid(containing: oct2026, calendar: Self.utcCalendar(firstWeekday: 1))
        #expect(sundayGrid.count == 35)
        #expect(sundayGrid.first == CalendarDay(year: 2026, month: 9, day: 27))
        #expect(sundayGrid.last == CalendarDay(year: 2026, month: 10, day: 31))

        let mondayGrid = ReleaseCalendarModel.monthGrid(containing: oct2026, calendar: Self.utcCalendar(firstWeekday: 2))
        #expect(mondayGrid.count == 35)
        #expect(mondayGrid.first == CalendarDay(year: 2026, month: 9, day: 28))
        #expect(mondayGrid.last == CalendarDay(year: 2026, month: 11, day: 1))

        // Leap year Feb 2028 has 29 days.
        let feb2028 = Self.iso("2028-02-10T12:00:00Z")
        let leapGrid = ReleaseCalendarModel.monthGrid(containing: feb2028, calendar: Self.utcCalendar(firstWeekday: 1))
        #expect(leapGrid.count % 7 == 0)
        #expect(leapGrid.contains(CalendarDay(year: 2028, month: 2, day: 29)))
    }

    @Test func weekDaysSevenDayStripAndPeriodShifting() {
        let cal = Self.utcCalendar(firstWeekday: 2) // Monday-first
        let thu = Self.iso("2026-10-29T12:00:00Z") // Thursday

        let week = ReleaseCalendarModel.weekDays(containing: thu, calendar: cal)
        #expect(week.count == 7)
        #expect(week.first == CalendarDay(year: 2026, month: 10, day: 26))
        #expect(week.last == CalendarDay(year: 2026, month: 11, day: 1))

        let strip = ReleaseCalendarModel.sevenDayStrip(startingFrom: thu, calendar: cal)
        #expect(strip.count == 7)
        #expect(strip.first == CalendarDay(year: 2026, month: 10, day: 29))
        #expect(strip.last == CalendarDay(year: 2026, month: 11, day: 4))

        let nextMonth = ReleaseCalendarModel.shift(thu, by: 1, scope: .month, calendar: cal)
        #expect(CalendarDay(date: nextMonth, calendar: cal) == CalendarDay(year: 2026, month: 11, day: 29))

        let prevWeek = ReleaseCalendarModel.shift(thu, by: -1, scope: .week, calendar: cal)
        #expect(CalendarDay(date: prevWeek, calendar: cal) == CalendarDay(year: 2026, month: 10, day: 22))
    }

    // MARK: - RFC 5545 Escaping & Line Folding

    @Test func rfc5545EscapesBackslashesCommasSemicolonsAndNewlines() {
        let raw = "Part 1: A\\B, C; D\r\nLine 2\rLine 3\nLine 4"
        let escaped = CalendarICSExporter.escapeText(raw)
        #expect(escaped == #"Part 1: A\\B\, C\; D\nLine 2\nLine 3\nLine 4"#)
    }

    @Test func rfc5545LineFoldingEnforces75OctetLimitAndPreservesUTF8() {
        // Short line stays unfolded.
        let short = "SUMMARY:Dune"
        #expect(CalendarICSExporter.foldLine(short) == short)

        // Long ASCII line folds into <= 75-octet segments and unfolds cleanly.
        let longASCII = "DESCRIPTION:" + String(repeating: "a", count: 180)
        let foldedASCII = CalendarICSExporter.foldLine(longASCII)
        let asciiLines = foldedASCII.components(separatedBy: "\r\n")
        #expect(asciiLines.count == 3)
        for line in asciiLines {
            #expect(line.utf8.count <= 75)
        }
        #expect(foldedASCII.replacingOccurrences(of: "\r\n ", with: "") == longASCII)

        // Multi-byte UTF-8 (Japanese + emoji) never splits mid-scalar and unfolds cleanly.
        let longUTF8 = "SUMMARY:" + String(repeating: "進撃の巨人🎬", count: 15)
        let foldedUTF8 = CalendarICSExporter.foldLine(longUTF8)
        let utf8Lines = foldedUTF8.components(separatedBy: "\r\n")
        #expect(utf8Lines.count > 1)
        for line in utf8Lines {
            #expect(line.utf8.count <= 75)
        }
        #expect(foldedUTF8.replacingOccurrences(of: "\r\n ", with: "") == longUTF8)
    }

    // MARK: - Deterministic UIDs & Full ICS Export

    @Test func deterministicUIDsMatchFormatAndDistinguishMediaAndDate() {
        let cal = Self.utcCalendar()
        let date1 = Self.iso("2026-10-30T12:00:00Z")
        let date2 = Self.iso("2026-11-06T12:00:00Z")

        let ep1 = Self.makeEpisodeItem(seriesID: 1399, seriesName: "Severance", season: 3, episode: 1, episodeName: "Hello", date: date1)
        let ep2 = Self.makeEpisodeItem(seriesID: 1399, seriesName: "Severance", season: 3, episode: 2, episodeName: "Again", date: date2)
        let movie = Self.makeMovieItem(movieID: 693134, name: "Dune: Messiah", date: date1)

        let uid1 = CalendarICSExporter.uid(for: ep1, calendar: cal)
        let uid1Repeat = CalendarICSExporter.uid(for: ep1, calendar: cal)
        let uid2 = CalendarICSExporter.uid(for: ep2, calendar: cal)
        let movieUID = CalendarICSExporter.uid(for: movie, calendar: cal)

        #expect(uid1 == uid1Repeat)
        #expect(uid1 == "bluebox-tmdb-tv-1399-s3e1-20261030@bluebox.app")
        #expect(uid2 == "bluebox-tmdb-tv-1399-s3e2-20261106@bluebox.app")
        #expect(movieUID == "bluebox-tmdb-movie-693134-20261030@bluebox.app")
        #expect(uid1 != uid2)
        #expect(uid1 != movieUID)
    }

    @Test func icsExportProducesValidRFC5545DocumentWithYearEndRollover() {
        let cal = Self.utcCalendar()
        let stamp = Self.iso("2026-12-13T11:00:00Z")
        let nye = Self.iso("2026-12-31T18:00:00Z")

        let ep = Self.makeEpisodeItem(
            seriesID: 42,
            seriesName: "Dark, Cold; Night",
            season: 2,
            episode: 10,
            episodeName: "Finale",
            overview: "Line one\nLine two, with; punctuation & a very long synopsis that definitely exceeds seventy-five UTF-8 octets to verify folding.",
            date: nye
        )
        let movie = Self.makeMovieItem(
            movieID: 99,
            name: "Midnight Horizon",
            overview: "A new year premiere.",
            date: nye
        )

        let ics = CalendarICSExporter.export(items: [ep, movie], calendar: cal, generatedAt: stamp)

        // CRLF line endings everywhere (`\r\n` is 1 Swift Character, 2 UTF-8 bytes).
        #expect(ics.utf8.suffix(2).elementsEqual("\r\n".utf8))
        let physicalLines = String(ics.dropLast(1)).components(separatedBy: "\r\n")
        #expect(physicalLines.first == "BEGIN:VCALENDAR")
        #expect(physicalLines.last == "END:VCALENDAR")
        for line in physicalLines {
            #expect(!line.contains("\n") && !line.contains("\r"))
            #expect(line.utf8.count <= 75)
        }

        // Unfold to check logical properties.
        let unfolded = ics.replacingOccurrences(of: "\r\n ", with: "")
        #expect(unfolded.contains("VERSION:2.0\r\n"))
        #expect(unfolded.contains("PRODID:-//Bluebox//Release Calendar//EN\r\n"))
        #expect(unfolded.contains("DTSTAMP:20261213T110000Z\r\n"))
        #expect(unfolded.contains("UID:bluebox-tmdb-tv-42-s2e10-20261231@bluebox.app\r\n"))
        #expect(unfolded.contains("UID:bluebox-tmdb-movie-99-20261231@bluebox.app\r\n"))
        // Year-end rollover: DTSTART 20261231 -> exclusive DTEND 20270101.
        #expect(unfolded.contains("DTSTART;VALUE=DATE:20261231\r\n"))
        #expect(unfolded.contains("DTEND;VALUE=DATE:20270101\r\n"))
        #expect(unfolded.contains(#"SUMMARY:Dark\, Cold\; Night · S2·E10 · Finale"#))
        #expect(unfolded.contains(#"DESCRIPTION:Line one\nLine two\, with\; punctuation"#))
        #expect(unfolded.contains("CATEGORIES:TV Episode\r\n"))
        #expect(unfolded.contains("CATEGORIES:Movie\r\n"))
        #expect(unfolded.contains("TRANSP:TRANSPARENT\r\n"))

        // Re-exporting produces byte-identical output for the same generatedAt.
        let secondExport = CalendarICSExporter.export(items: [ep, movie], calendar: cal, generatedAt: stamp)
        #expect(ics == secondExport)
    }
}
