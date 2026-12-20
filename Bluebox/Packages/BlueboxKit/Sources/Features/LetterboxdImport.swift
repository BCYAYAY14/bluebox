import DesignSystem
import Domain
import Foundation
import Metadata
import Observation
import Persistence
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Summary

/// Result of a completed Letterboxd CSV/ZIP import or Diary RSS sync.
public struct LetterboxdImportSummary: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case file(String)
        case diaryRSS(String)
    }

    public let source: Source
    public let matchedCount: Int
    public let watchedAdded: Int
    public let watchlistAdded: Int
    public let ratingsAdded: Int
    public let alreadyPresent: Int
    public let unmatched: [LetterboxdUnmatchedFilm]

    public var totalAdded: Int { watchedAdded + watchlistAdded + ratingsAdded }
}

// MARK: - Controller

/// Drives Letterboxd CSV/ZIP imports and Diary RSS syncs for Settings › Account.
@Observable
@MainActor
final class LetterboxdImportController {
    enum Phase: Equatable {
        case idle
        case parsing
        case matching(LetterboxdMatchProgress)
        case merging
        case completed(LetterboxdImportSummary)
        case cancelled
        case failed(String)
    }

    static let rssUsernameKey = "bluebox.letterboxd.rssUsername"
    static let rssLastSyncKey = "bluebox.letterboxd.rssLastSync"

    var rssUsername: String = ""
    private(set) var lastRSSSync: Date?
    private(set) var phase: Phase = .idle

    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var loadedPrefs = false

    var isWorking: Bool {
        switch phase {
        case .parsing, .matching, .merging: true
        default: false
        }
    }

    func loadPreferences(from prefs: PreferencesStore) {
        guard !loadedPrefs else { return }
        loadedPrefs = true
        rssUsername = prefs.value(String.self, for: Self.rssUsernameKey) ?? ""
        lastRSSSync = prefs.value(Date.self, for: Self.rssLastSyncKey)
    }

    func persistUsername(to prefs: PreferencesStore) {
        let trimmed = rssUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        prefs.set(trimmed.isEmpty ? nil : trimmed, for: Self.rssUsernameKey)
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        if isWorking {
            phase = .cancelled
        }
    }

    func importFile(url: URL, app: AppModel) {
        activeTask?.cancel()
        phase = .parsing
        let fileName = url.lastPathComponent

        activeTask = Task { [weak self] in
            guard let self else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            do {
                let data = try Data(contentsOf: url)
                try Task.checkCancellation()
                let export = try LetterboxdClient.parseExport(data: data, fileName: fileName)
                let films = export.consolidatedFilms()
                guard !films.isEmpty else {
                    self.phase = .failed(LetterboxdError.emptyExport.localizedDescription)
                    return
                }
                await self.resolveAndMerge(films: films, source: .file(fileName), app: app)
            } catch is CancellationError {
                self.phase = .cancelled
            } catch {
                self.phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    func syncDiaryRSS(app: AppModel) {
        persistUsername(to: app.prefs)
        guard let clean = LetterboxdClient.normalizeUsername(rssUsername) else {
            phase = .failed(LetterboxdError.invalidUsername.localizedDescription)
            return
        }
        rssUsername = clean
        app.prefs.set(clean, for: Self.rssUsernameKey)

        activeTask?.cancel()
        phase = .parsing

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let client = LetterboxdClient(http: app.http)
                let items = try await client.fetchDiaryRSS(username: clean)
                try Task.checkCancellation()
                let films = Self.deduplicateRSSFilms(items)
                if films.isEmpty {
                    let now = Date.now
                    self.lastRSSSync = now
                    app.prefs.set(now, for: Self.rssLastSyncKey)
                    self.phase = .completed(LetterboxdImportSummary(
                        source: .diaryRSS(clean),
                        matchedCount: 0,
                        watchedAdded: 0,
                        watchlistAdded: 0,
                        ratingsAdded: 0,
                        alreadyPresent: 0,
                        unmatched: []
                    ))
                    return
                }
                await self.resolveAndMerge(films: films, source: .diaryRSS(clean), app: app)
                if case .completed = self.phase {
                    let now = Date.now
                    self.lastRSSSync = now
                    app.prefs.set(now, for: Self.rssLastSyncKey)
                }
            } catch is CancellationError {
                self.phase = .cancelled
            } catch {
                self.phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func resolveAndMerge(films: [LetterboxdFilm], source: LetterboxdImportSummary.Source, app: AppModel) async {
        do {
            phase = .matching(LetterboxdMatchProgress(completed: 0, total: films.count, currentTitle: films.first?.title ?? ""))
            let client = LetterboxdClient(http: app.http)
            let result = try await client.resolve(
                films: films,
                using: app.metadata,
                concurrency: 4,
                delayBetweenRequests: .milliseconds(120)
            ) { [weak self] progress in
                await MainActor.run {
                    guard let self, !Task.isCancelled else { return }
                    self.phase = .matching(progress)
                }
            }

            try Task.checkCancellation()
            phase = .merging

            let existingWatched = Set((try await app.store.completedProgress(updatedAfter: nil)).map(\.key))
            let existingWatchlist = Set((try await app.store.watchlist()).map(\.key))
            let existingRatings = app.trakt.allRatings().mapValues {
                LetterboxdMerge.ExistingRating(rating: $0.rating, updatedAt: $0.date)
            }

            let plan = LetterboxdMerge.plan(
                resolved: result.matched,
                existingWatched: existingWatched,
                existingWatchlist: existingWatchlist,
                existingRatings: existingRatings
            )

            try Task.checkCancellation()

            if !plan.titlesToCache.isEmpty {
                try await app.store.store(plan.titlesToCache)
            }
            if !plan.watchedToAdd.isEmpty {
                try await app.store.importCompleted(plan.watchedToAdd)
            }
            if !plan.watchlistToAdd.isEmpty {
                try await app.store.setWatchlisted(plan.watchlistToAdd, true)
            }
            for (key, update) in plan.ratingsToSet {
                app.trakt.setRating(update.rating, for: key)
            }

            if !plan.isEmpty {
                app.libraryRevision += 1
                app.account.scheduleSync()
            }

            phase = .completed(LetterboxdImportSummary(
                source: source,
                matchedCount: result.matched.count,
                watchedAdded: plan.watchedToAdd.count,
                watchlistAdded: plan.watchlistToAdd.count,
                ratingsAdded: plan.ratingsToSet.count,
                alreadyPresent: plan.alreadyPresentCount,
                unmatched: result.unmatched
            ))
        } catch is CancellationError {
            phase = .cancelled
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private static func deduplicateRSSFilms(_ items: [LetterboxdRSSItem]) -> [LetterboxdFilm] {
        var byKey: [String: LetterboxdFilm] = [:]
        var order: [String] = []
        for item in items {
            let incoming = item.asFilm()
            let key: String = if let id = incoming.tmdbMovieID {
                "tmdb:\(id)"
            } else {
                "ty:\(LetterboxdMatcher.normalizeTitle(incoming.title))|\(incoming.year.map(String.init) ?? "")"
            }
            if var existing = byKey[key] {
                if let d = incoming.watchedDate, d > (existing.watchedDate ?? .distantPast) {
                    existing.watchedDate = d
                }
                if let r = incoming.rating {
                    let incomingDate = incoming.ratingDate ?? .distantPast
                    if existing.rating == nil || incomingDate >= (existing.ratingDate ?? .distantPast) {
                        existing.rating = r
                        existing.ratingDate = incoming.ratingDate
                    }
                }
                byKey[key] = existing
            } else {
                byKey[key] = incoming
                order.append(key)
            }
        }
        return order.compactMap { byKey[$0] }
    }
}

// MARK: - Settings › Account Card

/// Letterboxd import & Diary RSS card in Settings › Account.
struct LetterboxdRows: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controller = LetterboxdImportController()
    @State private var pickingFile = false
    @State private var showUnmatched = false

    private static let importTypes: [UTType] = {
        var types: [UTType] = [.zip, .commaSeparatedText]
        if let csv = UTType(filenameExtension: "csv"), !types.contains(csv) {
            types.append(csv)
        }
        return types
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccountSectionHeader(title: "Letterboxd")
            Hairline()

            VStack(alignment: .leading, spacing: Spacing.l) {
                importFileSection
                Hairline()
                diaryRSSSection

                if controller.isWorking {
                    progressSection
                        .transition(Motion.pop(reduceMotion))
                }

                statusSection
            }
            .padding(Spacing.l)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Palette.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .strokeBorder(Palette.edge, lineWidth: 1)
                    )
            )
            .padding(.top, Spacing.m)
        }
        .accountRow("Letterboxd")
        .settingsRow("Letterboxd")
        .animation(Motion.standard(reduceMotion), value: controller.phase)
        .onAppear { controller.loadPreferences(from: app.prefs) }
        #if !os(tvOS)
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: Self.importTypes) { result in
            switch result {
            case .success(let url):
                showUnmatched = false
                controller.importFile(url: url, app: app)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    controller.cancel()
                }
            }
        }
        #endif
    }

    // MARK: CSV / ZIP Import

    private var importFileSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .center, spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import CSV or ZIP")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary)
                    Text("Import watched films, watchlist, ratings, and diary from a Letterboxd export.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Spacing.s)
                #if !os(tvOS)
                Button {
                    pickingFile = true
                } label: {
                    HStack(spacing: Spacing.xs) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                        Text("Import…")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.s)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            .fill(controller.isWorking ? Palette.elevated : Palette.brand)
                    )
                }
                .buttonStyle(PressableStyle())
                .disabled(controller.isWorking)
                .accessibilityIdentifier("letterboxdImportFileButton")
                #endif
            }
            #if os(tvOS)
            AccountHelperText(text: "CSV and ZIP import is available on iPhone, iPad, or Mac. Use Diary RSS below on Apple TV.")
            #endif
        }
    }

    // MARK: Diary RSS

    private var diaryRSSSection: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Diary RSS")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text("Pull newly logged films from your public Letterboxd diary feed. Watchlist is CSV/ZIP only.")
                    .font(.subheadline)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .center, spacing: Spacing.s) {
                FloatingField(
                    label: "Letterboxd username",
                    text: $controller.rssUsername,
                    contentType: .username,
                    submitLabel: .done,
                    onSubmit: {
                        showUnmatched = false
                        controller.syncDiaryRSS(app: app)
                    }
                ) {
                    if !controller.rssUsername.isEmpty {
                        Button {
                            controller.rssUsername = ""
                            controller.persistUsername(to: app.prefs)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Palette.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear username")
                    }
                }
                .accessibilityIdentifier("letterboxdUsernameField")

                Button {
                    showUnmatched = false
                    controller.syncDiaryRSS(app: app)
                } label: {
                    Text("Sync RSS")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, Spacing.m)
                        .frame(height: AccountTheme.fieldHeight)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .fill(canSyncRSS ? Palette.brand : Palette.elevated)
                        )
                }
                .buttonStyle(PressableStyle())
                .disabled(!canSyncRSS)
                .accessibilityIdentifier("letterboxdSyncRSSButton")
            }

            if let lastSync = controller.lastRSSSync {
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    AccountHelperText(
                        text: "Last synced \(lastSync.formatted(.relative(presentation: .named, unitsStyle: .wide)))",
                        ok: true
                    )
                }
            }
        }
    }

    private var canSyncRSS: Bool {
        !controller.isWorking && !controller.rssUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Progress Bar

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .center, spacing: Spacing.s) {
                Text(progressHeading)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Spacer()
                AccountTextButton("Cancel") {
                    controller.cancel()
                }
                .accessibilityIdentifier("letterboxdCancelButton")
            }

            GeometryReader { geo in
                let fraction = progressFraction
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                        .fill(Palette.elevated)
                    RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                        .fill(Palette.brand)
                        .frame(width: max(fraction > 0 ? 4 : 0, geo.size.width * fraction))
                        .animation(reduceMotion ? nil : Motion.progress, value: fraction)
                }
            }
            .frame(height: 6)

            if case .matching(let progress) = controller.phase, !progress.currentTitle.isEmpty {
                Text(progress.currentTitle)
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(Spacing.m)
        .background(
            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                .fill(Palette.chrome)
        )
    }

    private var progressHeading: String {
        switch controller.phase {
        case .parsing: "Reading Letterboxd data…"
        case .matching(let p): "Matching \(p.completed) of \(p.total)…"
        case .merging: "Merging into library…"
        default: ""
        }
    }

    private var progressFraction: Double {
        switch controller.phase {
        case .parsing: 0.05
        case .matching(let p): max(0.05, p.fraction * 0.9)
        case .merging: 0.98
        default: 0
        }
    }

    // MARK: Status & Unmatched Summary

    @ViewBuilder
    private var statusSection: some View {
        switch controller.phase {
        case .idle, .parsing, .matching, .merging:
            EmptyView()
        case .cancelled:
            AccountHelperText(text: "Import cancelled.")
        case .failed(let message):
            AccountErrorText(text: message)
        case .completed(let summary):
            VStack(alignment: .leading, spacing: Spacing.m) {
                AccountHelperText(text: summaryHeadline(summary), ok: true)

                // Square-cornered summary chips (Radius.chip, never Capsule).
                WrappingChips {
                    if summary.watchedAdded > 0 {
                        statChip("+\(summary.watchedAdded) watched", accent: true)
                    }
                    if summary.watchlistAdded > 0 {
                        statChip("+\(summary.watchlistAdded) watchlist", accent: true)
                    }
                    if summary.ratingsAdded > 0 {
                        statChip("+\(summary.ratingsAdded) ratings", accent: true)
                    }
                    if summary.alreadyPresent > 0 {
                        statChip("\(summary.alreadyPresent) already in library", accent: false)
                    }
                    if !summary.unmatched.isEmpty {
                        statChip("\(summary.unmatched.count) unmatched", accent: false)
                    }
                }

                if !summary.unmatched.isEmpty {
                    unmatchedSection(summary.unmatched)
                }
            }
            .transition(Motion.pop(reduceMotion))
        }
    }

    private func summaryHeadline(_ summary: LetterboxdImportSummary) -> String {
        switch summary.source {
        case .file(let name):
            if summary.totalAdded == 0 {
                return "Everything in \(name) is already up to date."
            }
            return "Imported from \(name)."
        case .diaryRSS(let user):
            if summary.totalAdded == 0 {
                return "Diary RSS for \(user) is up to date."
            }
            return "Synced diary RSS for \(user)."
        }
    }

    private func statChip(_ text: String, accent: Bool) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(accent ? Palette.brandBright : Palette.textSecondary)
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, Spacing.xs)
            .background(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .fill(accent ? Palette.wash : Palette.elevated)
            )
    }

    private func unmatchedSection(_ items: [LetterboxdUnmatchedFilm]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Button {
                withAnimation(Motion.snappy(reduceMotion)) {
                    showUnmatched.toggle()
                }
            } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: showUnmatched ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold))
                    Text("Unmatched titles (\(items.count))")
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(Palette.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("letterboxdUnmatchedToggle")

            if showUnmatched {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    ForEach(items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                            Text(item.title)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Palette.textPrimary)
                                .lineLimit(1)
                            if let year = item.year {
                                Text(String(year))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Palette.textSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                                            .fill(Palette.elevated)
                                    )
                            }
                            Spacer(minLength: Spacing.xs)
                            Text(item.reason)
                                .font(.caption2)
                                .foregroundStyle(Palette.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(Spacing.m)
                .background(
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .fill(Palette.chrome)
                )
                .transition(Motion.pop(reduceMotion))
            }
        }
    }
}

/// Simple wrapping flow layout for square-cornered summary chips.
private struct WrappingChips: Layout {
    var spacing: CGFloat = Spacing.s

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: usedWidth, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
