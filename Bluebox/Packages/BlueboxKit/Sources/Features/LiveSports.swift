//
//  LiveSports.swift
//  Bluebox
//
//  Live TV and sports add-on browsing, immediate playback, and in-player feed
//  switching (design/mockups-live-sports-2026-12-13.html).
//

import Addons
import DesignSystem
import Domain
import Foundation
import Playback
import SwiftUI

/// One live match, event, or TV channel from a Stremio add-on's live catalog.
public struct LiveEvent: Identifiable, Hashable, Sendable {
    public let id: String
    public let addon: ResolvedAddon
    public let catalogID: String
    public let catalogName: String
    public let type: String
    public let itemID: String
    public let name: String
    public let subtitle: String?
    public let artworkURL: URL?
    public let genres: [String]
    public let isLive: Bool
    public let startsAt: Date?

    public init(addon: ResolvedAddon, catalog: AddonCatalog, item: AddonMetaItem, now: Date = Date()) {
        let itemType = item.type ?? catalog.type
        self.id = "\(addon.id):\(itemType):\(item.id)"
        self.addon = addon
        self.catalogID = catalog.id
        self.catalogName = catalog.name
        self.type = itemType
        self.itemID = item.id
        self.name = item.name
        let desc = item.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = item.releaseInfo?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let info, !info.isEmpty {
            self.subtitle = info
        } else if let desc, !desc.isEmpty {
            self.subtitle = desc
        } else {
            self.subtitle = catalog.name
        }
        self.artworkURL = (item.background ?? item.poster).flatMap(URL.init(string:))
        self.genres = item.genres
        let parsedStart = AddonItemMapping.date(item.released)
        if let parsedStart, parsedStart > now.addingTimeInterval(60) {
            self.startsAt = parsedStart
            self.isLive = false
        } else {
            self.startsAt = nil
            self.isLive = true
        }
    }
}

/// Active live event and its available feeds while playing, so the player bar
/// can switch mirrors without leaving playback.
public struct LivePlaybackState: Equatable, Sendable {
    public let event: LiveEvent
    public var feeds: [AddonRelease]
    public var selectedIndex: Int

    public var currentFeed: AddonRelease? {
        feeds.indices.contains(selectedIndex) ? feeds[selectedIndex] : feeds.first
    }
}

// MARK: - AppModel Live Playback

extension AppModel {
    /// True when at least one enabled add-on for the active profile provides live TV or sports.
    public var hasLiveAddons: Bool {
        addonSettings.hasLiveAddons
    }

    /// Enabled live TV & sports catalogs in add-on order.
    public func liveCatalogs() -> [ResolvedCatalog] {
        addonSettings.liveCatalogs(debridKey: debridKey)
    }

    /// Loads items for one live catalog (optionally filtered by a genre/league).
    public func loadLiveEvents(for catalog: ResolvedCatalog, genre: String? = nil) async throws -> [LiveEvent] {
        let items = try await addons.liveCatalogItems(catalog, genre: genre)
        var seen = Set<String>()
        return items.map { LiveEvent(addon: catalog.addon, catalog: catalog.catalog, item: $0) }
            .filter { seen.insert($0.id).inserted }
    }

    /// Fetches streams for a live event and starts playing the first playable feed right away.
    public func playLive(_ event: LiveEvent) async {
        let item = NowPlayingItem(
            key: MediaKey(rawValue: "live:\(event.id)"),
            title: event.name,
            subtitle: event.subtitle,
            artworkURL: event.artworkURL,
            isLive: true
        )
        let request = beginLiveRequest(item)
        let profile = currentProfileID
        let started = ContinuousClock.now
        defer { finishLiveRequest(request) }
        do {
            let raw = try await addons.liveStreams(addon: event.addon, type: event.type, id: event.itemID)
            guard ownsLiveRequest(request), currentProfileID == profile, !Task.isCancelled else { return }
            let feeds = raw.filter { $0.url != nil }
            DiagnosticTrail.shared.record(.sources, .lookup, feeds.isEmpty ? .empty : .ok, since: started,
                                          count: feeds.count, source: .addons)
            guard !feeds.isEmpty else {
                alert = AppAlert(title: "No live feeds available",
                                 message: "“\(event.name)” didn't return any playable streams right now.")
                return
            }
            activeLivePlayback = LivePlaybackState(event: event, feeds: feeds, selectedIndex: 0)
            await openLiveFeed(event: event, feed: feeds[0])
        } catch is CancellationError {
            return
        } catch {
            guard ownsLiveRequest(request), currentProfileID == profile, !Task.isCancelled else { return }
            DiagnosticTrail.shared.record(.sources, .lookup, .classify(error), since: started, source: .addons)
            alert = AppAlert(title: "Couldn't load live stream",
                             message: (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error, context: .addons))
        }
    }

    /// Switches to another feed for the currently playing live event (or reconnects the current feed to the live edge).
    public func switchLiveFeed(to index: Int) async {
        guard var live = activeLivePlayback, live.feeds.indices.contains(index) else { return }
        live.selectedIndex = index
        activeLivePlayback = live
        await openLiveFeed(event: live.event, feed: live.feeds[index])
    }

    private func openLiveFeed(event: LiveEvent, feed: AddonRelease) async {
        guard let url = feed.url else { return }
        let feedLabel = Self.liveFeedLabel(feed)
        let subtitle = [feedLabel, event.addon.name].filter { !$0.isEmpty }.joined(separator: " · ")
        let key = MediaKey(rawValue: "live:\(event.id)")
        let variant = MediaVariant(
            id: feed.id,
            sourceID: addons.id,
            mediaKey: key,
            displayName: feedLabel,
            container: feed.container ?? "m3u8",
            resolution: feed.resolution,
            location: .remote
        )
        let resource = PlaybackResource(variant: variant, url: url, httpHeaders: feed.requestHeaders)
        let item = NowPlayingItem(
            key: key,
            title: event.name,
            subtitle: subtitle.isEmpty ? event.subtitle : subtitle,
            artworkURL: event.artworkURL,
            isLive: true
        )
        // Live IPTV / sports streams flagged notWebReady (or with custom headers) decode
        // much more reliably in VLC than AVPlayer.
        let useVLC = feed.notWebReady || !feed.requestHeaders.isEmpty
        await startLivePlayback(item: item, variant: variant, resource: resource, preferVLC: useVLC)
    }

    static func liveFeedLabel(_ feed: AddonRelease) -> String {
        let name = feed.name.replacingOccurrences(of: "\n", with: " · ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let title = feed.title.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "Live Feed" : title
    }
}

// MARK: - Live Destination View

/// The Live TV & Sports destination: league/catalog CategoryChips and a
/// responsive grid of 16:9 landscape cards with red LIVE badges.
struct LiveView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// True when embedded inside Home under the iPhone "Live" chip.
    var embedded = false

    @State private var catalogs: [ResolvedCatalog] = []
    @State private var selectedCatalogID: String?
    @State private var selectedGenre: String?
    @State private var events: [LiveEvent] = []
    @State private var loading = false
    @State private var loadID = 0
    @State private var errorMessage: String?

    private var selectedCatalog: ResolvedCatalog? {
        guard let selectedCatalogID else { return nil }
        return catalogs.first { $0.id == selectedCatalogID }
    }

    private var chipFilters: [ChipOption] {
        var options: [ChipOption] = [.all]
        if catalogs.count == 1, let only = catalogs.first, !only.catalog.genres.isEmpty {
            for g in only.catalog.genres {
                options.append(.genre(only.id, g))
            }
        } else {
            for c in catalogs {
                options.append(.catalog(c))
            }
        }
        return options
    }

    private enum ChipOption: Hashable, Identifiable {
        case all
        case catalog(ResolvedCatalog)
        case genre(String, String)

        var id: String {
            switch self {
            case .all: "all"
            case .catalog(let c): "cat:\(c.id)"
            case .genre(let cid, let g): "genre:\(cid):\(g)"
            }
        }

        var label: String {
            switch self {
            case .all: "All"
            case .catalog(let c): c.catalog.name
            case .genre(_, let g): g
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.l) {
                if !embedded { header }
                if chipFilters.count > 1 { chipRow }
                content
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.top, embedded ? Spacing.s : Spacing.l)
            .padding(.bottom, Spacing.xxl)
        }
        .blueboxScreen()
        .task(id: "\(app.currentProfileID)|\(app.sourcesRevision)|\(selectedCatalogID ?? "")|\(selectedGenre ?? "")") {
            await load()
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Spacing.m) {
            Text("Live")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Palette.textPrimary)
            LiveBadgePill()
            Spacer()
            Button { Task { await load() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 34, height: 34)
                    .background(Palette.surface, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Refresh Live")
        }
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.s) {
                ForEach(chipFilters) { option in
                    let isSelected: Bool = switch option {
                    case .all: selectedCatalogID == nil && selectedGenre == nil
                    case .catalog(let c): selectedCatalogID == c.id && selectedGenre == nil
                    case .genre(let cid, let g): selectedCatalogID == cid && selectedGenre == g
                    }
                    CategoryChip(option.label, selected: isSelected) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            switch option {
                            case .all:
                                selectedCatalogID = nil
                                selectedGenre = nil
                            case .catalog(let c):
                                selectedCatalogID = c.id
                                selectedGenre = nil
                            case .genre(let cid, let g):
                                selectedCatalogID = cid
                                selectedGenre = g
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if loading && events.isEmpty {
            HStack(spacing: Spacing.m) {
                ProgressView()
                Text("Loading live channels…")
                    .font(.callout)
                    .foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else if let errorMessage, events.isEmpty {
            VStack(spacing: Spacing.m) {
                Text("Couldn't load live channels")
                    .font(.headline)
                    .foregroundStyle(Palette.textPrimary)
                Text(verbatim: errorMessage)
                    .font(.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
                Button("Try Again") { Task { await load() } }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.brand)
            }
            .frame(maxWidth: .infinity, minHeight: 220)
        } else if events.isEmpty {
            VStack(spacing: Spacing.s) {
                Text("No live events right now")
                    .font(.headline)
                    .foregroundStyle(Palette.textPrimary)
                Text("Your live add-ons didn't return any channels or matches for this filter.")
                    .font(.callout)
                    .foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            let columns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: Spacing.l)]
            LazyVGrid(columns: columns, spacing: Spacing.l) {
                ForEach(events) { event in
                    LiveEventCard(event: event) {
                        Task { await app.playLive(event) }
                    }
                }
            }
        }
    }

    private func load() async {
        loadID &+= 1
        let request = loadID
        let profile = app.currentProfileID
        let genre = selectedGenre
        loading = true
        events = []
        errorMessage = nil
        defer { if request == loadID { loading = false } }
        let available = app.liveCatalogs()
        catalogs = available
        guard !available.isEmpty else { events = []; return }
        let targets: [ResolvedCatalog] = if let selectedCatalog { [selectedCatalog] } else { available }
        var combined: [LiveEvent] = []
        var seen = Set<String>()
        var lastError: Error?
        for target in targets {
            do {
                let loaded = try await app.loadLiveEvents(for: target, genre: genre)
                for item in loaded where seen.insert(item.id).inserted {
                    combined.append(item)
                }
            } catch {
                lastError = error
            }
            guard loadID == request, profile == app.currentProfileID, !Task.isCancelled else { return }
            events = combined
        }
        if combined.isEmpty, let lastError {
            errorMessage = (lastError as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: lastError, context: .addons)
        }
    }
}

/// 16:9 landscape card for a live match or TV channel.
private struct LiveEventCard: View {
    let event: LiveEvent
    let onTap: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                ZStack(alignment: .topLeading) {
                    artwork
                        .aspectRatio(16 / 9, contentMode: .fill)
                        .clipped()
                    LinearGradient(
                        colors: [.black.opacity(0.45), .clear, .black.opacity(0.75)],
                        startPoint: .top, endPoint: .bottom
                    )
                    VStack(alignment: .leading) {
                        if event.isLive {
                            LiveBadgePill(solid: true)
                        } else if let startsAt = event.startsAt {
                            Text(startsAt, style: .time)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.65), in: Capsule())
                        }
                        Spacer()
                        Text(verbatim: event.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                    .padding(Spacing.m)
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(hovered ? Palette.brandBright : Palette.separator, lineWidth: hovered ? 1.5 : 1)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: event.name)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: [event.subtitle, event.addon.name].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
            }
            .scaleEffect(hovered && !reduceMotion ? 1.02 : 1)
            .animation(Motion.snappy(reduceMotion), value: hovered)
        }
        .buttonStyle(PressableStyle())
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
    }

    @ViewBuilder private var artwork: some View {
        if let url = event.artworkURL {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    fallbackGradient
                }
            }
        } else {
            fallbackGradient
        }
    }

    private var fallbackGradient: some View {
        LinearGradient(
            colors: [Palette.brandDeep.opacity(0.75), Palette.surface],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }
}

/// Red LIVE pill used on cards, headers, and the live player bar.
struct LiveBadgePill: View {
    var solid = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(solid ? Color.white : Color(red: 1, green: 0.23, blue: 0.19))
                .frame(width: 6, height: 6)
            Text("LIVE")
                .font(.caption2.weight(.heavy))
                .tracking(0.6)
        }
        .foregroundStyle(solid ? Color.white : Color(red: 1, green: 0.41, blue: 0.38))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            solid ? Color(red: 1, green: 0.23, blue: 0.19) : Color(red: 1, green: 0.23, blue: 0.19).opacity(0.18),
            in: Capsule()
        )
    }
}

/// Feed switcher presented from the live player bar's Feeds button.
struct LiveFeedsPopover: View {
    let state: LivePlaybackState
    let onSelect: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                Text("Switch Feed")
                    .font(.headline)
                    .foregroundStyle(Palette.textPrimary)
                Spacer()
                LiveBadgePill()
            }
            .padding(.bottom, 4)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(state.feeds.enumerated()), id: \.offset) { index, feed in
                        let selected = index == state.selectedIndex
                        Button { onSelect(index) } label: {
                            HStack(spacing: Spacing.m) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "play.circle")
                                    .foregroundStyle(selected ? Palette.brandBright : Palette.textTertiary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: AppModel.liveFeedLabel(feed))
                                        .font(.callout.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(Palette.textPrimary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        if let res = feed.resolution {
                                            Text(verbatim: res)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Palette.textSecondary)
                                        }
                                        if !feed.requestHeaders.isEmpty {
                                            Text("Headers")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color(red: 0.96, green: 0.62, blue: 0.04))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color(red: 0.96, green: 0.62, blue: 0.04).opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                                        }
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, Spacing.m)
                            .padding(.vertical, Spacing.s)
                            .background(selected ? Palette.wash : Color.clear, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(Spacing.l)
        .frame(width: 320)
        .background(Palette.chrome, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.separator, lineWidth: 1))
    }
}
