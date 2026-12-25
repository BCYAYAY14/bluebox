import Addons
import DesignSystem
import Domain
import Downloads
import Playback
import SwiftUI
import SystemSnapshot
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The Downloads tab: a queue card at the top (overall progress and storage
/// as rings, what's running, speed, time left, network and free space; tap
/// for the queue), then your downloads as posters: Shows, each with its
/// episode count and opening the show's page, and Movies. The ⋯ menu sits
/// at the top. Smart Downloads is set in Settings › Downloads and each
/// show's Download Rules, not here.
///
/// Performance: this screen only re-renders when downloads come, go or
/// finish. Progress ticks reach the queue card and rows, which read
/// `downloadsRevision` in their own bodies.
struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.usesTopNav) private var usesTopNav
    @Environment(\.selectTab) private var selectTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shelves = DownloadShelves.make([])
    /// Any download at all, finished or not (the empty state otherwise).
    @State private var hasDownloads = false
    @State private var importing = false
    @State private var visible = false
    @State private var width: CGFloat = 390

    enum Confirmation: Identifiable {
        case deleteAll([DownloadRecord])
        case deleteWatched([DownloadRecord])
        case deleteShow(title: String, [DownloadRecord])
        var id: String {
            switch self {
            case .deleteAll: "all"
            case .deleteWatched: "watched"
            case .deleteShow(let t, _): "show." + t
            }
        }
    }

    // The top bar tracks the tab's route path. Manage Downloads in Settings
    // has its own stack, with a different path type and a system back button.
    @ViewBuilder private func downloadLink<Label: View>(_ route: Route, @ViewBuilder label: () -> Label) -> some View {
        if usesTopNav {
            NavigationLink(value: route, label: label)
        } else {
            NavigationLink { RouteDestination(route: route).modifier(SettingsDetailBack()) } label: { label() }
        }
    }

    var body: some View {
        let inset = Spacing.pageInset(for: width)
        let poster: CGFloat = width < 500 ? 108 : width < 900 ? 128 : 144
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.l) {
                if usesTopNav { titleRow }
                if app.offersEveryonesDownloads { whoseRow }
                if hasDownloads {
                    downloadLink(.downloadQueue) { DownloadQueueCard() }
                        .buttonStyle(PressableStyle())
                        .frame(maxWidth: DownloadsLayout.column, alignment: .leading)
                        .accessibilityIdentifier("downloadsQueueCard")
                    if !shelves.shows.isEmpty || !shelves.movies.isEmpty {
                        downloadLink(.missingCaptions) {
                            Label("Missing Subtitles", systemImage: "captions.bubble")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
                if !hasDownloads {
                    emptyState
                } else if shelves.shows.isEmpty && shelves.movies.isEmpty {
                    Text("Finished downloads appear here.")
                        .font(.footnote).foregroundStyle(Palette.textTertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, Spacing.xl)
                }
            }
            .padding(.horizontal, inset)
            .padding(.bottom, Spacing.s)

            if !shelves.shows.isEmpty {
                shelf("Shows", inset: inset) {
                    ForEach(shelves.shows) { show in
                        DownloadShowPoster(show: show, width: poster) {
                            ask(.deleteShow(title: show.title, show.rows.map(\.record)))
                        }
                        .overlay(alignment: .topLeading) { owners(show.rows.map(\.record)) }
                        .raiseOnHover()
                    }
                }
            }
            if !shelves.movies.isEmpty {
                shelf("Movies", inset: inset) {
                    ForEach(shelves.movies) { row in
                        DownloadPoster(model: row, width: poster).id(row.id)
                            .overlay(alignment: .topLeading) { owners([row.record]) }
                            .raiseOnHover()
                    }
                }
            }
            Color.clear.frame(height: Spacing.xxl)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(Motion.standard(reduceMotion), value: shelves.ids)
        // The first download (or the last one going) swaps the empty state
        // for the queue card: a crossfade, not a cut.
        .animation(Motion.standard(reduceMotion), value: hasDownloads)
        .reportsHeaderScroll()
        // The shelves change when downloads come, go or finish, not with progress.
        .background { DownloadsChangeObserver(followsProgress: false) { await reload() } }
        .onChange(of: app.downloadsShowEveryone) { Task { await reload() } }
        .onChange(of: app.currentProfileID) { Task { await reload() } }
        .blueboxScreen()
        .navigationTitle("Downloads")
        #if !os(tvOS)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.blueboxDownload]) { result in
            if case .success(let url) = result { app.previewDownload(url) }
        }
        #endif
        .toolbar {
            // Under the top bar (Mac, iPad) the menu sits beside the page title
            // instead: a window-toolbar item lands over the top bar's profile button.
            // Its own item with no shared glass behind it: the ⋯ draws its own
            // circle, and the system capsule around it read as a second ring.
            if offersActions && !usesTopNav {
                if #available(iOS 26.0, macOS 26.0, *) {
                    ToolbarItem(placement: .primaryAction) { actionsMenu }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .primaryAction) { actionsMenu }
                }
            }
        }
        .onAppear { visible = true; updateScreenAwake() }
        .onDisappear { visible = false; updateScreenAwake() }
    }

    private static func bytes(_ list: [DownloadRecord]) -> Int64 { list.reduce(0) { $0 + ($1.expectedBytes ?? $1.receivedBytes) } }

    // MARK: Page

    private var emptyState: some View {
        VStack(spacing: 0) {
            StateMessage(systemImage: "arrow.down.circle", title: "No downloads yet",
                         message: "Download a movie or an episode to watch it offline. Files in your own folders already play offline.")
            // Netflix's next step: go and pick something.
            Button("Find Something to Download") { selectTab(.home) }
                .buttonStyle(PlayButtonStyle())
                .accessibilityIdentifier("findSomethingToDownload")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Spacing.xxxl)
    }

    /// Mine and Everyone's (DECISIONS.md, downloads per profile, question 8 A):
    /// chips, as Library and New & Hot choose, not a segmented control.
    private var whoseRow: some View {
        @Bindable var app = app
        return HStack(spacing: Spacing.s) {
            CategoryChip("Mine", selected: !app.downloadsShowEveryone) { app.downloadsShowEveryone = false }
            CategoryChip("Everyone's", selected: app.downloadsShowEveryone) { app.downloadsShowEveryone = true }
            Spacer(minLength: 0)
        }
        .accessibilityIdentifier("downloadsWhose")
    }

    /// The profiles that have a download, as small badges on its poster
    /// (only with more than one profile). A shared one is stored once.
    @ViewBuilder private func owners(_ records: [DownloadRecord]) -> some View {
        if app.showsSharedTags {
            let ids = records.reduce(into: Set<String>()) { $0.formUnion($1.owners ?? Set(app.profiles.map(\.id))) }
            let who = app.profiles.filter { !$0.isRemoved && ids.contains($0.id) }
            HStack(spacing: -4) {
                ForEach(who.prefix(4)) { p in
                    ProfileBadge(symbol: p.symbol, color: p.color, size: 16)
                        .overlay(RoundedRectangle(cornerRadius: 3.2, style: .continuous).strokeBorder(.black.opacity(0.5), lineWidth: 1))
                }
            }
            .padding(6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: who.map(\.name).joined(separator: ", ")))
            .allowsHitTesting(false)
        }
    }

    private var offersActions: Bool {
        #if os(tvOS)
        hasDownloads
        #else
        true
        #endif
    }

    private var titleRow: some View {
        HStack(alignment: .center) {
            Text("Downloads").font(Typography.pageTitle).accessibilityAddTraits(.isHeader)
            Spacer()
            if offersActions { actionsMenu }
        }
        .padding(.top, Spacing.s)
    }

    @ViewBuilder private func shelf<Content: View>(_ title: String, inset: CGFloat,
                                                    @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(ui: title).font(Typography.rowTitle).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Spacing.m) { content() }
                    .padding(.horizontal, inset)
                    .padding(.vertical, Spacing.s)  // room for the hover zoom, as on Home
            }
            .scrollIndicators(.hidden)
        }
        .padding(.bottom, Spacing.l)
    }

    private var actionsMenu: some View {
        BlueboxMenu("Manage Downloads") {
            #if !os(tvOS)
            BlueboxMenuButton("Import Bluebox File…", systemImage: "square.and.arrow.down") { importing = true }
            #endif
            if hasDownloads { queueActions }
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
        .help("Manage Downloads")
        .accessibilityLabel("Manage Downloads")
        .accessibilityIdentifier("downloadsActions")
    }

    @BlueboxMenuBuilder private var queueActions: [BlueboxMenuEntry] {
        let queue = app.downloads.queue()
        BlueboxMenuSection {
            BlueboxMenuButton("Pause All", systemImage: "pause", disabled: !queue.contains(where: \.isActive)) {
                app.pauseAllDownloads()
            }
            BlueboxMenuButton("Resume All", systemImage: "arrow.down",
                              disabled: !queue.contains { $0.state == .paused || $0.isFailed }) {
                app.resumeAllDownloads()
            }
        }
        BlueboxMenuSection {
            BlueboxMenuButton("Delete Watched…", systemImage: "eye") {
                Task {
                    let watched = await app.watchedDownloads()
                    if watched.isEmpty {
                        app.alert = AppAlert(title: "Nothing to delete", message: "None of your downloads has been watched to the end.")
                    } else {
                        ask(.deleteWatched(watched))
                    }
                }
            }
            BlueboxMenuButton("Delete All…", systemImage: "trash", role: .destructive) {
                ask(.deleteAll(app.shownDownloads()))
            }
        }
    }

    /// Asks in Bluebox's own dialog, as the rest of the app does, not the system's.
    private func ask(_ c: Confirmation) {
        let (title, message, button): (String, String, String), list: [DownloadRecord]
        let everyone = app.downloadsShowEveryone && app.offersEveryonesDownloads
        let sharedStay = app.showsSharedTags && !everyone
        var everything = false
        if case .deleteAll = c { everything = everyone }
        switch c {
        case .deleteAll(let all):
            list = all
            (title, message, button) = (String(localized: "Delete all downloads?"),
                                        "\(all.count) download\(all.count == 1 ? "" : "s") and \(Formatters.bytes(Self.bytes(all))) will be removed from this device, including unfinished ones."
                                        + (sharedStay ? " Ones another profile also has stay for them." : ""),
                                        String(localized: "Delete All Downloads"))
        case .deleteWatched(let watched):
            list = watched
            (title, message, button) = ("Delete \(watched.count) watched download\(watched.count == 1 ? "" : "s")?",
                                        "Frees \(Formatters.bytes(Self.bytes(watched))). Movies and episodes you finished watching.",
                                        "Delete \(watched.count) Watched")
        case .deleteShow(let show, let episodes):
            list = episodes
            (title, message, button) = ("Delete every download of \(show)?",
                                        "Frees \(Formatters.bytes(Self.bytes(episodes))) on this device.",
                                        "Delete \(episodes.count) Episode\(episodes.count == 1 ? "" : "s")")
        }
        app.alert = AppAlert(title: title, message: message, actions: [
            // Delete All under Everyone's empties the device; anything else is
            // this profile letting go (`removeDownloads`).
            .init(button, role: .primary) { [app, everything] in
                if everything { app.deleteDownloads(list) } else { app.removeDownloads(list) }
            },
            .init(String(localized: "Cancel"), role: .cancel),
        ])
    }

    /// Rebuilds the shelves from finished downloads. Progress ticks change
    /// nothing here, so the comparison leaves the page alone.
    private func reload() async {
        let pending = PendingDownloadDeletes.shared
        // A download deleted a moment ago is gone from here while its Undo is offered.
        // The watching profile's, or everyone's (downloads per profile).
        let all = app.shownDownloads().filter { !pending.contains($0.id) }
        // Unfinished ones too, so a show's poster can say how many more are coming.
        let fresh = DownloadShelves.make(all.map { DownloadRowModel(record: $0, stats: nil, wait: nil) })
        if fresh.ids != shelves.ids || fresh.movies != shelves.movies || fresh.shows.map(\.coming) != shelves.shows.map(\.coming) {
            shelves = fresh
        }
        if hasDownloads != !all.isEmpty { hasDownloads = !all.isEmpty }
        updateScreenAwake()
    }

    /// Settings › Downloads › Keep Screen Awake: the screen stays on while
    /// you're watching torrents download here (without background downloading
    /// they stop when the screen locks).
    private func updateScreenAwake() {
        #if os(iOS)
        let keepAwake = visible && app.downloadSettings.keepScreenAwake && app.downloads.hasActiveTorrents
        if UIApplication.shared.isIdleTimerDisabled != keepAwake { UIApplication.shared.isIdleTimerDisabled = keepAwake }
        #endif
    }
}

/// Runs `action` whenever downloads change (and when a delete's Undo runs
/// out), from its own body: the screen holding it doesn't re-render on
/// every progress tick, only when `action` changes its state.
struct DownloadsChangeObserver: View {
    @Environment(AppModel.self) private var app
    /// A tab kept alive behind the visible one doesn't follow downloads; it
    /// catches up as it comes back.
    @Environment(\.isTabVisible) private var isTabVisible
    /// False: only when a download comes, goes, changes state or changes
    /// hands, for lists that progress ticks don't change.
    var followsProgress = true
    let action: () async -> Void

    var body: some View {
        let revision = followsProgress ? app.downloadsRevision : app.downloadsMembershipRevision
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: isTabVisible ? "\(revision)-\(PendingDownloadDeletes.shared.revision)" : "hidden") {
                guard isTabVisible else { return }
                await action()
            }
    }
}

// MARK: - Queue card

/// Everything in progress at a glance, for the queue card. Pure, so it's tested directly.
struct DownloadQueueSummary: Equatable {
    var downloading = 0
    var queued = 0
    var paused = 0
    var failed = 0
    /// Over downloads whose size is known: the ring.
    var receivedBytes: Int64 = 0
    var expectedBytes: Int64 = 0
    /// What the queued and running ones still have to fetch: time left.
    /// Paused and failed ones won't come by themselves, so they don't count.
    var remainingBytes: Int64 = 0
    /// A queued or running download doesn't know its size yet (a torrent
    /// before its file list), so there's no honest time left.
    var sizesUnknown = false
    var bytesPerSecond: Double = 0
    /// Why the queue isn't moving, when nothing transfers.
    var waitReason: String?

    init(queue: [DownloadRecord], stats: (String) -> DownloadLiveStats?, wait: (String) -> DownloadWait?) {
        for r in queue {
            switch r.state {
            case .downloading: downloading += 1
            case .queued: queued += 1
            case .paused: paused += 1
            case .failed: failed += 1
            case .completed: continue
            }
            let working = r.isActive
            if let e = r.expectedBytes, e > 0 {
                receivedBytes += min(r.receivedBytes, e)
                expectedBytes += e
                if working { remainingBytes += max(e - r.receivedBytes, 0) }
            } else if working {
                // What's arrived isn't the size: leave it out rather than show it nearly done.
                sizesUnknown = true
            }
            if r.state == .downloading { bytesPerSecond += stats(r.id)?.bytesPerSecond ?? 0 }
        }
        if downloading == 0, queued > 0 {
            // The first waiting download's reason speaks for the queue ("Waiting for Wi‑Fi").
            waitReason = queue.first { $0.state == .queued }.flatMap { wait($0.id) }.map(\.message)
        }
    }

    var isEmpty: Bool { downloading + queued + paused + failed == 0 }
    var fraction: Double { expectedBytes > 0 ? Double(receivedBytes) / Double(expectedBytes) : 0 }

    /// "3 downloading · 2 waiting", "2 paused", "All downloads finished".
    var headline: String {
        var parts: [String] = []
        if downloading > 0 { parts.append("\(downloading) downloading") }
        if queued > 0 { parts.append("\(queued) waiting") }
        if paused > 0 { parts.append("\(paused) paused") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.isEmpty ? "All downloads finished" : parts.joined(separator: " · ")
    }

    /// "8.4 MB/s · about 12 min left", or why it waits.
    var detail: String? {
        if downloading > 0 {
            var parts = ["\(Formatters.bytes(Int64(bytesPerSecond)))/s"]
            if bytesPerSecond > 1_000, remainingBytes > 0, !sizesUnknown {
                parts.append("about " + Formatters.remaining(Double(remainingBytes) / bytesPerSecond))
            }
            return parts.joined(separator: " · ")
        }
        return waitReason
    }
}

/// The card at the top of Downloads: what's running and how fast, one bar
/// for the whole queue, and the space downloads use (and why they wait).
/// Reads download progress in its own body, so ticks re-render only this.
struct DownloadQueueCard: View {
    @Environment(AppModel.self) private var app
    /// Hidden behind another tab, it skips progress ticks and stops walking the folder.
    @Environment(\.isTabVisible) private var isTabVisible
    @State private var storage: DownloadStorage?
    @State private var hovering = false

    var body: some View {
        let _ = isTabVisible ? app.downloadsRevision : 0
        let manager = app.downloads
        let summary = DownloadQueueSummary(queue: manager.queue(), stats: manager.liveStats, wait: manager.wait)
        HStack(spacing: Spacing.m) {
            Image(systemName: summary.isEmpty ? "checkmark" : summary.downloading > 0 ? "arrow.down" : "pause.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(summary.downloading > 0 ? Palette.brandBright : Palette.textSecondary)
                .frame(width: 40, height: 40)
                .background(Palette.elevated, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.headline).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    .contentTransition(.numericText())
                    .animation(Motion.progress, value: summary.headline)
                // Always there (a blank line when there's nothing to say), so the
                // card keeps its height as downloads start and stop.
                Text(verbatim: summary.detail ?? " ").font(.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                    .contentTransition(.numericText())
                    // Ticks carry no animation of their own: this rolls the speed and time left.
                    .animation(Motion.progress, value: summary.detail)
                    .accessibilityHidden(summary.detail == nil)
                // The whole queue's progress, in one bar: the only one on the card.
                EdgeProgressBar(fraction: summary.isEmpty ? 1 : summary.fraction, height: 4,
                                tint: summary.downloading > 0 ? Palette.brand : Palette.textTertiary)
                    .clipShape(Capsule())
                    .animation(Motion.progress, value: summary.fraction)
                    .padding(.vertical, 4)
                    .accessibilityHidden(true)
                Text(verbatim: storageLine).font(.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
            }
            .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(Spacing.m)
        // Lifts a shade under the pointer (Mac, iPad), like rows elsewhere, so it reads as something to click.
        .background(hovering ? Palette.elevated : Palette.surface, in: RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(Palette.edge))
        .contentShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the download queue")
        .task(id: isTabVisible) {
            // Walking the folder is cheap but not free: every few seconds while shown.
            while isTabVisible && !Task.isCancelled {
                storage = await Task.detached { manager.storage() }.value
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// "Downloads use 8 GB · 41 GB free", "Downloads use 8 GB of 50 GB", with
    /// "Offline · " or "Mobile data · " first when that's why things wait.
    private var storageLine: String {
        let c = app.downloads.currentConditions
        let network: String? = !c.isOnline ? "Offline" : c.isExpensive ? "Mobile data" : nil
        var space: String?
        if let storage {
            let used = Formatters.bytes(storage.usedBytes)
            if let limit = app.downloadSettings.storageLimitBytes {
                space = "Downloads use \(used) of \(Formatters.bytes(limit))"
            } else {
                space = ["Downloads use \(used)", storage.freeBytes.map { "\(Formatters.bytes($0)) free" }]
                    .compactMap { $0 }.joined(separator: " · ")
            }
        }
        let line = [network, space].compactMap { $0 }.joined(separator: " · ")
        return line.isEmpty ? " " : line
    }
}

/// An icon and text with a tight gap, for one-line captions.
struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

// MARK: - Models

/// One row's data, so rows re-render when speed or the waiting reason changes.
struct DownloadRowModel: Identifiable, Equatable {
    let record: DownloadRecord
    let stats: DownloadLiveStats?
    let wait: DownloadWait?
    var id: String { record.id }

    var episodeLabel: String? {
        record.subtitle ?? record.mediaKey?.episodeNumbers.map { "S\($0.season)·E\($0.episode)" }
    }

    /// One short line: "62% · 2m left", the reason it's waiting, "Paused · 40%",
    /// or why it failed. The speed is in the menu (`speedLine`).
    var status: String {
        let percent = record.fraction.map { "\(Int(($0 * 100).rounded(.down)))%" }
        switch record.state {
        case .queued:
            return wait?.message ?? "Queued"
        case .downloading:
            if let stats, stats.isConnecting { return "Finding peers…" }
            guard stats != nil || record.receivedBytes > 0 else { return "Starting…" }
            var parts = [percent].compactMap { $0 }
            if let stats, let eta = stats.eta(remaining: record.remainingBytes) { parts.append(Formatters.remaining(eta)) }
            return parts.isEmpty ? "Downloading…" : parts.joined(separator: " · ")
        case .paused:
            return "Paused" + (percent.map { " · \($0)" } ?? "")
        case .completed:
            return record.expectedBytes.map(Formatters.bytes) ?? "Downloaded"
        case .failed(let reason):
            return reason
        }
    }

    /// "4.2 MB/s · 12 peers · 1.1 GB of 1.8 GB" while downloading, for the menu.
    var speedLine: String? {
        guard record.state == .downloading, let stats else { return nil }
        var parts: [String] = []
        if stats.bytesPerSecond > 0 { parts.append(Formatters.bytes(Int64(stats.bytesPerSecond)) + "/s") }
        if let peers = stats.peers, peers > 0 { parts.append(peers == 1 ? "1 peer" : "\(peers) peers") }
        if let total = record.expectedBytes, total > 0 {
            parts.append("\(Formatters.bytes(record.receivedBytes)) of \(Formatters.bytes(total))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Measures the Downloads screens share.
enum DownloadsLayout {
    /// The widest the queue card, queue rows and a show's episodes get on a
    /// big window, so bars, buttons and words stay near each other.
    static let column: CGFloat = 760
}

/// The tab's sections: what's still downloading, finished movies, and
/// finished episodes grouped by show.
struct DownloadShelves {
    struct Show: Identifiable, Equatable {
        let id: String
        let title: String
        let artworkURL: URL?
        /// Episodes in order.
        let rows: [DownloadRowModel]
        /// Episodes of the show still downloading, waiting or paused.
        var coming = 0
        var seriesKey: MediaKey { MediaKey(rawValue: id) }
        var seasons: [Int] { Array(Set(rows.compactMap { $0.record.mediaKey?.episodeNumbers?.season })).sorted() }
        var bytes: Int64 { rows.reduce(0) { $0 + ($1.record.expectedBytes ?? $1.record.receivedBytes) } }
        var lastEpisodeKey: MediaKey? { rows.last?.record.mediaKey }

        /// "Season 1 · 3 episodes · 4.1 GB", or "2 seasons · 7 episodes · 9 GB".
        var summary: String {
            let s = seasons
            let seasonText = s.count == 1 ? "Season \(s[0])" : s.isEmpty ? nil : "\(s.count) seasons"
            let n = rows.count
            return [seasonText, n == 1 ? "1 episode" : "\(n) episodes", Formatters.bytes(bytes)]
                .compactMap { $0 }.joined(separator: " · ")
        }

        /// "Season 2 · 3.7 GB" for under a poster, or "Season 2 · 1 of 3 in"
        /// while more are coming, so it agrees with the show's page.
        var shortSummary: String {
            let s = seasons
            let seasonText = s.count == 1 ? (s[0] == 0 ? "Specials" : "Season \(s[0])") : s.isEmpty ? nil : "\(s.count) seasons"
            let amount = coming > 0 ? "\(rows.count) of \(rows.count + coming) in" : Formatters.bytes(bytes)
            return [seasonText, amount].compactMap { $0 }.joined(separator: " · ")
        }
    }

    var active: [DownloadRowModel]
    var movies: [DownloadRowModel]
    var shows: [Show]
    var running: Int { active.filter { $0.record.state == .downloading }.count }
    /// What the page animates on: only changes when downloads come or go.
    var ids: [String] { shows.map { "\($0.id)#\($0.rows.count)" } + movies.map(\.id) }

    static func make(_ rows: [DownloadRowModel]) -> DownloadShelves {
        let active = rows.filter { $0.record.state != .completed }.sorted { $0.record.sortOrder < $1.record.sortOrder }
        let finished = rows.filter { $0.record.state == .completed }
        var series: [MediaKey: [DownloadRowModel]] = [:]
        var movies: [DownloadRowModel] = []
        for row in finished {
            if let s = row.record.mediaKey?.seriesKey { series[s, default: []].append(row) } else { movies.append(row) }
        }
        let shows = series.map { key, rows in
            let sorted = rows.sorted { order($0) < order($1) }
            return Show(id: key.rawValue, title: sorted.first?.record.title ?? "Series",
                        artworkURL: sorted.first { $0.record.artworkURL != nil }?.record.artworkURL, rows: sorted,
                        coming: active.filter { $0.record.mediaKey?.seriesKey == key }.count)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        movies.sort { ($0.record.completedAt ?? $0.record.createdAt) > ($1.record.completedAt ?? $1.record.createdAt) }
        return DownloadShelves(active: active, movies: movies, shows: shows)
    }

    static func order(_ row: DownloadRowModel) -> Int {
        guard let (s, e) = row.record.mediaKey?.episodeNumbers else { return 0 }
        return s * 10_000 + e
    }
}

// MARK: - Posters

/// A finished movie on the Movies shelf: its poster with a small blue
/// check, the title, and its size, or "Better version available" when an
/// upgrade was found. Tap to play; the menu has Swap and Delete.
struct DownloadPoster: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: DownloadRowModel
    let width: CGFloat
    @State private var menuOpen = false
    @State private var gate = QuickActionGate()
    @State private var hovering = false

    private var record: DownloadRecord { model.record }
    private var height: CGFloat { (width * 1.5).rounded() }

    var body: some View {
        let upgrade = app.upgradeOffer(for: record)
        Button {
            guard !gate.consumeHold() else { return }
            if record.state == .completed { Task { await app.playDownloadChecked(record) } } else { menuOpen = true }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    ArtworkView(url: record.artworkURL, fallbackTitle: record.title, kind: .poster, pixelWidth: Int(width * 2))
                        .frame(width: width, height: height)
                    if record.state == .completed { CheckDot(size: 20).padding(6).transition(Motion.pop(reduceMotion, scale: 0.6)) }
                }
                .animation(Motion.snappy(reduceMotion), value: record.state == .completed)
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                // Home's poster hover, a little smaller so it stays clear of the title under it.
                .modifier(PosterHoverLook(on: hovering, scale: 1.05))
                VStack(alignment: .leading, spacing: 1) {
                    Text(record.title).font(.footnote.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    Text(upgrade != nil ? "Better version available" : model.status)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(upgrade != nil ? Palette.brandBright : Palette.textTertiary)
                }
                .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight($hovering)
        .blueboxMenu(isPresented: $menuOpen, title: record.title) { DownloadActions.menu(record, app: app, details: model.speedLine) }
        .opensMenuOnHold($menuOpen, gate: gate)
        .accessibilityLabel([record.title, upgrade != nil ? "Better version available" : "Downloaded"].joined(separator: ", "))
        .accessibilityHint("Plays the download")
        .accessibilityIdentifier("downloadPoster")
    }
}

/// A show on the Shows shelf: its poster with how many episodes are saved
/// ("4 EP"), the name and the season and size. Opens the show's page.
struct DownloadShowPoster: View {
    @Environment(\.pushRoute) private var pushRoute
    let show: DownloadShelves.Show
    let width: CGFloat
    let deleteAll: () -> Void
    @State private var gate = QuickActionGate()
    @State private var hovering = false

    private var route: Route { .downloadedShow(seriesKey: show.seriesKey, title: show.title, artworkURL: show.artworkURL) }

    var body: some View {
        Button {
            guard !gate.consumeHold() else { return }
            pushRoute(route)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkView(url: show.artworkURL, fallbackTitle: show.title, kind: .poster, pixelWidth: Int(width * 2))
                    .frame(width: width, height: (width * 1.5).rounded())
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        Text("\(show.rows.count) EP")
                            .font(.caption2.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .padding(6)
                            .accessibilityHidden(true)
                    }
                    .modifier(PosterHoverLook(on: hovering, scale: 1.05))
                VStack(alignment: .leading, spacing: 1) {
                    Text(show.title).font(.footnote.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    // The episode count is on the badge.
                    Text(show.shortSummary).font(.caption).foregroundStyle(Palette.textTertiary)
                }
                .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .hoverHighlight($hovering)
        // Bluebox's own menu, as on every poster, not the system's.
        .blueboxContextMenu(show.title, gate: gate) {
            BlueboxMenuTitle(show.title, subtitle: show.shortSummary)
            BlueboxMenuSection {
                BlueboxMenuButton("Show Episodes", systemImage: "list.bullet") { pushRoute(route) }
            }
            BlueboxMenuSection {
                BlueboxMenuButton("Delete All Episodes", systemImage: "trash", role: .destructive) { deleteAll() }
            }
        }
        .accessibilityLabel("\(show.title), \(show.summary)")
        .accessibilityHint("Opens the show's downloads")
        .accessibilityIdentifier("downloadShowPoster")
    }
}

// MARK: - Actions

/// The actions a download offers, as a Bluebox menu (tap) and a context menu.
@MainActor
enum DownloadActions {
    #if os(macOS)
    static func showInFinder(_ record: DownloadRecord, app: AppModel) -> BlueboxMenuButton {
        BlueboxMenuButton("Show in Finder", systemImage: "folder") {
            guard let url = app.checkedDownloadURL(record) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
    #endif

    /// - Parameters:
    ///   - details: a line about it (speed, peers, how much is in), shown first.
    ///     A failed download shows why it failed there instead, in full.
    ///   - stalled: a running torrent that gets nothing, so Try Another Release is offered.
    @BlueboxMenuBuilder
    static func menu(_ r: DownloadRecord, app: AppModel, details: String? = nil, stalled: Bool = false) -> [BlueboxMenuEntry] {
        // What it's about first, as on every other poster's menu: opened above a
        // poster it can cover others, and this says which one it belongs to.
        BlueboxMenuTitle(r.title, subtitle: DownloadRowModel(record: r, stats: nil, wait: nil).episodeLabel)
        if let message = r.failureMessage {
            BlueboxMenuAlertBlock(BlueboxMenuAlert(title: String(localized: "Download failed"), message: message))
        } else if let details {
            [BlueboxMenuEntry.note(details)]
        }
        if let offer = app.upgradeOffer(for: r) {
            BlueboxMenuSection("Better version available") {
                BlueboxMenuButton("Swap", systemImage: "arrow.triangle.2.circlepath", subtitle: offer.label) {
                    Task { await app.swapDownload(r, to: offer) }
                }
            }
        }
        BlueboxMenuSection {
            switch r.state {
            case .completed:
                BlueboxMenuButton("Play", systemImage: "play.fill") { Task { await app.playDownloadChecked(r) } }
                #if os(macOS)
                showInFinder(r, app: app)
                #endif
                #if !os(tvOS)
                transfer(r, app: app)
                #endif
            case .downloading, .queued:
                playWhileDownloading(r, app: app)
                BlueboxMenuButton("Pause", systemImage: "pause.fill") { app.pauseDownload(r) }
            case .paused:
                BlueboxMenuButton("Resume", systemImage: "arrow.down") { Task { await app.resumeDownload(r) } }
                playWhileDownloading(r, app: app)
            case .failed:
                if r.suggestsAnotherRelease {
                    tryAnotherRelease(r, app: app)
                }
                BlueboxMenuButton("Retry", systemImage: "arrow.clockwise") { Task { await app.resumeDownload(r) } }
            }
            if stalled && r.isTorrent && r.state == .downloading {
                tryAnotherRelease(r, app: app)
            }
            if r.state == .queued || r.state == .paused || r.isFailed {
                BlueboxMenuButton("Download First", systemImage: "arrow.up.to.line") { app.prioritizeDownload(r) }
            }
            if let key = r.mediaKey, key.episodeNumbers != nil {
                BlueboxMenuButton("Download Next 3 Episodes", systemImage: "square.stack.3d.down.forward") {
                    Task { await app.downloadNextEpisodesAnnounced(after: key, showTitle: r.title) }
                }
            }
            if let key = r.mediaKey {
                let target = key.seriesKey ?? key
                if target.tmdbID != nil || target.imdbID != nil {
                    BlueboxMenuButton("Go to Title", systemImage: "info.circle") {
                        app.handleOpenURL(SystemLink.title(key: target.rawValue, episode: nil).url)
                    }
                }
            }
        }
        mobileData(r, app: app)
        if r.state == .completed {
            ExternalPlayerMenuSection(players: app.externalPlayersForDownloads) { player in
                Task { await app.playDownloadChecked(r, in: player) }
            }
        }
        BlueboxMenuSection {
            BlueboxMenuButton(r.state == .completed ? "Delete Download" : "Cancel Download", systemImage: "trash",
                              role: .destructive) { app.deleteDownloadWithUndo(r) }
        }
    }

    /// Play for a download that isn't in yet: it streams meanwhile.
    @BlueboxMenuBuilder
    static func playWhileDownloading(_ r: DownloadRecord, app: AppModel) -> [BlueboxMenuEntry] {
        if let key = r.mediaKey {
            BlueboxMenuButton("Play", systemImage: "play.fill", subtitle: String(localized: "Streams while it downloads")) {
                Task { await app.play(NowPlayingItem(key: key, title: r.title, subtitle: r.subtitle, artworkURL: r.artworkURL)) }
            }
        }
    }

    @BlueboxMenuBuilder
    static func tryAnotherRelease(_ r: DownloadRecord, app: AppModel) -> [BlueboxMenuEntry] {
        if r.mediaKey != nil {
            BlueboxMenuButton("Try Another Release", systemImage: "arrow.triangle.swap",
                              subtitle: String(localized: "Nobody is sharing this one")) {
                Task { await app.tryAnotherRelease(r) }
            }
        }
    }

    /// Download Now while it waits for Wi‑Fi on mobile data; Wait for Wi‑Fi while it uses mobile data.
    @BlueboxMenuBuilder
    static func mobileData(_ r: DownloadRecord, app: AppModel) -> [BlueboxMenuEntry] {
        switch app.mobileDataChoice(for: r) {
        case .downloadNow?:
            BlueboxMenuSection {
                BlueboxMenuButton("Download Now", systemImage: "antenna.radiowaves.left.and.right",
                                  subtitle: String(localized: "Uses mobile data")) {
                    app.setDownloadOnMobileData(r, allowed: true)
                }
            }
        case .waitForWiFi?:
            BlueboxMenuSection {
                BlueboxMenuButton("Wait for Wi‑Fi", systemImage: "wifi") { app.setDownloadOnMobileData(r, allowed: false) }
            }
        case nil:
            []
        }
    }
}

// MARK: - Title page

/// The title page's Download button, under Play. One shape in every state:
/// "Download S2·E3", "Downloading · 62%" with the progress filling the
/// button, "Paused · 40%", "Downloaded" (or "Better Version Available").
/// Once there's a download, a tap opens its options (Pause, Cancel, Swap,
/// Go to Downloads…) instead of acting at once. Opening the page is when a
/// finished download looks for a better release (at most daily).
struct DownloadButton: View {
    @Environment(AppModel.self) private var app
    @Environment(\.selectTab) private var selectTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let key: MediaKey
    let title: String
    var subtitle: String?
    /// Full width under a full-width Play (iPhone).
    var fullWidth = false
    @State private var canDownload = false
    /// The sources have answered whether it can be downloaded.
    @State private var checked = false

    var body: some View {
        // Reads downloadsRevision (and pending deletes), so this refreshes with progress.
        let record = app.visibleDownload(for: key)
        Group {
            if let record {
                let upgrade = app.upgradeOffer(for: record)
                BlueboxMenu("Download") { menu(for: record) } label: {
                    DownloadButtonFace(text: upgrade != nil ? "Better Version Available" : text(for: record),
                                       symbol: upgrade != nil ? "arrow.triangle.2.circlepath" : symbol(for: record),
                                       fraction: record.state == .completed ? nil : record.fraction,
                                       active: record.state == .downloading, fullWidth: fullWidth)
                }
                .accessibilityLabel(accessibilityText(for: record) + (upgrade != nil ? ", better version available" : ""))
                .accessibilityHint("Shows download options")
            } else if app.preparingDownloads.contains(key) {
                // Tapped a moment ago: answers at once while a release is found.
                DownloadButtonFace(text: "Preparing Download…", symbol: "arrow.down.circle.dotted", fraction: nil,
                                   active: true, fullWidth: fullWidth)
                    .symbolEffect(.pulse, options: .repeating)
                    .accessibilityLabel("Preparing download")
            } else if canDownload {
                HStack(spacing: 2) {
                    Button { start() } label: {
                        DownloadButtonFace(text: subtitle.map { "Download \($0)" } ?? "Download", symbol: "arrow.down.circle",
                                           fullWidth: fullWidth, trailingSquare: key.episodeNumbers != nil)
                    }
                    .buttonStyle(PressableStyle(haptic: true))
                    if key.episodeNumbers != nil {
                        BlueboxMenu("Download Options") {
                            BlueboxMenuButton("Download Episode", systemImage: "arrow.down.circle") { start() }
                            BlueboxMenuButton("Download This and the Next 3", systemImage: "square.stack.3d.down.forward") {
                                Task {
                                    // This one first, so the queue keeps episode order; the next three look up side by side.
                                    await app.startDownload(key: key, title: title, subtitle: subtitle)
                                    await app.downloadNextEpisodesAnnounced(after: key, showTitle: title)
                                }
                            }
                        } label: {
                            DownloadButtonFace(text: nil, symbol: "chevron.down", fullWidth: false, leadingSquare: true)
                        }
                        .accessibilityLabel("More Download Options")
                    }
                }
            } else if !checked {
                // Holds the button's place while the sources answer, so the
                // page doesn't jump when it appears (and `.task` has a view).
                DownloadButtonFace(text: subtitle.map { "Download \($0)" } ?? "Download", symbol: "arrow.down.circle",
                                   fullWidth: fullWidth)
                    .opacity(0.4)
                    .accessibilityLabel("Checking whether this can be downloaded")
            } else {
                // Nothing to download: an empty Group has no view to hang `.task` on.
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .accessibilityIdentifier("downloadButton")
        // Tap → Preparing → Queued → Downloading eases from one face to the
        // next, so the width doesn't jump and the words roll; the percent's
        // ticks get the linear progress curve inside the face.
        .animation(Motion.snappy(reduceMotion), value: phase(record))
        .task(id: "\(key.rawValue)-\(app.sourcesRevision)") {
            canDownload = await app.downloadableVariant(for: key) != nil
            checked = true
            await app.checkForUpgrade(key)
        }
    }

    /// Which face shows, without the percent: what the state animation keys
    /// on, so progress ticks don't each start a spring.
    private func phase(_ record: DownloadRecord?) -> String {
        if let record { return "record.\(record.state)" }
        if app.preparingDownloads.contains(key) { return "preparing" }
        return canDownload ? "download" : checked ? "none" : "checking"
    }

    private func text(for r: DownloadRecord) -> String {
        let percent = r.fraction.map { "\(Int(($0 * 100).rounded(.down)))%" }
        switch r.state {
        case .completed: return "Downloaded"
        case .downloading: return percent.map { "Downloading · \($0)" } ?? "Starting Download…"
        case .queued: return "Download Queued"
        case .paused: return "Paused" + (percent.map { " · \($0)" } ?? "")
        case .failed: return "Download Failed"
        }
    }

    private func symbol(for r: DownloadRecord) -> String {
        switch r.state {
        case .completed: "checkmark.circle.fill"
        case .downloading: "arrow.down.circle"
        case .queued: "clock"
        case .paused: "pause.circle"
        case .failed: "exclamationmark.circle"
        }
    }

    @BlueboxMenuBuilder private func menu(for r: DownloadRecord) -> [BlueboxMenuEntry] {
        if let offer = app.upgradeOffer(for: r) {
            BlueboxMenuSection("Better version available") {
                BlueboxMenuButton("Swap", systemImage: "arrow.triangle.2.circlepath",
                                  subtitle: "\(offer.label). Yours stays until it's in.") {
                    Task { await app.swapDownload(r, to: offer) }
                }
            }
        }
        switch r.state {
        case .completed:
            BlueboxMenuButton("Play Download", systemImage: "play.fill") { Task { await app.playDownloadChecked(r) } }
            #if os(macOS)
            DownloadActions.showInFinder(r, app: app)
            #endif
            #if !os(tvOS)
            DownloadActions.transfer(r, app: app)
            #endif
            if key.episodeNumbers != nil {
                BlueboxMenuButton("Download Next 3 Episodes", systemImage: "square.stack.3d.down.forward") {
                    Task { await app.downloadNextEpisodesAnnounced(after: key, showTitle: r.title) }
                }
            }
        case .downloading, .queued:
            BlueboxMenuButton("Pause Download", systemImage: "pause.fill") { app.pauseDownload(r) }
            if r.state == .queued {
                BlueboxMenuButton("Download First", systemImage: "arrow.up.to.line") { app.prioritizeDownload(r) }
            }
        case .paused:
            BlueboxMenuButton("Resume Download", systemImage: "arrow.down") { Task { await app.resumeDownload(r) } }
        case .failed(let message):
            BlueboxMenuAlertBlock(BlueboxMenuAlert(title: String(localized: "Download failed"), message: message))
            BlueboxMenuSection {
                if r.suggestsAnotherRelease { DownloadActions.tryAnotherRelease(r, app: app) }
                BlueboxMenuButton("Try Again", systemImage: "arrow.clockwise") { Task { await app.resumeDownload(r) } }
            }
        }
        DownloadActions.mobileData(r, app: app)
        BlueboxMenuSection {
            BlueboxMenuButton("Go to Downloads", systemImage: "arrow.down.circle") { selectTab(.downloads) }
        }
        BlueboxMenuSection {
            BlueboxMenuButton(r.state == .completed ? "Delete Download" : r.isFailed ? "Remove" : "Cancel Download",
                              systemImage: r.state == .completed ? "trash" : "xmark", role: .destructive) {
                app.deleteDownloadWithUndo(r)
            }
        }
    }

    private func accessibilityText(for r: DownloadRecord) -> String {
        switch r.state {
        case .completed: "Downloaded"
        case .downloading: "Downloading, \(Int((r.fraction ?? 0) * 100)) percent"
        case .queued: "Download queued"
        case .paused: "Download paused at \(Int((r.fraction ?? 0) * 100)) percent"
        case .failed: "Download failed"
        }
    }

    private func start() { Task { await app.startDownload(key: key, title: title, subtitle: subtitle) } }
}

/// The Download button's look: the secondary grey button, with the progress
/// filling it from the leading edge (blue while downloading, grey paused).
private struct DownloadButtonFace: View {
    let text: String?
    let symbol: String
    var fraction: Double?
    var active = false
    let fullWidth: Bool
    /// Squared-off edges where the split button's two halves meet.
    var trailingSquare = false
    var leadingSquare = false
    /// Fits "Downloading · 100%" and "Download S12·E24" in the button font.
    private static let minWidth: CGFloat = 210

    private var shape: UnevenRoundedRectangle {
        let r = Radius.control
        return UnevenRoundedRectangle(topLeadingRadius: leadingSquare ? 2 : r, bottomLeadingRadius: leadingSquare ? 2 : r,
                                      bottomTrailingRadius: trailingSquare ? 2 : r, topTrailingRadius: trailingSquare ? 2 : r,
                                      style: .continuous)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(text == nil ? .caption.weight(.bold) : Typography.button)
                .contentTransition(.symbolEffect(.replace))
            if let text {
                Text(text)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .contentTransition(.numericText())
                    // Progress ticks carry no animation of their own: this rolls the percent.
                    .animation(Motion.progress, value: text)
            }
        }
        .font(Typography.button)
        .foregroundStyle(.white)
        .padding(.horizontal, text == nil ? 0 : Spacing.l)
        .frame(width: text == nil ? 44 : nil)
        // Beside Play, a floor wide enough for most states keeps the
        // neighbours still as "Download S2·E3" becomes "Downloading · 3%".
        // The split button's text half leaves room for its 44-point chevron
        // and the 2-point gap, so the pair spans the same floor.
        .frame(minWidth: text == nil || fullWidth ? nil : trailingSquare ? Self.minWidth - 46 : Self.minWidth)
        .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
        .background {
            ZStack(alignment: .leading) {
                Palette.glassFill
                if let fraction {
                    GeometryReader { geo in
                        (active ? Palette.brand.opacity(0.45) : Color.white.opacity(0.12))
                            .frame(width: geo.size.width * min(max(fraction, 0), 1))
                    }
                    .animation(Motion.progress, value: fraction)
                }
            }
            .clipShape(shape)
        }
        .contentShape(shape)
    }
}
