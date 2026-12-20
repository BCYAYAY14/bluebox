import DesignSystem
import Domain
import Metadata
import Playback
import SwiftUI

// Feature 1.2: Random Picker ("What to Watch").
// Compact Bluebox sheet with square-cornered CategoryChip filters,
// Motion-animated reveal card, and Play / Info / Pick Again actions.

/// Compact "What to Watch" sheet that picks a single title from My List,
/// Ready to Play, or Explore using `RandomPickerEngine`.
struct RandomPickerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let initialSource: RandomPickerSource
    let onOpenTitle: @MainActor (Title) -> Void

    @State private var filter: RandomPickerFilter
    @State private var engine = RandomPickerEngine()
    @State private var candidates: [Title] = []
    @State private var context = RandomPickerContext()
    @State private var result = RandomPickResult(pick: nil, remainingCount: 0, totalCount: 0, didResetDeck: false)
    @State private var isLoading = true
    @State private var revealToken = 0
    @State private var loadGeneration = 0

    init(initialSource: RandomPickerSource = .myList, onOpenTitle: @escaping @MainActor (Title) -> Void) {
        self.initialSource = initialSource
        self.onOpenTitle = onOpenTitle
        _filter = State(initialValue: RandomPickerFilter(source: initialSource))
    }

    private var sourceReloadKey: String {
        switch filter.source {
        case .explore:
            let moodKey = filter.mood?.rawValue ?? "any"
            let runtimeKey = filter.maxRuntimeMinutes.map(String.init) ?? "any"
            let ratingKey = filter.minRating.map { String(format: "%.1f", $0) } ?? "any"
            return "explore|\(filter.type.rawValue)|\(moodKey)|\(runtimeKey)|\(ratingKey)|\(app.currentProfileID)|\(app.contentFilterRevision)|\(app.hiddenRevision)"
        case .myList, .readyToPlay:
            return "\(filter.source.rawValue)|\(app.currentProfileID)|\(app.libraryRevision)|\(app.sourcesRevision)|\(app.contentFilterRevision)|\(app.hiddenRevision)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    revealSection
                    filtersSection
                }
                .padding(.bottom, Spacing.m)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, Spacing.l)
        .padding(.bottom, Spacing.l)
        .blueboxScreen()
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 540, idealHeight: 620)
        #endif
        #if !os(tvOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.background)
        #endif
        .task(id: sourceReloadKey) {
            await loadSourceAndPick()
        }
        .onChange(of: filter) { old, new in
            // Source changes (and Explore query changes) reload via `.task(id:)`.
            guard old.source == new.source else {
                engine.resetDeck()
                return
            }
            if new.source == .explore {
                if old.hideWatched != new.hideWatched {
                    pickNext(animated: true)
                }
            } else {
                engine.resetDeck()
                pickNext(animated: true)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                Image(systemName: "sparkles")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Palette.brandBright)
                    .frame(width: 30, height: 30)
                    .background(
                        Palette.brand.opacity(0.22),
                        in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            .strokeBorder(Palette.brandBright.opacity(0.45), lineWidth: 1)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text("What to Watch")
                        .font(Typography.rowTitle)
                        .foregroundStyle(Palette.textPrimary)
                    if !isLoading, result.totalCount > 0 {
                        Text(ui: deckStatusText)
                            .font(.caption)
                            .foregroundStyle(Palette.textSecondary)
                            .monospacedDigit()
                    }
                }
            }
            Spacer(minLength: Spacing.s)
            Button { dismiss() } label: {
                Text("Done")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .padding(.horizontal, Spacing.m)
                    .frame(minHeight: 34)
                    .background(
                        Palette.elevated,
                        in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            .strokeBorder(Palette.edge, lineWidth: 1)
                    )
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("randomPicker.done")
        }
        .padding(.horizontal, Spacing.xl)
    }

    private var deckStatusText: String {
        if result.didResetDeck {
            return "Fresh deck · \(result.totalCount) matching"
        }
        let seen = max(1, result.totalCount - result.remainingCount)
        return "\(seen) of \(result.totalCount) matching"
    }

    // MARK: - Reveal Card

    @ViewBuilder
    private var revealSection: some View {
        Group {
            if isLoading {
                loadingCard
            } else if let pick = result.pick {
                revealCard(for: pick)
                    .id(revealToken)
                    .transition(Motion.pop(reduceMotion, scale: 0.96))
            } else {
                emptyCard
            }
        }
        .padding(.horizontal, Spacing.xl)
        .animation(Motion.spatial(reduceMotion), value: revealToken)
        .animation(Motion.standard(reduceMotion), value: isLoading)
    }

    private var loadingCard: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(alignment: .top, spacing: Spacing.l) {
                SkeletonBlock(width: 108, height: 162, radius: Radius.card)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    SkeletonBlock(width: 180, height: 22, radius: Radius.tag)
                    SkeletonBlock(width: 120, height: 16, radius: Radius.tag)
                    SkeletonBlock(height: 14, radius: Radius.tag)
                    SkeletonBlock(height: 14, radius: Radius.tag)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .shimmering()
        }
        .padding(Spacing.l)
        .background(
            Palette.surface,
            in: RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                .strokeBorder(Palette.edge, lineWidth: 1)
        )
        .accessibilityElement()
        .accessibilityLabel(Text("Finding something to watch"))
    }

    private func revealCard(for title: Title) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(alignment: .top, spacing: Spacing.l) {
                ArtworkView(
                    url: app.imageURL(title.poster, width: 220),
                    fallbackTitle: title.name,
                    kind: .poster,
                    pixelWidth: 220
                )
                .frame(width: 108, height: 162)
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text(verbatim: title.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    metadataTags(for: title)

                    if !title.overview.isEmpty {
                        Text(verbatim: title.overview)
                            .font(.footnote)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            actionButtons(for: title)
        }
        .padding(Spacing.l)
        .background {
            RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                .fill(Palette.surface)
                .overlay {
                    RadialGradient(
                        stops: [
                            .init(color: Palette.brand.opacity(0.24), location: 0),
                            .init(color: Palette.brand.opacity(0.08), location: 0.55),
                            .init(color: Palette.brand.opacity(0), location: 1),
                        ],
                        center: .topTrailing,
                        startRadius: 0,
                        endRadius: 240
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                .strokeBorder(Palette.brand.opacity(0.45), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("randomPicker.revealCard")
    }

    private func metadataTags(for title: Title) -> some View {
        HStack(spacing: Spacing.xs) {
            tagBadge(title.kind == .movie ? "Movie" : "TV Show", accent: true)
            if let year = title.year {
                tagBadgeVerbatim("\(year)")
            }
            if let rating = title.voteAverage, rating > 0 {
                tagBadgeVerbatim(String(format: "★ %.1f", rating))
            }
            if title.kind == .movie, let runtime = context.runtimes[title.key] {
                tagBadgeVerbatim("\(runtime)m")
            }
            if let cert = context.certifications[title.key], !cert.isEmpty {
                tagBadgeVerbatim(cert)
            }
        }
    }

    private func tagBadge(_ label: String, accent: Bool = false) -> some View {
        Text(ui: label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(accent ? Palette.brandBright : Palette.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                accent ? Palette.brand.opacity(0.2) : Palette.elevated,
                in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                    .strokeBorder(accent ? Palette.brandBright.opacity(0.45) : Palette.edge, lineWidth: 1)
            )
    }

    private func tagBadgeVerbatim(_ value: String) -> some View {
        Text(verbatim: value)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Palette.elevated,
                in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                    .strokeBorder(Palette.edge, lineWidth: 1)
            )
    }

    private func actionButtons(for title: Title) -> some View {
        HStack(spacing: Spacing.s) {
            Button { play(title) } label: {
                Label("Play", systemImage: "play.fill")
            }
            .buttonStyle(PrimaryButtonStyle(fullWidth: true))
            .accessibilityIdentifier("randomPicker.play")

            Button { openInfo(title) } label: {
                Label("Info", systemImage: "info.circle")
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("randomPicker.info")

            Button { pickNext(animated: true) } label: {
                Label("Pick Again", systemImage: "shuffle")
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("randomPicker.pickAgain")
        }
    }

    private var emptyCard: some View {
        VStack(spacing: Spacing.m) {
            Image(systemName: "film.stack")
                .font(.title2)
                .foregroundStyle(Palette.brandBright)
            Text("Nothing matches these filters")
                .font(.headline)
                .foregroundStyle(Palette.textPrimary)
            Text("Try loosening a filter or switching sources to find something to watch.")
                .font(.footnote)
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
            HStack(spacing: Spacing.s) {
                if hasActiveFilters {
                    Button {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            filter.type = .all
                            filter.mood = nil
                            filter.maxRuntimeMinutes = nil
                            filter.minRating = nil
                            filter.hideWatched = false
                        }
                    } label: {
                        Text("Reset Filters")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                if filter.source != .explore {
                    Button {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            filter.source = .explore
                        }
                    } label: {
                        Text("Try Explore")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(Spacing.xl)
        .background(
            Palette.surface,
            in: RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                .strokeBorder(Palette.edge, lineWidth: 1)
        )
        .accessibilityIdentifier("randomPicker.empty")
    }

    private var hasActiveFilters: Bool {
        filter.type != .all || filter.mood != nil || filter.maxRuntimeMinutes != nil || filter.minRating != nil || filter.hideWatched
    }

    // MARK: - Filters (Square-cornered CategoryChips)

    private var filtersSection: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            filterRow("Source") {
                ForEach(RandomPickerSource.allCases) { source in
                    CategoryChip(source.title, systemImage: source.systemImage, selected: filter.source == source) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            filter.source = source
                        }
                    }
                    .accessibilityIdentifier("randomPicker.source.\(source.rawValue)")
                }
            }

            filterRow("Type") {
                ForEach(RandomPickerType.allCases) { type in
                    CategoryChip(type.title, selected: filter.type == type) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            filter.type = type
                            if type == .tvShows { filter.maxRuntimeMinutes = nil }
                        }
                    }
                    .accessibilityIdentifier("randomPicker.type.\(type.rawValue)")
                }
                ChipDivider()
                CategoryChip("Hide Watched", systemImage: "eye.slash", selected: filter.hideWatched) {
                    withAnimation(Motion.snappy(reduceMotion)) {
                        filter.hideWatched.toggle()
                    }
                }
                .accessibilityIdentifier("randomPicker.hideWatched")
            }

            filterRow("Mood") {
                CategoryChip("Any Mood", selected: filter.mood == nil) {
                    withAnimation(Motion.snappy(reduceMotion)) { filter.mood = nil }
                }
                ForEach(Mood.allCases) { mood in
                    CategoryChip(mood.title, systemImage: mood.systemImage, selected: filter.mood == mood) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            filter.mood = filter.mood == mood ? nil : mood
                        }
                    }
                    .accessibilityIdentifier("randomPicker.mood.\(mood.rawValue)")
                }
            }

            if filter.type != .tvShows {
                filterRow("Max Runtime (Movies)") {
                    CategoryChip("Any Length", selected: filter.maxRuntimeMinutes == nil) {
                        withAnimation(Motion.snappy(reduceMotion)) { filter.maxRuntimeMinutes = nil }
                    }
                    ForEach(RandomPickerFilter.runtimePresets, id: \.self) { minutes in
                        CategoryChip(RandomPickerFilter.runtimeTitle(minutes), selected: filter.maxRuntimeMinutes == minutes) {
                            withAnimation(Motion.snappy(reduceMotion)) {
                                filter.maxRuntimeMinutes = filter.maxRuntimeMinutes == minutes ? nil : minutes
                            }
                        }
                        .accessibilityIdentifier("randomPicker.runtime.\(minutes)")
                    }
                }
            }

            filterRow("Min Rating") {
                CategoryChip("★ Any", selected: filter.minRating == nil) {
                    withAnimation(Motion.snappy(reduceMotion)) { filter.minRating = nil }
                }
                ForEach(RandomPickerFilter.ratingPresets, id: \.self) { rating in
                    CategoryChip(RandomPickerFilter.ratingTitle(rating), selected: filter.minRating == rating) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            filter.minRating = filter.minRating == rating ? nil : rating
                        }
                    }
                    .accessibilityIdentifier("randomPicker.rating.\(Int(rating))")
                }
            }
        }
    }

    private func filterRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(ui: label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.textTertiary)
                .textCase(.uppercase)
                .tracking(0.6)
                .padding(.horizontal, Spacing.xl)
            ChipRow(inset: Spacing.xl) {
                content()
            }
        }
    }

    // MARK: - Loading & Actions

    private func loadSourceAndPick() async {
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true

        async let recentProgress = (try? await app.store.recent(limit: 500)) ?? []
        let (loaded, fromDiscover) = await fetchCandidates(for: filter)
        let progress = await recentProgress
        guard gen == loadGeneration, !Task.isCancelled else { return }

        var certs: [MediaKey: String] = [:]
        var runtimes: [MediaKey: Int] = [:]
        if let cached = app.metadata as? CachedMetadataProvider {
            for title in loaded {
                if let cert = cached.certification(for: title.key) {
                    certs[title.key] = cert
                }
            }
            let movieKeys = loaded.filter { $0.kind == .movie }.map(\.key)
            let details = await concurrentMap(movieKeys, limit: 8) { key in
                await cached.storedDetail(for: key)
            }
            for (key, detail) in zip(movieKeys, details) {
                if let detail {
                    if let rt = detail.runtimeMinutes { runtimes[key] = rt }
                    if let cert = detail.certification, certs[key] == nil { certs[key] = cert }
                }
            }
        }

        guard gen == loadGeneration, !Task.isCancelled else { return }
        candidates = loaded
        context = RandomPickerContext(
            hiddenKeys: app.hiddenKeys(),
            contentFilter: app.currentProfile.contentFilter,
            certifications: certs,
            watchedKeys: RandomPickerEngine.watchedKeys(from: progress),
            runtimes: runtimes,
            assumeMoodAndRuntimeMatchedBySource: fromDiscover
        )
        engine.resetDeck()
        isLoading = false
        pickNext(animated: true)
    }

    private func fetchCandidates(for activeFilter: RandomPickerFilter) async -> (titles: [Title], fromDiscover: Bool) {
        switch activeFilter.source {
        case .myList:
            let list = (try? await app.store.watchlist()) ?? []
            return (list, false)

        case .readyToPlay:
            let sources = await app.registry.enabled(with: .play)
            let answers = await withTaskGroup(of: (Int, [MediaVariant]?).self) { group in
                for (index, source) in sources.enumerated() {
                    group.addTask {
                        let limit = source.answersWithin ?? SourceCatalogResults.defaultLimit
                        return (index, await Deadline.value(within: limit) { try? await source.catalog() })
                    }
                }
                var out = [[MediaVariant]?](repeating: nil, count: sources.count)
                for await (index, variants) in group { out[index] = variants }
                return out
            }
            var keys: [MediaKey] = []
            var seen = Set<MediaKey>()
            for variants in answers {
                for variant in variants ?? [] {
                    if let key = variant.mediaKey?.seriesKey ?? variant.mediaKey, seen.insert(key).inserted {
                        keys.append(key)
                    }
                }
            }
            let titles = await app.titles(for: keys).compactMap { $0 }
            return (titles, false)

        case .explore:
            let metadata = app.metadata
            let queries = RandomPickerEngine.discoverQueries(for: activeFilter)
            let pages = await concurrentMap(queries, limit: 4) { query in
                try? await metadata.discover(query, page: 1).items
            }
            let discovered = pages.compactMap { $0 }.flatMap { $0 }
            if !discovered.isEmpty {
                return (discovered, true)
            }
            // Fallback for catalogs without filtered discover (e.g. sample catalog).
            async let trending = try? await metadata.list(.trending, page: 1).items
            async let movies = try? await metadata.list(.popularMovies, page: 1).items
            async let series = try? await metadata.list(.popularSeries, page: 1).items
            async let topRated = try? await metadata.list(.topRated, page: 1).items
            let fallback = (await trending ?? []) + (await movies ?? []) + (await series ?? []) + (await topRated ?? [])
            return (fallback, false)
        }
    }

    private func pickNext(animated: Bool) {
        let next = engine.pickNext(from: candidates, filter: filter, context: context)
        if animated {
            withAnimation(Motion.spatial(reduceMotion)) {
                result = next
                revealToken &+= 1
            }
        } else {
            result = next
            revealToken &+= 1
        }
    }

    private func openInfo(_ title: Title) {
        dismiss()
        onOpenTitle(title)
    }

    private func play(_ title: Title) {
        let appModel = app
        dismiss()
        Task {
            let playKey: MediaKey
            var subtitle: String? = title.year.map(String.init)
            if title.kind == .series {
                let seriesProgress = (try? await appModel.store.progress(forSeries: title.key)) ?? []
                if let active = seriesProgress.first(where: { ProgressPolicy.standard.isInProgress($0) }) {
                    playKey = active.key
                } else {
                    playKey = title.key.episode(season: 1, episode: 1) ?? title.key
                }
                if let ep = playKey.episodeNumbers {
                    subtitle = "S\(ep.season)·E\(ep.episode)"
                }
            } else {
                playKey = title.key
            }
            let art = appModel.imageURL(title.backdrop ?? title.poster, width: 640)
            await appModel.play(NowPlayingItem(key: playKey, title: title.name, subtitle: subtitle, artworkURL: art))
        }
    }
}
