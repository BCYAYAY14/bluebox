import Foundation

/// My Bluebox Wrapped: one year told as a story of slides. Made from the
/// year's figures (`WatchStatistics.Year`) plus the actor seen most, which
/// needs the cast of the year's titles and so is found separately.
///
/// The current year's is worked out again whenever it's opened; a past year's
/// is kept the first time it's made (`WrappedArchive`), because rewatching a
/// title moves its record into the new year and would change the old story.
public struct Wrapped: Codable, Sendable, Equatable {
    /// Someone in the cast of several of the year's titles.
    public struct Actor: Codable, Sendable, Equatable {
        public let id: Int
        public let name: String
        public let profile: Artwork?
        /// The time spent on the titles they're in.
        public let seconds: TimeInterval
        /// Those titles' names, longest watched first.
        public let titles: [String]
        public init(id: Int, name: String, profile: Artwork?, seconds: TimeInterval, titles: [String]) {
            self.id = id; self.name = name; self.profile = profile; self.seconds = seconds; self.titles = titles
        }
    }

    public let figures: WatchStatistics.Year
    public let topActor: Actor?
    public var year: Int { figures.year }

    public init(figures: WatchStatistics.Year, topActor: Actor?) {
        self.figures = figures; self.topActor = topActor
    }

    /// Enough watching for a story: an hour, or one thing finished.
    public var hasStory: Bool { figures.seconds >= 3600 || figures.titlesFinished > 0 }
}

/// Wrapped's rules, apart from any view.
public enum WrappedRules {
    /// The year Wrapped leads with: this year's from 1 December, last year's
    /// through January. Nil the rest of the year (last year's is still a
    /// button away, `pastYear`).
    public static func featuredYear(now: Date, calendar: Calendar = .current) -> Int? {
        let c = calendar.dateComponents([.year, .month], from: now)
        guard let year = c.year, let month = c.month else { return nil }
        switch month {
        case 12: return year
        case 1: return year - 1
        default: return nil
        }
    }

    /// Last year's, reachable all year from My Bluebox.
    public static func pastYear(now: Date, calendar: Calendar = .current) -> Int {
        calendar.component(.year, from: now) - 1
    }

    /// Only the first few billed in each title count: a guest star in one
    /// episode isn't the face of anyone's year.
    public static let billing = 6

    /// Who was on screen most: each title's time goes to its first `billing`
    /// cast members, and the one with the most time wins. They must be in at
    /// least two titles, or it's just the lead of the top show again.
    /// Ties go to the one in more titles, then by name.
    public static func topActor(_ titles: [(name: String, seconds: TimeInterval, cast: [CreditPerson])]) -> Wrapped.Actor? {
        var people: [Int: (person: CreditPerson, seconds: TimeInterval, titles: [(String, TimeInterval)])] = [:]
        for t in titles where t.seconds > 0 {
            var seen = Set<Int>()
            for person in t.cast.prefix(billing) where seen.insert(person.id).inserted {
                var p = people[person.id] ?? (person, 0, [])
                p.seconds += t.seconds
                p.titles.append((t.name, t.seconds))
                people[person.id] = p
            }
        }
        let best = people.values
            .filter { $0.titles.count >= 2 }
            .max { ($0.seconds, $0.titles.count, $1.person.name) < ($1.seconds, $1.titles.count, $0.person.name) }
        return best.map { b in
            Wrapped.Actor(id: b.person.id, name: b.person.name, profile: b.person.profile, seconds: b.seconds,
                          titles: b.titles.sorted { ($0.1, $1.0) > ($1.1, $0.0) }.map(\.0))
        }
    }

    /// When someone watches, from where the year's hours fall.
    public enum Clock: String, Codable, Sendable, CaseIterable {
        case earlyBird, afternoon, primeTime, nightOwl

        /// The hours (local, 0–23) each covers.
        public var hours: [Int] {
            switch self {
            case .earlyBird: Array(5..<12)
            case .afternoon: Array(12..<18)
            case .primeTime: Array(18..<23)
            case .nightOwl: [23, 0, 1, 2, 3, 4]
            }
        }
    }

    /// The part of the day with the most watching. Nil with no hours at all.
    public static func clock(byHour: [TimeInterval]) -> Clock? {
        guard byHour.count == 24, byHour.contains(where: { $0 > 0 }) else { return nil }
        return Clock.allCases.max { a, b in
            a.hours.reduce(0) { $0 + byHour[$1] } < b.hours.reduce(0) { $0 + byHour[$1] }
        }
    }

    /// The single busiest hour, for the clock hand.
    public static func peakHour(byHour: [TimeInterval]) -> Int? {
        guard let most = byHour.max(), most > 0 else { return nil }
        return byHour.firstIndex(of: most)
    }

    /// How someone watched their year, for the watcher type slide: when
    /// (`Clock`) and how (`Habit`), twelve names in all.
    public struct WatcherType: Equatable, Sendable {
        public enum Habit: String, Sendable, CaseIterable {
            /// A day of `bingeEpisodes` or more episodes of one show.
            case binger
            /// Plenty of films finished: at least three, and one for every three episodes.
            case cinephile
            /// Neither: a little, often.
            case steady
        }
        public let clock: Clock
        public let habit: Habit
        public init(clock: Clock, habit: Habit) { self.clock = clock; self.habit = habit }
    }

    /// The episodes of one show in a day that make a binger.
    public static let bingeEpisodes = 5

    /// The year's watcher type, from figures Wrapped already has. Nil without
    /// any hours to place in the day.
    public static func watcherType(_ f: WatchStatistics.Year) -> WatcherType? {
        guard let clock = clock(byHour: f.byHour) else { return nil }
        let habit: WatcherType.Habit
        if let binge = f.longestBinge, binge.episodes >= bingeEpisodes {
            habit = .binger
        } else if f.filmsFinished >= 3, f.filmsFinished * 3 >= f.episodesFinished {
            habit = .cinephile
        } else {
            habit = .steady
        }
        return WatcherType(clock: clock, habit: habit)
    }

    /// How near a guess came: within a tenth is spot on, within three tenths close.
    public enum GuessVerdict: Equatable, Sendable { case spotOn, close, far }

    public static func verdict(guess: Double, actual: Double) -> GuessVerdict {
        guard actual > 0 else { return guess == 0 ? .spotOn : .far }
        let off = abs(guess - actual) / actual
        return off <= 0.1 ? .spotOn : off <= 0.3 ? .close : .far
    }

    /// "Which was your top show?": the top show and the next two of the year
    /// (shows first, then films), the answer's place moving with the year so
    /// it isn't always first. Nil with fewer than three titles to choose from.
    public static func guessChoices(_ f: WatchStatistics.Year) -> [WatchStatistics.Ranked]? {
        guard let answer = f.topShow else { return nil }
        let others = Array((f.topShows.dropFirst() + f.topFilms).prefix(2))
        guard others.count == 2 else { return nil }
        var choices = others
        choices.insert(answer, at: abs(f.year) % 3)
        return choices
    }

    /// Something the year's hours compare to, picked by size so it always
    /// reads as a fun fact rather than a tiny fraction.
    public enum Comparison: Equatable, Sendable {
        /// Whole days without a break.
        case days(Int)
        /// Flights from London to Sydney (about 22 hours each).
        case flights(Int)
        /// Trips around the Moon and back on Apollo 11 (about 195 hours).
        case moonTrips(Int)
        /// Feature films of two hours.
        case films(Int)
    }

    public static func comparison(seconds: TimeInterval) -> Comparison {
        let hours = seconds / 3600
        switch hours {
        case ..<22: return .films(max(1, Int((hours / 2).rounded())))
        case ..<200: return .flights(max(1, Int((hours / 22).rounded())))
        case ..<600: return .days(Int((hours / 24).rounded()))
        default: return .moonTrips(Int((hours / 195).rounded()))
        }
    }
}
