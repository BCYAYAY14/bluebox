import DesignSystem
import Domain
import SwiftUI

// MARK: - Calendar Day & Layout Model

/// A timezone-independent calendar day (`year-month-day`) derived using a
/// caller-supplied `Calendar` (and its `TimeZone`).
public struct CalendarDay: Hashable, Comparable, Sendable, Identifiable {
    public let year: Int
    public let month: Int
    public let day: Int

    public var id: String { isoDateStamp }

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = c.year ?? 1970
        self.month = c.month ?? 1
        self.day = c.day ?? 1
    }

    /// Start of this day in `calendar`.
    public func date(in calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
    }

    /// Compact `YYYYMMDD` stamp used for RFC 5545 `VALUE=DATE` and deterministic UIDs.
    public var isoDateStamp: String {
        String(format: "%04d%02d%02d", year, month, day)
    }

    public static func < (lhs: CalendarDay, rhs: CalendarDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// Pure, timezone-aware calendar calculations and date bucketing for upcoming releases.
public enum ReleaseCalendarModel {
    public enum Scope: String, CaseIterable, Sendable {
        case month
        case week

        public var title: String {
            switch self {
            case .month: "Month"
            case .week: "Week"
            }
        }
    }

    public struct DayIndicators: Equatable, Sendable {
        public let episodeCount: Int
        public let movieCount: Int

        public var hasEpisodes: Bool { episodeCount > 0 }
        public var hasMovies: Bool { movieCount > 0 }
        public var totalCount: Int { episodeCount + movieCount }

        public init(episodeCount: Int = 0, movieCount: Int = 0) {
            self.episodeCount = episodeCount
            self.movieCount = movieCount
        }
    }

    /// Buckets upcoming items by calendar day in `calendar`, with deterministic
    /// ordering inside each day: your titles first, then episodes before movies,
    /// then alphabetical by title name and stable id.
    public static func bucket(
        _ items: [ComingSoonItem],
        calendar: Calendar = .current
    ) -> [CalendarDay: [ComingSoonItem]] {
        var grouped: [CalendarDay: [ComingSoonItem]] = [:]
        for item in items {
            let day = CalendarDay(date: item.date, calendar: calendar)
            grouped[day, default: []].append(item)
        }
        for (day, list) in grouped {
            grouped[day] = list.sorted { a, b in
                if a.isYours != b.isYours { return a.isYours }
                let aIsEpisode = isEpisode(a)
                let bIsEpisode = isEpisode(b)
                if aIsEpisode != bIsEpisode { return aIsEpisode }
                if a.title.name != b.title.name { return a.title.name < b.title.name }
                return a.id < b.id
            }
        }
        return grouped
    }

    public static func indicators(for items: [ComingSoonItem]) -> DayIndicators {
        var episodes = 0
        var movies = 0
        for item in items {
            switch item.kind {
            case .episode: episodes += 1
            case .movie: movies += 1
            }
        }
        return DayIndicators(episodeCount: episodes, movieCount: movies)
    }

    /// Full 7-column month grid (28, 35, or 42 days) starting on `calendar.firstWeekday`.
    public static func monthGrid(containing reference: Date, calendar: Calendar = .current) -> [CalendarDay] {
        let comps = calendar.dateComponents([.year, .month], from: reference)
        guard let firstOfMonth = calendar.date(from: comps),
              let dayRange = calendar.range(of: .day, in: .month, for: firstOfMonth) else {
            return []
        }
        let weekday = calendar.component(.weekday, from: firstOfMonth)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        let totalCells = ((leading + dayRange.count + 6) / 7) * 7
        return (0..<totalCells).compactMap { offset in
            calendar.date(byAdding: .day, value: offset - leading, to: firstOfMonth)
                .map { CalendarDay(date: $0, calendar: calendar) }
        }
    }

    /// The 7 consecutive days of the week containing `reference`, starting on `calendar.firstWeekday`.
    public static func weekDays(containing reference: Date, calendar: Calendar = .current) -> [CalendarDay] {
        let start = calendar.startOfDay(for: reference)
        let weekday = calendar.component(.weekday, from: start)
        let offsetToFirst = (weekday - calendar.firstWeekday + 7) % 7
        guard let weekStart = calendar.date(byAdding: .day, value: -offsetToFirst, to: start) else {
            return []
        }
        return (0..<7).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: weekStart)
                .map { CalendarDay(date: $0, calendar: calendar) }
        }
    }

    /// Seven consecutive days starting at `reference` (used for the tvOS 7-day strip).
    public static func sevenDayStrip(startingFrom reference: Date, calendar: Calendar = .current) -> [CalendarDay] {
        let start = calendar.startOfDay(for: reference)
        return (0..<7).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: start)
                .map { CalendarDay(date: $0, calendar: calendar) }
        }
    }

    /// Shifts a reference date forward or backward by `delta` months or weeks.
    public static func shift(
        _ reference: Date,
        by delta: Int,
        scope: Scope,
        calendar: Calendar = .current
    ) -> Date {
        switch scope {
        case .month:
            calendar.date(byAdding: .month, value: delta, to: reference) ?? reference
        case .week:
            calendar.date(byAdding: .day, value: delta * 7, to: reference) ?? reference
        }
    }

    /// Very short weekday labels rotated to begin on `calendar.firstWeekday`.
    public static func weekdaySymbols(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard symbols.count == 7 else { return symbols }
        let startIndex = max(0, min(6, calendar.firstWeekday - 1))
        return Array(symbols[startIndex...]) + Array(symbols[..<startIndex])
    }

    /// The first upcoming release day on or after `reference`, if any.
    public static func nextReleaseDay(
        in buckets: [CalendarDay: [ComingSoonItem]],
        from reference: Date,
        calendar: Calendar = .current
    ) -> CalendarDay? {
        let today = CalendarDay(date: reference, calendar: calendar)
        return buckets.keys.filter { $0 >= today }.min()
    }

    private static func isEpisode(_ item: ComingSoonItem) -> Bool {
        if case .episode = item.kind { return true }
        return false
    }
}

// MARK: - Release Calendar View

/// Visual release calendar for upcoming followed-show episodes and My List /
/// reminded movies, with Month/Week views, square-cornered release indicators,
/// a focused 7-day strip on tvOS, and RFC 5545 `.ics` export.
public struct ReleaseCalendarView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.calendar) private var calendar

    let items: [ComingSoonItem]
    let inset: CGFloat

    @State private var scope: ReleaseCalendarModel.Scope = .month
    @State private var anchorDate: Date = .now
    @State private var selectedDay: CalendarDay = CalendarDay(date: .now)

    private static let movieAccent = ThemeAccent.amber.brand
    private static let movieAccentBright = ThemeAccent.amber.bright

    public init(items: [ComingSoonItem], inset: CGFloat = Spacing.l) {
        self.items = items
        self.inset = inset
    }

    private var buckets: [CalendarDay: [ComingSoonItem]] {
        ReleaseCalendarModel.bucket(items, calendar: calendar)
    }

    private var selectedItems: [ComingSoonItem] {
        buckets[selectedDay] ?? []
    }

    private var today: CalendarDay {
        CalendarDay(date: .now, calendar: calendar)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            #if os(tvOS)
            tvHeader
            tvSevenDayStrip
            #else
            calendarHeader
            legendRow
            calendarGrid
            #endif
            selectedDaySection
        }
        .padding(.horizontal, inset)
        .onAppear {
            selectedDay = CalendarDay(date: anchorDate, calendar: calendar)
        }
    }

    // MARK: - Header (iOS / macOS)

    #if !os(tvOS)
    private var calendarHeader: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.chipGap) {
                    scopeChips
                    Spacer(minLength: Spacing.s)
                    exportButton
                }
                VStack(alignment: .leading, spacing: Spacing.s) {
                    scopeChips
                    exportButton
                }
            }

            HStack(spacing: Spacing.s) {
                Button {
                    stepPeriod(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            .strokeBorder(Palette.edge, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(scope == .month ? "Previous month" : "Previous week")

                Text(verbatim: periodLabel)
                    .font(Typography.rowTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 0)

                if !isViewingToday {
                    Button {
                        jumpToToday()
                    } label: {
                        Text("Today")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.brandBright)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .strokeBorder(Palette.edge, lineWidth: 1))
                    }
                    .buttonStyle(PressableStyle())
                }

                Button {
                    stepPeriod(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            .strokeBorder(Palette.edge, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(scope == .month ? "Next month" : "Next week")
            }
        }
    }

    private var scopeChips: some View {
        HStack(spacing: Spacing.chipGap) {
            ForEach(ReleaseCalendarModel.Scope.allCases, id: \.self) { option in
                CategoryChip(option.title, selected: scope == option) {
                    withAnimation(Motion.snappy(reduceMotion)) {
                        scope = option
                        anchorDate = selectedDay.date(in: calendar)
                    }
                }
                .accessibilityIdentifier("releaseCalendar.scope.\(option.rawValue)")
            }
        }
    }

    @ViewBuilder
    private var exportButton: some View {
        #if os(macOS)
        Button {
            CalendarICSSavePanel.save(items: items)
        } label: {
            exportLabel
        }
        .buttonStyle(PressableStyle())
        .disabled(items.isEmpty)
        .opacity(items.isEmpty ? 0.45 : 1)
        .accessibilityIdentifier("releaseCalendar.exportICS")
        #elseif os(iOS)
        if items.isEmpty {
            exportLabel
                .opacity(0.45)
                .accessibilityIdentifier("releaseCalendar.exportICS")
        } else {
            ShareLink(
                item: CalendarICSDocument(items: items),
                preview: SharePreview(Text("Bluebox Releases"), image: Image(systemName: "calendar"))
            ) {
                exportLabel
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("releaseCalendar.exportICS")
        }
        #endif
    }

    private var exportLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.and.arrow.up")
                .font(.caption.weight(.semibold))
            Text("Export .ics")
                .font(.subheadline.weight(.medium))
        }
        .foregroundStyle(Palette.textPrimary)
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                .strokeBorder(Palette.edge, lineWidth: 1)
        )
    }

    private var legendRow: some View {
        HStack(spacing: Spacing.l) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Palette.brand)
                    .frame(width: 8, height: 8)
                Text("Episodes")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Self.movieAccent)
                    .frame(width: 8, height: 8)
                Text("Movies")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Month / Week Grid (iOS / macOS)

    private var calendarGrid: some View {
        let symbols = ReleaseCalendarModel.weekdaySymbols(calendar: calendar)
        let days: [CalendarDay] = switch scope {
        case .month: ReleaseCalendarModel.monthGrid(containing: anchorDate, calendar: calendar)
        case .week: ReleaseCalendarModel.weekDays(containing: anchorDate, calendar: calendar)
        }
        let anchorMonth = CalendarDay(date: anchorDate, calendar: calendar)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

        return VStack(spacing: Spacing.s) {
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(Array(symbols.enumerated()), id: \.offset) { _, sym in
                    Text(verbatim: sym)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.textTertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 2)
                }
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(days) { day in
                    let inDisplayedMonth = scope == .week || (day.month == anchorMonth.month && day.year == anchorMonth.year)
                    let dayItems = buckets[day] ?? []
                    let indicators = ReleaseCalendarModel.indicators(for: dayItems)
                    dayCell(
                        day: day,
                        inDisplayedMonth: inDisplayedMonth,
                        isSelected: day == selectedDay,
                        isToday: day == today,
                        indicators: indicators
                    )
                }
            }
        }
        .padding(Spacing.m)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Palette.edge, lineWidth: 1)
        )
        .animation(Motion.standard(reduceMotion), value: scope)
        .animation(Motion.standard(reduceMotion), value: anchorDate)
    }

    private func dayCell(
        day: CalendarDay,
        inDisplayedMonth: Bool,
        isSelected: Bool,
        isToday: Bool,
        indicators: ReleaseCalendarModel.DayIndicators
    ) -> some View {
        Button {
            withAnimation(Motion.snappy(reduceMotion)) {
                selectedDay = day
                if !inDisplayedMonth {
                    anchorDate = day.date(in: calendar)
                }
            }
        } label: {
            VStack(spacing: 5) {
                Text(verbatim: "\(day.day)")
                    .font(.subheadline.weight(isToday || isSelected ? .bold : .medium))
                    .foregroundStyle(dayTextColor(inDisplayedMonth: inDisplayedMonth, isSelected: isSelected, isToday: isToday, hasReleases: indicators.totalCount > 0))
                    .monospacedDigit()

                HStack(spacing: 3) {
                    if indicators.hasEpisodes {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Palette.brand)
                            .frame(width: 6, height: 6)
                    }
                    if indicators.hasMovies {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Self.movieAccent)
                            .frame(width: 6, height: 6)
                    }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .fill(isSelected ? Palette.brand.opacity(0.24) : (isToday ? Palette.elevated : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .strokeBorder(
                        isSelected ? Palette.brandBright : (isToday ? Palette.brand.opacity(0.55) : Color.clear),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(dayAccessibilityLabel(day: day, indicators: indicators))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    #endif

    // MARK: - tvOS 7-Day Focused Strip

    #if os(tvOS)
    private var tvHeader: some View {
        HStack(spacing: Spacing.l) {
            Text(verbatim: tvStripLabel)
                .font(Typography.rowTitle)
                .foregroundStyle(Palette.textPrimary)

            Spacer()

            HStack(spacing: Spacing.m) {
                CategoryChip("Previous 7 Days", selected: false) {
                    withAnimation(Motion.snappy(reduceMotion)) {
                        anchorDate = ReleaseCalendarModel.shift(anchorDate, by: -1, scope: .week, calendar: calendar)
                        selectedDay = CalendarDay(date: anchorDate, calendar: calendar)
                    }
                }
                CategoryChip("Next 7 Days", selected: false) {
                    withAnimation(Motion.snappy(reduceMotion)) {
                        anchorDate = ReleaseCalendarModel.shift(anchorDate, by: 1, scope: .week, calendar: calendar)
                        selectedDay = CalendarDay(date: anchorDate, calendar: calendar)
                    }
                }
            }
        }
    }

    private var tvSevenDayStrip: some View {
        let days = ReleaseCalendarModel.sevenDayStrip(startingFrom: anchorDate, calendar: calendar)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.chipGap) {
                ForEach(days) { day in
                    let indicators = ReleaseCalendarModel.indicators(for: buckets[day] ?? [])
                    TVCalendarDayCard(
                        day: day,
                        date: day.date(in: calendar),
                        isSelected: day == selectedDay,
                        isToday: day == today,
                        indicators: indicators,
                        movieAccent: Self.movieAccent
                    ) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            selectedDay = day
                        }
                    }
                }
            }
            .padding(.vertical, Spacing.m)
        }
    }

    private var tvStripLabel: String {
        let days = ReleaseCalendarModel.sevenDayStrip(startingFrom: anchorDate, calendar: calendar)
        guard let first = days.first?.date(in: calendar), let last = days.last?.date(in: calendar) else {
            return ""
        }
        return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
    }
    #endif

    // MARK: - Selected Day Release List

    private var selectedDaySection: some View {
        let selectedDate = selectedDay.date(in: calendar)
        return VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: selectedDate.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(Typography.rowTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !selectedItems.isEmpty {
                    Text("\(selectedItems.count) \(selectedItems.count == 1 ? "release" : "releases")")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
            }

            if selectedItems.isEmpty {
                HStack(spacing: Spacing.m) {
                    Text("No releases on this day.")
                        .font(Typography.body)
                        .foregroundStyle(Palette.textSecondary)
                    Spacer(minLength: 0)
                    if let nextDay = ReleaseCalendarModel.nextReleaseDay(in: buckets, from: selectedDate, calendar: calendar),
                       nextDay != selectedDay {
                        Button {
                            withAnimation(Motion.snappy(reduceMotion)) {
                                selectedDay = nextDay
                                anchorDate = nextDay.date(in: calendar)
                            }
                        } label: {
                            Text("Next Release")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Palette.brandBright)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
                .padding(Spacing.l)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(Palette.edge, lineWidth: 1)
                )
            } else {
                VStack(spacing: Spacing.m) {
                    ForEach(selectedItems) { item in
                        ReleaseCalendarItemRow(item: item, movieAccent: Self.movieAccent, movieAccentBright: Self.movieAccentBright)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(Motion.standard(reduceMotion), value: selectedDay)
    }

    // MARK: - Helpers

    private var isViewingToday: Bool {
        switch scope {
        case .month:
            let a = CalendarDay(date: anchorDate, calendar: calendar)
            return a.year == today.year && a.month == today.month && selectedDay == today
        case .week:
            return selectedDay == today && ReleaseCalendarModel.weekDays(containing: anchorDate, calendar: calendar).contains(today)
        }
    }

    private var periodLabel: String {
        switch scope {
        case .month:
            return anchorDate.formatted(.dateTime.month(.wide).year())
        case .week:
            let days = ReleaseCalendarModel.weekDays(containing: anchorDate, calendar: calendar)
            guard let first = days.first?.date(in: calendar), let last = days.last?.date(in: calendar) else {
                return anchorDate.formatted(.dateTime.month(.abbreviated).day())
            }
            return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
        }
    }

    private func stepPeriod(_ delta: Int) {
        withAnimation(Motion.snappy(reduceMotion)) {
            anchorDate = ReleaseCalendarModel.shift(anchorDate, by: delta, scope: scope, calendar: calendar)
            if scope == .week {
                selectedDay = CalendarDay(date: anchorDate, calendar: calendar)
            }
        }
    }

    private func jumpToToday() {
        withAnimation(Motion.snappy(reduceMotion)) {
            anchorDate = .now
            selectedDay = today
        }
    }

    private func dayTextColor(inDisplayedMonth: Bool, isSelected: Bool, isToday: Bool, hasReleases: Bool) -> Color {
        if isSelected { return Palette.textPrimary }
        if !inDisplayedMonth { return Palette.textTertiary }
        if isToday { return Palette.brandBright }
        return hasReleases ? Palette.textPrimary : Palette.textSecondary
    }

    private func dayAccessibilityLabel(day: CalendarDay, indicators: ReleaseCalendarModel.DayIndicators) -> String {
        let dateText = day.date(in: calendar).formatted(date: .complete, time: .omitted)
        var parts = [dateText]
        if indicators.hasEpisodes {
            parts.append("\(indicators.episodeCount) \(indicators.episodeCount == 1 ? "episode" : "episodes")")
        }
        if indicators.hasMovies {
            parts.append("\(indicators.movieCount) \(indicators.movieCount == 1 ? "movie" : "movies")")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Day Release Row

private struct ReleaseCalendarItemRow: View {
    @Environment(AppModel.self) private var app
    let item: ComingSoonItem
    let movieAccent: Color
    let movieAccentBright: Color

    private var isEpisode: Bool {
        if case .episode = item.kind { return true }
        return false
    }

    private var artwork: Artwork? {
        if case .episode(let ep) = item.kind, let still = ep.still { return still }
        return item.title.backdrop ?? item.title.poster
    }

    var body: some View {
        HStack(alignment: .center, spacing: Spacing.m) {
            NavigationLink(value: Route.title(item.title)) {
                HStack(alignment: .center, spacing: Spacing.m) {
                    ArtworkView(
                        url: app.imageURL(artwork, width: 320),
                        fallbackTitle: item.title.name,
                        kind: .backdrop,
                        pixelWidth: 320,
                        showsFallbackTitle: false
                    )
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.thumbnail, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(isEpisode ? "Episode" : "Movie")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(isEpisode ? Palette.brandBright : movieAccentBright)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    (isEpisode ? Palette.brand : movieAccent).opacity(0.20),
                                    in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                                )
                            if item.isYours {
                                Text("Yours")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Palette.textSecondary)
                            }
                        }

                        Text(verbatim: item.title.name)
                            .font(Typography.cardTitle)
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)

                        if let episodeLine = item.episodeLine {
                            Text(verbatim: episodeLine)
                                .font(Typography.caption)
                                .foregroundStyle(Palette.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(item.title.name)
            .accessibilityHint("Opens title details")

            RemindMeButton(title: item.title)
        }
        .padding(Spacing.m)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Palette.edge, lineWidth: 1)
        )
    }
}

#if os(tvOS)
private struct TVCalendarDayCard: View {
    let day: CalendarDay
    let date: Date
    let isSelected: Bool
    let isToday: Bool
    let indicators: ReleaseCalendarModel.DayIndicators
    let movieAccent: Color
    let action: () -> Void

    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: Spacing.s) {
                Text(verbatim: date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.caption.weight(.bold))
                    .foregroundStyle(focused ? Color.black.opacity(0.75) : Palette.textSecondary)

                Text(verbatim: "\(day.day)")
                    .font(.title2.weight(.heavy))
                    .foregroundStyle(focused ? Color.black : (isToday ? Palette.brandBright : Palette.textPrimary))
                    .monospacedDigit()

                HStack(spacing: 6) {
                    if indicators.hasEpisodes {
                        RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                            .fill(Palette.brand)
                            .frame(width: 10, height: 10)
                    }
                    if indicators.hasMovies {
                        RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                            .fill(movieAccent)
                            .frame(width: 10, height: 10)
                    }
                }
                .frame(height: 10)
            }
            .frame(width: 180, height: 130)
            .background(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .fill(focused ? Color.white : (isSelected ? Palette.brand.opacity(0.32) : Palette.surface))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .strokeBorder(isSelected && !focused ? Palette.brandBright : Palette.edge, lineWidth: isSelected ? 2 : 1)
            )
            .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
            .animation(Motion.focus(reduceMotion), value: focused)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
