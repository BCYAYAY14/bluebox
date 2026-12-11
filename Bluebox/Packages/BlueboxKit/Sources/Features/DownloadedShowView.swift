import DesignSystem
import Domain
import Downloads
import SwiftUI

/// A downloaded show, from its poster on the Downloads tab: the backdrop
/// and name, the show's Download Rules card, then its episodes by season,
/// each heading saying how many are in ("1 of 3 downloaded · 1.24 GB").
/// Watched ones dim; one downloading says so over a thin bar. The name
/// moves to the bar once it scrolls away. Tap an episode to play; its menu
/// deletes it.
struct DownloadedShowView: View {
    /// One season's download IDs, in episode order.
    struct SeasonIDs: Identifiable, Equatable {
        let number: Int
        let ids: [String]
        var id: Int { number }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesTopNav) private var usesTopNav
    let seriesKey: MediaKey
    let title: String
    let artworkURL: URL?

    /// Download IDs by season, in episode order: only changes when episodes come or go.
    @State private var seasons: [SeasonIDs] = []
    /// What's in so far, by season: the heading's count and size.
    @State private var doneBySeason: [Int: SeasonDone] = [:]
    /// The episodes' keys in the seasons' order, kept with them so Up Next
    /// doesn't look each download up (behind a lock) on every redraw.
    @State private var episodeKeys: [MediaKey] = []
    @State private var backdrop: URL?
    @State private var progress: [MediaKey: WatchProgress] = [:]
    @State private var episodes: [MediaKey: Episode] = [:]
    @State private var width: CGFloat = 390
    /// iPhone: the bar's small title shows only once the big one has scrolled away.
    @State private var nameScrolledAway = false

    /// One season's finished episodes and their size.
    struct SeasonDone: Equatable {
        var count = 0
        var bytes: Int64 = 0
    }

    var body: some View {
        let inset = Spacing.pageInset(for: width)
        let upNext = upNextKey
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                // One column: the ⋯ above, the rules card and the episodes share its right edge.
                VStack(alignment: .leading, spacing: Spacing.l) {
                    ShowDownloadRulesCard(series: seriesKey, showName: title)
                    ForEach(seasons) { season in
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                                Text(season.number == 0 ? "Specials" : "Season \(season.number)")
                                    .font(Typography.rowTitle).foregroundStyle(Palette.textPrimary)
                                Text(verbatim: Self.seasonDetail(total: season.ids.count, done: doneBySeason[season.number] ?? .init()))
                                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                            ForEach(season.ids, id: \.self) { id in
                                DownloadedEpisodeRow(id: id, episodes: episodes, progress: progress, upNext: upNext)
                            }
                        }
                    }
                    if seasons.isEmpty {
                        Text("No episodes of \(title) are downloaded.")
                            .font(.footnote).foregroundStyle(Palette.textTertiary)
                    }
                }
                .padding(.horizontal, inset)
                .padding(.top, Spacing.m)
                .frame(maxWidth: DownloadsLayout.column + inset * 2, alignment: .leading)
            }
            .padding(.bottom, Spacing.xxl)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onScrollGeometryChange(for: Bool.self) { geo in
            geo.contentOffset.y + geo.contentInsets.top > headerHeight - 24
        } action: { _, away in
            if away != nameScrolledAway { nameScrolledAway = away }
        }
        // A deleted episode slides out and an Undo brings it back the same way.
        .animation(Motion.standard(reduceMotion), value: seasons)
        // The seasons change when episodes come, go or finish, not with progress.
        .background { DownloadsChangeObserver(followsProgress: false) { await reloadDownloads() } }
        .task(id: app.libraryRevision) { await loadProgress() }
        .task { await loadArtworkAndNames() }
        .blueboxScreen()
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            #if os(iOS)
            // The name is already big over the picture: the bar shows it only once that's gone.
            if !usesTopNav {
                ToolbarItem(placement: .principal) {
                    Text(title).font(.headline).lineLimit(1)
                        .opacity(nameScrolledAway ? 1 : 0)
                        .animation(Motion.standard(reduceMotion), value: nameScrolledAway)
                        .accessibilityHidden(!nameScrolledAway)
                }
            }
            #endif
            // A flat Bluebox button: no system glass behind the ⋯'s own circle.
            if !usesTopNav {
                if #available(iOS 26.0, macOS 26.0, *) {
                    ToolbarItem(placement: .primaryAction) { actions }.sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .primaryAction) { actions }
                }
            }
        }
    }

    /// Asks in Bluebox's own dialog, as the rest of the app does.
    private func confirmDeleteAll() {
        app.alert = AppAlert(title: "Delete every download of \(title)?", message: String(localized: "Every saved episode is removed from this device. You can download them again later."), actions: [
            .init(String(localized: "Delete All Episodes"), role: .primary) { [app, seriesKey, dismiss] in
                app.removeDownloads(app.shownDownloads().filter { $0.mediaKey?.seriesKey == seriesKey })
                dismiss()
            },
            .init(String(localized: "Cancel"), role: .cancel),
        ])
    }

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkView(url: backdrop ?? artworkURL, fallbackTitle: title, kind: .backdrop, pixelWidth: Int(min(width, 1200) * 2),
                        showsFallbackTitle: false)
                .frame(maxWidth: .infinity)
                .frame(height: headerHeight)
                .clipped()
            LinearGradient(colors: [.clear, Palette.background], startPoint: .center, endPoint: .bottom)
            HStack(alignment: .lastTextBaseline) {
                Text(title)
                    .font(Typography.display(compact: width < 600))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                // Under the top bar (Mac, iPad) the ⋯ sits beside the name: a
                // window-toolbar item lands over the top bar's profile button.
                if usesTopNav {
                    Spacer()
                    actions
                }
            }
            .padding(.horizontal, Spacing.pageInset(for: width))
            .padding(.bottom, Spacing.xs)
            .frame(maxWidth: DownloadsLayout.column + Spacing.pageInset(for: width) * 2, alignment: .leading)
        }
        .frame(height: headerHeight)
    }

    private var headerHeight: CGFloat { min(max(width * 0.42, 160), 320) }

    private var actions: some View {
        BlueboxMenu("Show Actions") {
            BlueboxMenuSection {
                if let last = seasons.last?.ids.last.flatMap({ app.downloads.record(id: $0)?.mediaKey }) {
                    BlueboxMenuButton("Download Next 3 Episodes", systemImage: "square.stack.3d.down.forward") {
                        Task { await app.downloadNextEpisodesAnnounced(after: last, showTitle: title) }
                    }
                }
            }
            BlueboxMenuSection {
                BlueboxMenuButton("Delete All Episodes…", systemImage: "trash", role: .destructive) { confirmDeleteAll() }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Palette.glassFill))
                .overlay(Circle().strokeBorder(.white.opacity(0.12)))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .fixedSize()
        .accessibilityLabel("Show Actions")
    }

    /// Beside "Season 2": "3 episodes · 4.2 GB" once they're all in, or
    /// "1 of 3 downloaded · 1.2 GB" (the size of what's in) while some are
    /// coming, as the show's poster on Downloads says "1 of 3 in".
    static func seasonDetail(total: Int, done: SeasonDone) -> String {
        let count = done.count < total ? "\(done.count) of \(total) downloaded" : total == 1 ? "1 episode" : "\(total) episodes"
        return [count, done.bytes > 0 ? Formatters.bytes(done.bytes) : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// The first downloaded episode, in order, that you haven't finished.
    private var upNextKey: MediaKey? {
        episodeKeys.first { progress[$0]?.isCompleted != true }
    }

    private func reloadDownloads() async {
        let pending = PendingDownloadDeletes.shared
        let records = app.shownDownloads().filter { $0.mediaKey?.seriesKey == seriesKey && !pending.contains($0.id) }
        let grouped = Dictionary(grouping: records) { $0.mediaKey?.episodeNumbers?.season ?? 0 }
        // Specials (season 0) sit after numbered seasons, matching SeasonPicker.
        let orderedKeys = grouped.keys.sorted { a, b in
            if a == 0 { return false }
            if b == 0 { return true }
            return a < b
        }
        let fresh = orderedKeys.map { n in
            SeasonIDs(number: n, ids: grouped[n]!.sorted { ($0.mediaKey?.episodeNumbers?.episode ?? 0) < ($1.mediaKey?.episodeNumbers?.episode ?? 0) }
                .map(\.id))
        }
        if fresh.map(\.ids) != seasons.map(\.ids) { seasons = fresh }
        let byID = Dictionary(records.map { ($0.id, $0.mediaKey) }, uniquingKeysWith: { a, _ in a })
        let keys = fresh.flatMap(\.ids).compactMap { byID[$0] ?? nil }
        if keys != episodeKeys { episodeKeys = keys }
        let done = grouped.mapValues { list in
            list.filter { $0.state == .completed }.reduce(into: SeasonDone()) { d, r in
                d.count += 1
                d.bytes += r.expectedBytes ?? r.receivedBytes
            }
        }
        if done != doneBySeason { doneBySeason = done }
    }

    private func loadProgress() async {
        let list = (try? await app.store.progress(forSeries: seriesKey)) ?? []
        progress = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
    }

    /// The show's backdrop and its episodes' names and stills (cached by the metadata provider).
    private func loadArtworkAndNames() async {
        if let t = await app.title(for: seriesKey) { backdrop = app.imageURL(t.backdrop, width: 1280) }
        var found: [MediaKey: Episode] = [:]
        let numbers = Set(app.shownDownloads().compactMap { r in r.mediaKey?.seriesKey == seriesKey ? r.mediaKey?.episodeNumbers?.season : nil })
        for n in numbers.sorted() {
            guard let season = try? await app.metadata.season(n, of: seriesKey) else { continue }
            for ep in season.episodes { found[ep.key] = ep }
        }
        // Names arrive after the rows are drawn: "Episode 3" eases into "E3 · Name".
        withAnimation(Motion.standard(reduceMotion)) { episodes = found }
    }
}

/// One episode on a downloaded show's page: its still with a play mark,
/// "E2 · Name", then "Up next", "Watched" or how far along it is, and the
/// size. Reads its own download's progress.
struct DownloadedEpisodeRow: View {
    @Environment(AppModel.self) private var app
    let id: String
    let episodes: [MediaKey: Episode]
    let progress: [MediaKey: WatchProgress]
    let upNext: MediaKey?
    @State private var menuOpen = false
    @State private var gate = QuickActionGate()

    var body: some View {
        let _ = app.downloadsRevision
        if let r = app.downloads.record(id: id), let key = r.mediaKey {
            let ep = episodes[key]
            let watched = progress[key]?.isCompleted == true
            Button {
                guard !gate.consumeHold() else { return }
                if r.state == .completed { Task { await app.playDownloadChecked(r) } } else { menuOpen = true }
            } label: {
                HStack(spacing: Spacing.m) {
                    thumbnail(r, still: ep?.still)
                        // Watched ones step back, so what's left to watch stands out.
                        .opacity(watched && r.state == .completed ? 0.55 : 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title(r, ep)).font(.subheadline.weight(.semibold))
                            .foregroundStyle(watched && r.state == .completed ? Palette.textSecondary : Palette.textPrimary)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        HStack(spacing: 4) {
                            if key == upNext, r.state == .completed {
                                Text("Up next").foregroundStyle(Palette.brandBright)
                                Text("·")
                            }
                            if watched, r.state == .completed {
                                Image(systemName: "checkmark").font(.caption2.weight(.bold)).accessibilityHidden(true)
                            }
                            Text(detail(r, watched: watched))
                                .foregroundStyle(r.isFailed ? SwarmHealth.fair : Palette.textSecondary)
                        }
                        .font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        // Still coming: its progress under the words, not on the picture.
                        if r.state == .downloading || r.state == .paused {
                            EdgeProgressBar(fraction: r.fraction ?? 0, height: 3,
                                            tint: r.state == .downloading ? Palette.brand : Palette.textTertiary)
                                .clipShape(Capsule())
                                .frame(maxWidth: 220)
                                .padding(.top, 3)
                                .animation(Motion.progress, value: r.fraction)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .blueboxMenu(isPresented: $menuOpen, title: title(r, ep)) { DownloadActions.menu(r, app: app) }
            .opensMenuOnHold($menuOpen, gate: gate)
            .accessibilityElement(children: .combine)
            .accessibilityHint(r.state == .completed ? "Plays the download" : "Shows actions")
            .accessibilityAction(named: "Delete") { app.deleteDownloadWithUndo(r) }
        }
    }

    private func title(_ r: DownloadRecord, _ ep: Episode?) -> String {
        guard let n = r.mediaKey?.episodeNumbers else { return r.subtitle ?? r.title }
        return ep.map { "E\(n.episode) · \($0.name)" } ?? "Episode \(n.episode)"
    }

    /// "Watched · 1.4 GB · 1080p", "Downloading · 42% · 2m left", why it
    /// waits ("Next in line", "Waiting for Wi‑Fi"), "Better version available".
    private func detail(_ r: DownloadRecord, watched: Bool) -> String {
        if r.state != .completed {
            let status = DownloadRowModel(record: r, stats: app.downloads.liveStats(r.id), wait: app.downloads.wait(r.id)).status
            return r.state == .downloading ? "Downloading · " + status : status
        }
        if app.upgradeOffer(for: r) != nil { return "Better version available" }
        return [watched ? "Watched" : nil, r.expectedBytes.map(Formatters.bytes), r.origin.resolution].compactMap { $0 }
            .joined(separator: " · ")
    }

    private func thumbnail(_ r: DownloadRecord, still: Artwork?) -> some View {
        let w: CGFloat = 112, h = (w * 9 / 16).rounded()
        return ZStack(alignment: .bottom) {
            ArtworkView(url: still.flatMap { app.imageURL($0, width: w) } ?? r.artworkURL, fallbackTitle: r.title, kind: .still,
                        pixelWidth: Int(w * 2), showsFallbackTitle: false)
                .frame(width: w, height: h)
            // Play only on what plays: one still coming has no mark.
            if r.state == .completed {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(.black.opacity(0.4), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .accessibilityHidden(true)
    }
}
