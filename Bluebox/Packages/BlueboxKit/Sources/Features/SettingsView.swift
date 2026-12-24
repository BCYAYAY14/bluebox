import Addons
import DesignSystem
import Domain
import SwiftUI
import Sync
#if os(iOS)
import UIKit
#endif

/// The settings pages. Raw values are stored (`bluebox.settingsPage`), so
/// existing cases keep their names.
public enum SettingsPage: String, CaseIterable, Identifiable, Hashable, Sendable {
    case account, profiles
    /// Theme colour and the app's language (AppearanceSettingsPage).
    case appearance
    /// Languages: the profile's audio and subtitles (the app's own is on Appearance).
    /// myPlayback: the profile's old Playback page, now a section of Playback
    /// (kept so stored selections and links still open somewhere).
    case languages, myPlayback, hiddenTitles
    case playback, subtitles, picture
    case torrents, downloads, sources, catalog
    case mobileData
    case notifications
    /// Privacy & Features (PrivacySettingsPage); My Bluebox (StatisticsPage,
    /// reached from the profile menu and Profiles, not the sidebar).
    case privacy, statistics
    /// The profile's own feature switches: Statistics, Spoiler Guard, taste rows (ProfileFeaturesSettingsPage).
    case profileFeatures
    /// The profile's custom Home screen row order, visibility and titles (HomeLayoutSettingsPage).
    case homeLayout
    case storage, advanced
    case about
    public var id: String { rawValue }

    var title: String {
        switch self {
        case .account: "Account & Sync"
        case .profiles: "Profiles"
        case .appearance: "Appearance"
        case .languages: "Languages"
        case .myPlayback: "Playback"
        case .hiddenTitles: "Hidden Titles"
        case .playback: "Playback"
        case .subtitles: "Subtitles"
        case .picture: "Picture"
        case .torrents: "Torrents & Debrid"
        case .downloads: "Downloads"
        case .sources: "Sources"
        case .catalog: "Catalog & Ratings"
        case .mobileData: "Mobile Data"
        case .notifications: "Notifications"
        case .privacy: "Privacy & Features"
        case .statistics: "My Bluebox"
        case .profileFeatures: "Features"
        case .homeLayout: "Home Layout"
        case .storage: "Storage"
        case .advanced: "Advanced"
        case .about: "About"
        }
    }

    /// A small monochrome glyph for the sidebar (no coloured tiles).
    var symbol: String {
        switch self {
        case .account: "person.crop.circle"
        case .profiles: "person.2"
        case .appearance: "paintpalette"
        case .languages: "globe"
        case .myPlayback: "play.circle"
        case .hiddenTitles: "eye.slash"
        case .playback: "play.rectangle"
        case .subtitles: "captions.bubble"
        case .picture: "slider.horizontal.3"
        case .torrents: "point.3.connected.trianglepath.dotted"
        case .downloads: "arrow.down.circle"
        case .sources: "externaldrive"
        case .catalog: "film.stack"
        case .mobileData: "antenna.radiowaves.left.and.right"
        case .notifications: "bell"
        case .privacy: "hand.raised"
        case .statistics: "chart.bar"
        case .profileFeatures: "sparkles"
        case .homeLayout: "rectangle.grid.1x2"
        case .storage: "internaldrive"
        case .advanced: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }

    /// One line under the page's title saying what's on it, so a page can be
    /// told from its neighbours without opening each one.
    var summary: String {
        switch self {
        case .account: "Sign in, sync your library between devices, and connect Trakt."
        case .profiles: "Who's watching: add, edit and switch profiles."
        case .appearance: "The accent colour, which also colours the logo and app icon, and the app's language."
        case .languages: "The audio and subtitle languages this profile prefers."
        case .myPlayback, .playback: "Autoplay, where videos start, skipping, the player and sound."
        case .hiddenTitles: "Titles you've hidden from Home's recommendations."
        case .subtitles: "How subtitles look, their timing, and searching for them online."
        case .picture: "Brightness, contrast and saturation every video starts with."
        case .torrents: "Add-ons that find releases, your debrid service, and how releases are picked."
        case .downloads: "Downloading for offline, Smart Downloads, and quality."
        #if os(tvOS)
        case .sources: "Your media servers (Jellyfin, Emby, Plex), WebDAV folders, links and torrents, and what the iPhone sends."
        #else
        case .sources: "Your folders, media servers (Jellyfin, Emby, Plex), WebDAV folders, links and torrents."
        #endif
        case .catalog: "Where titles, artwork and ratings come from."
        case .mobileData: "What may use mobile data, and how much it has used."
        case .notifications: "Alerts for new episodes."
        case .privacy: "Release alerts, AI, search history, remote control and more."
        case .statistics: "Hours watched, top shows and genres."
        case .profileFeatures: "Statistics, Spoiler Guard and Personal Recommendations from what this profile watches."
        case .homeLayout: "Choose which rows appear on Home, their order, and custom titles for this profile."
        case .storage: "Space used, caches, and resetting Bluebox."
        case .advanced: "Diagnostics, logs and the launch intro."
        case .about: "Version, updates and acknowledgements."
        }
    }

    /// Mobile Data is iPhone and iPad only. My Playback is folded into Playback.
    static var available: [SettingsPage] {
        #if os(tvOS)
        // No downloads, mobile data or alerts on an Apple TV.
        allCases.filter { ![.myPlayback, .downloads, .mobileData, .notifications].contains($0) }
        #elseif os(iOS)
        allCases.filter { $0 != .myPlayback }
        #else
        allCases.filter { $0 != .mobileData && $0 != .myPlayback }
        #endif
    }

    /// The current profile's own pages, at the top of Settings under its avatar and name.
    static let profileGroup: [SettingsPage] = [.profiles, .languages, .subtitles, .homeLayout, .profileFeatures, .hiddenTitles]

    /// Pages that are the same for every profile, each group under its own heading.
    @MainActor static var groups: [(title: String, pages: [SettingsPage])] {
        [
            ("General", [.appearance, .account, .notifications]),
            ("Watching", [.playback, .picture]),
            ("Finding Things to Watch", [.torrents, .sources, .catalog]),
            ("Data & Storage", [.mobileData, .downloads, .storage]),
            ("Privacy & More", [.privacy, .advanced, .about]),
        ].map { ($0.0, $0.1.filter(available.contains)) }
    }

    /// "Everyone on this Mac" (iPhone, iPad).
    @MainActor static var everyoneTitle: String {
        #if os(macOS)
        "Everyone on this Mac"
        #elseif os(tvOS)
        "Everyone on this Apple TV"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "Everyone on this iPad" : "Everyone on this iPhone"
        #endif
    }

    /// True for the pages that belong to the current profile.
    var isPersonal: Bool { Self.profileGroup.contains(self) }
}

/// A page inside Settings' navigation stack. Categories, and the pages
/// below them that something outside Settings can open directly.
public enum SettingsRoute: Hashable, Sendable {
    case page(SettingsPage)
    /// Profiles › Add Profile ("Who's watching?" and the profile menu).
    case newProfile
    /// Profiles › Edit Profile, by profile ID.
    case editProfile(String)

    /// The category the route lives under (the sidebar's selection).
    var category: SettingsPage {
        switch self {
        case .page(let p): p
        case .newProfile, .editProfile: .profiles
        }
    }

    /// iPhone: the stack from the category list down to this route, so ‹ walks back up.
    var phonePath: [SettingsRoute] {
        switch self {
        case .page: [self]
        case .newProfile, .editProfile: [.page(.profiles), self]
        }
    }

    /// iPad and Mac: what's pushed inside the selected category.
    var detailPath: [SettingsRoute] {
        if case .page = self { return [] }
        return [self]
    }
}

/// One request to show Settings at a route. A fresh ID each time, so asking
/// for the page that's already showing still navigates to it.
struct SettingsTarget: Identifiable, Equatable {
    let id = UUID()
    let route: SettingsRoute?
}

/// A menu bar item asking for Settings, at a page or wherever it was.
public struct SettingsOpenRequest: Equatable, Sendable {
    let id = UUID()
    public let page: SettingsPage?
    public init(page: SettingsPage? = nil) { self.page = page }
}

/// One row a docs link named: Settings goes to its page, scrolls to it and
/// flashes it, as a search hit does.
struct SettingsRowRequest: Equatable {
    let id = UUID()
    let entry: SettingsSearchIndex.Entry
}

/// Settings, styled after Netflix's account pages.
/// iPhone: one sheet holding one navigation stack. The category list pushes
/// a page per category, and everything below (Account, a profile's editor,
/// Downloads) pushes inside the same stack: ‹ goes back, × closes it.
/// iPad and Mac: a sidebar with search beside the selected page.
public struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var reveal = SettingsReveal()
    /// iPad and Mac: pages pushed inside the selected category (a profile's editor).
    @State private var detailPath: [SettingsRoute] = []
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @AppStorage("bluebox.settingsPage") private var selection: SettingsPage = .account
    public init() {}
    #else
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var path: [SettingsRoute]
    #if os(tvOS)
    /// The row in focus, for the large icon and line beside the list.
    @FocusState private var tvFocusedPage: SettingsPage?
    #endif
    @State private var selection: SettingsPage
    /// Where to open, and later requests while the sheet is up (RootView's `openSettingsPage`).
    private let target: SettingsTarget?

    public init(page: SettingsPage? = nil) {
        self.init(target: SettingsTarget(route: page.map(SettingsRoute.page)))
    }

    init(target: SettingsTarget?) {
        self.target = target
        let route = target?.route
        _path = State(initialValue: route?.phonePath ?? [])
        _selection = State(initialValue: route?.category ?? .account)
        _detailPath = State(initialValue: route?.detailPath ?? [])
    }
    #endif

    public var body: some View {
        Group {
            #if os(macOS)
            if app.settingsNeedsPIN {
                // A Kids profile, or one with a limit and a PIN: its PIN first.
                SettingsPINGate { dismiss() }
                    .frame(minWidth: 860, minHeight: 580)
            } else {
                split(selection: $selection)
                    .frame(minWidth: 860, minHeight: 580)
            }
            #else
            if app.settingsNeedsPIN {
                SettingsPINGate { dismiss() }
            } else {
                #if os(tvOS)
                tvList
                #else
                if sizeClass == .regular { split(selection: $selection) } else { phoneList }
                #endif
            }
            #endif
        }
        .environment(\.settingsReveal, reveal)
        // A docs link's row: asked for before Settings opened, or while it's open.
        .task(id: app.settingsRowRequest?.id) { showRequestedRow() }
        .preferredColorScheme(.dark)
        .tint(Palette.brand)
        #if !os(tvOS)
        .accountLinkBanner()  // a sheet or its own window: the app's banner would sit underneath
        #endif
        .blueboxMenuHost()  // its own window (Mac) or sheet (iOS): menus draw here, not under it
        .modifier(ToastHost(model: app))  // Undo after removing a source or add-on, over the sheet
        .modifier(AppAlertPresenter())
        #if os(iOS)
        .presentationSizing(.page)
        // Asked again while open (a connect link, the picker's Add Profile): go there in place.
        .onChange(of: target) { _, new in
            guard let route = new?.route else { return }
            path = route.phonePath
            selection = route.category
            detailPath = route.detailPath
        }
        #endif
        #if DEBUG
        .task {
            // Screenshots: `-preview-account <state>` (AccountPreviews.swift).
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-preview-account"), args.indices.contains(i + 1) {
                app.previewAccountForReview(args[i + 1])
            }
        }
        #endif
    }

    /// Goes to the page holding the row a docs link named and lets the page
    /// reveal it (`SettingsForm.revealTarget`), the way a search hit does.
    private func showRequestedRow() {
        guard let entry = app.settingsRowRequest?.entry else { return }
        app.settingsRowRequest = nil
        #if !os(macOS)
        path = [.page(entry.page)]  // iPhone and Apple TV: the page in the stack
        #endif
        selection = entry.page
        detailPath = []
        reveal.target = entry
    }

    // MARK: iPad and Mac

    private func split(selection: Binding<SettingsPage>) -> some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: selection.wrappedValue, query: $query) { page, hit in
                if page != selection.wrappedValue { detailPath = [] }
                selection.wrappedValue = page
                reveal.target = hit
            } done: {
                #if os(iOS)
                dismiss()
                #endif
            }
            #if os(macOS)
            .frame(width: 250)
            #else
            .frame(width: 300)
            #endif
            Rectangle().fill(SettingsMetrics.hairline).frame(width: 1).ignoresSafeArea()
            // A ZStack, so the page you leave and the one you pick share one spot
            // while they crossfade (a switch was a hard cut).
            ZStack {
                NavigationStack(path: $detailPath) {
                    SettingsPageView(page: selection.wrappedValue)
                        .settingsDestinations()
                }
                .id(selection.wrappedValue)  // each page starts at its root
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(Motion.appear, value: selection.wrappedValue)
            // A link to another page ("Language" on Appearance) moves the sidebar there too.
            .environment(\.selectSettingsPage, SelectSettingsPageAction { page in
                detailPath = []
                selection.wrappedValue = page
            })
        }
        .background(Palette.background.ignoresSafeArea())
    }

    // MARK: iPhone and Apple TV

    #if os(iOS) || os(tvOS)
    /// Who's watching and every page, in one list that pushes each page.
    private var pageList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if !os(tvOS)
                Text("Settings")
                    .font(SettingsMetrics.titleFont)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, Spacing.s)
                    .padding(.bottom, Spacing.l)
                #endif
                SettingsSearchField(text: $query)
                    .padding(.top, Spacing.l)
                    .padding(.bottom, Spacing.xl)
                if query.isEmpty {
                    SettingsProfileCard()
                        .padding(.bottom, Spacing.xl)
                    SettingsSections {
                        Section {
                            ForEach(SettingsPage.profileGroup) { page in
                                NavigationLink(value: SettingsRoute.page(page)) { SettingsCategoryRow(page: page) }
                                    .buttonStyle(SettingsRowPressStyle())
                                    .accessibilityIdentifier("settings.\(page.rawValue)")
                                    #if os(tvOS)
                                    .focused($tvFocusedPage, equals: page)
                                    .tvRemoteAction("settings.\(page.rawValue)", label: page.title) { path.append(.page(page)) }
                                    #endif
                            }
                        } header: {
                            SettingsScopeHeader.onlyFor(app.currentProfile)
                        }
                        ForEach(SettingsPage.groups, id: \.title) { group in
                            Section {
                                ForEach(group.pages) { page in
                                    NavigationLink(value: SettingsRoute.page(page)) { SettingsCategoryRow(page: page) }
                                        .buttonStyle(SettingsRowPressStyle())
                                        .accessibilityIdentifier("settings.\(page.rawValue)")
                                        #if os(tvOS)
                                        .focused($tvFocusedPage, equals: page)
                                        .tvRemoteAction("settings.\(page.rawValue)", label: page.title) { path.append(.page(page)) }
                                        #endif
                                }
                            } header: {
                                Text(ui: group.title)
                            }
                        }
                    }
                } else {
                    SettingsSearchResults(query: query) { page, hit in
                        reveal.target = hit
                        path = [.page(page)]
                    }
                }
            }
            .padding(.horizontal, SettingsMetrics.pageInset)
            .padding(.bottom, Spacing.xxxl)
        }
    }
    #endif

    #if os(iOS)
    private var phoneList: some View {
        NavigationStack(path: $path) {
            pageList
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.background.ignoresSafeArea())
            .foregroundStyle(Palette.textPrimary)
            .navigationTitle("Settings")
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Text("") }
            }
            .modifier(SettingsCloseButton { dismiss() })
            .toolbarBackground(Palette.background, for: .navigationBar)
            .settingsDestinations(close: { dismiss() })
        }
        // A link to another page pushes it, so ‹ comes back to the page the link was on.
        .environment(\.selectSettingsPage, SelectSettingsPageAction { page in path.append(.page(page)) })
    }
    #endif

    #if os(tvOS)
    /// Apple TV, as the TV's own Settings has it (the Apple TV page, part 2,
    /// question 3): the list on the right, and on the left a large icon and a
    /// line about the section in focus. Choosing a page pushes it and Menu
    /// comes back. (Beside a sidebar of pages, Down from the tab bar fell into
    /// the page instead of the list; the left half here holds nothing to focus.)
    private var tvList: some View {
        NavigationStack(path: $path) {
            HStack(alignment: .center, spacing: Spacing.xxxl) {
                TVSettingsSectionArt(page: tvFocusedPage)
                    .frame(maxWidth: .infinity)
                pageList
                    .frame(width: 940)
                    .environment(\.isTopPage, path.isEmpty)
                    .focusSection()
            }
            .padding(.horizontal, Spacing.xxxl)
            .background(Palette.background.ignoresSafeArea())
            .foregroundStyle(Palette.textPrimary)
            .toolbar(.hidden, for: .navigationBar)
            .settingsDestinations()
        }
        .onChange(of: app.settingsBackRequest) { _, _ in
            if !path.isEmpty { path.removeLast() }
            else if !query.isEmpty { query = "" }
        }
        .environment(\.selectSettingsPage, SelectSettingsPageAction { page in path.append(.page(page)) })
    }
    #endif
}

#if os(tvOS)
/// Apple TV Settings' left half: the focused section's icon, large, with its
/// title and summary under it; the gear and "Settings" before anything has focus.
private struct TVSettingsSectionArt: View {
    let page: SettingsPage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Spacing.xl) {
            Image(systemName: page?.symbol ?? "gearshape")
                .font(.system(size: 140, weight: .medium))
                .foregroundStyle(LinearGradient(colors: [.white, Palette.brandBright], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(height: 198)
                .background {
                    RadialGradient(colors: [Palette.brand.opacity(0.32), .clear], center: .center, startRadius: 0, endRadius: 320)
                        .frame(width: 640, height: 640)
                }
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
            Text(ui: page?.title ?? "Settings").font(.title.weight(.bold)).multilineTextAlignment(.center)
            Text(ui: page?.summary ?? "Choose a section on the right.")
                .font(.callout).foregroundStyle(Palette.textSecondary)
                .lineSpacing(5)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 640)
                .fixedSize(horizontal: false, vertical: true)
        }
        // A fade, so it stays under Reduce Motion.
        .animation(Motion.appear, value: page)
        .accessibilityHidden(true)  // the focused row already says this
    }
}
#endif

// MARK: - Sidebar

/// iPad and Mac: search, who's watching, and the categories.
struct SettingsSidebar: View {
    @Environment(AppModel.self) private var app
    let selection: SettingsPage
    @Binding var query: String
    let select: (SettingsPage, SettingsSearchIndex.Entry?) -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(iOS)
            HStack(alignment: .firstTextBaseline) {
                Text("Settings").font(.title.weight(.heavy))
                Spacer()
                Button("Done", action: done).fontWeight(.semibold).foregroundStyle(Palette.textPrimary)
                    .buttonStyle(PressableStyle(scale: 1))
            }
            .padding(.horizontal, Spacing.l)
            .padding(.top, Spacing.l)
            .padding(.bottom, Spacing.m)
            #endif
            SettingsSearchField(text: $query, prompt: "Search")
                .padding(.horizontal, Spacing.m)
                .padding(.top, Spacing.m)
                .padding(.bottom, Spacing.m)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if query.isEmpty {
                        SettingsProfileCard(compact: true)
                            .padding(.horizontal, Spacing.m)
                            .padding(.bottom, Spacing.s)
                        SidebarGroupHeader(text: SettingsScopeHeader.onlyFor(app.currentProfile))
                        VStack(spacing: 2) {
                            ForEach(SettingsPage.profileGroup) { page in
                                SidebarRow(page: page, selected: page == selection) { select(page, nil) }
                            }
                        }
                        .padding(.bottom, Spacing.m)
                        // Every other group is the same for everyone on this device, under its own heading.
                        ForEach(SettingsPage.groups, id: \.title) { group in
                            SidebarGroupHeader(text: Text(ui: group.title))
                            VStack(spacing: 2) {
                                ForEach(group.pages) { page in
                                    SidebarRow(page: page, selected: page == selection) { select(page, nil) }
                                }
                            }
                            .padding(.bottom, Spacing.m)
                        }
                    } else {
                        SettingsSearchResults(query: query, compact: true) { page, hit in select(page, hit) }
                            .padding(.horizontal, Spacing.m)
                    }
                }
                .padding(.horizontal, Spacing.s)
                .padding(.bottom, Spacing.l)
            }
            .scrollIndicators(.never)
        }
        .foregroundStyle(Palette.textPrimary)
        .background(Palette.chrome.ignoresSafeArea())
    }
}

/// A group's small grey heading in the sidebar.
private struct SidebarGroupHeader: View {
    let text: Text

    var body: some View {
        text
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.5)
            .foregroundStyle(Palette.textTertiary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.top, Spacing.xs)
            .padding(.bottom, Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SidebarRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let page: SettingsPage
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.m) {
                Image(systemName: page.symbol)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(ui: page.title)
                    .font(SettingsMetrics.rowFont.weight(selected ? .bold : .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                if page == .about && AppUpdater.shared.hasUnseenUpdate {
                    Circle().fill(Palette.brand).frame(width: 7, height: 7)
                        .accessibilityLabel("Update available")
                }
            }
            .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
            .padding(.horizontal, 10)
            #if os(macOS)
            .frame(height: 32)
            #else
            .frame(height: 44)
            #endif
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Palette.elevated : hovering ? Palette.surface : .clear))
            .overlay(alignment: .leading) {
                // The selected page's accent mark, in the theme colour.
                Capsule().fill(Palette.brand).frame(width: 3, height: selected ? 16 : 0)
                    .opacity(selected ? 1 : 0)
                    .offset(x: -1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 1))
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .animation(Motion.snappy(reduceMotion), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.\(page.rawValue)")
    }
}

/// Search hits, grouped by page.
struct SettingsSearchResults: View {
    let query: String
    var compact = false
    let open: (SettingsPage, SettingsSearchIndex.Entry) -> Void

    var body: some View {
        let hits = SettingsSearchIndex.search(query)
        if hits.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("No Results").font(.headline)
                Text("Nothing in Settings matches “\(query)”.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .padding(.top, Spacing.l)
        } else {
            SettingsSections {
                ForEach(SettingsPage.available) { page in
                    let pageHits = hits.filter { $0.page == page }
                    if !pageHits.isEmpty {
                        Section {
                            ForEach(pageHits) { hit in
                                Button { open(hit.page, hit) } label: { SettingsSearchRow(entry: hit) }
                                    .buttonStyle(SettingsRowPressStyle())
                                    .tvRemoteAction("settings.hit.\(hit.id)", label: hit.title) { open(hit.page, hit) }
                            }
                        } header: {
                            Text(ui: page.title)
                        }
                    }
                }
            }
        }
    }
}

/// Who's watching, at the top of the category list.
struct SettingsProfileCard: View {
    @Environment(AppModel.self) private var app
    var compact = false

    var body: some View {
        let current = app.currentProfile
        HStack(spacing: Spacing.m) {
            ProfileAvatar(symbol: current.symbol, color: current.color, size: compact ? 34 : 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(current.name).font(compact ? .subheadline.weight(.semibold) : .title3.weight(.bold)).lineLimit(1)
                Text(subtitle).font(compact ? .caption : .subheadline).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        if let name = app.account.accountName { return name }
        return app.account.isConfigured ? "Not signed in" : "On this device"
    }
}

/// A category row (iPhone): title, a short status in grey, and a chevron.
struct SettingsCategoryRow: View {
    @Environment(AppModel.self) private var app
    let page: SettingsPage

    var body: some View {
        HStack(spacing: Spacing.l) {
            Image(systemName: page.symbol)
                .font(.system(size: SettingsMetrics.rowIconSize))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: SettingsMetrics.rowIconSize * 1.5)
                .accessibilityHidden(true)
            Text(ui: page.title).foregroundStyle(Palette.textPrimary).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            if let status { Text(status).foregroundStyle(Palette.textSecondary).lineLimit(1) }
            SettingsChevron()
        }
        .font(SettingsMetrics.rowFont)
    }

    private var status: String? {
        switch page {
        case .account: app.account.isSignedIn ? "Signed In" : "Off"
        case .profiles: "\(app.profiles.count)"
        case .appearance: ThemeStore.shared.accent.title
        case .languages: app.subtitleStyle.preferredLanguage.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        case .myPlayback: app.settings.autoplayNextEpisode ? "Autoplay On" : "Autoplay Off"
        case .hiddenTitles: nil
        case .catalog: switch app.catalogMode {
            case .live: "TMDB"
            case .cinemeta: "Cinemeta"
            case .sample: "Sample"
            }
        case .subtitles: nil
        case .playback: app.settings.autoplayNextEpisode ? "Autoplay On" : "Autoplay Off"
        case .picture: app.settings.pictureDefaults.isDefault ? "Original" : "Adjusted"
        case .torrents:
            !app.addonSettings.isEnabled ? "Off" : app.addonSettings.debrid == .none ? "P2P" : app.addonSettings.debrid.title
        case .mobileData: app.settings.mobileData.streaming.title
        case .notifications: app.newEpisodeSettings.notify ? "On" : "Off"
        case .privacy, .statistics, .profileFeatures: nil
        case .homeLayout:
            {
                let hidden = app.settings.homeLayout.rows.filter { !$0.isVisible }.count
                return hidden > 0 ? "\(hidden) Hidden" : nil
            }()
        case .downloads: app.downloadSettings.wifiOnly ? "Wi‑Fi Only" : nil
        case .about: AppUpdater.shared.hasUnseenUpdate ? "Update Available" : nil
        case .sources, .storage, .advanced: nil
        }
    }
}

extension View {
    /// The pages a Settings stack can push (`SettingsRoute`). With `close`
    /// (iPhone), each carries the × that closes the sheet; `dismiss` inside a
    /// pushed page would only go back.
    func settingsDestinations(close: (() -> Void)? = nil) -> some View {
        navigationDestination(for: SettingsRoute.self) { route in
            SettingsRouteView(route: route)
                .modifier(SettingsDetailBack())
                .modifier(SettingsCloseButton(close: close))
                #if os(tvOS)
                // Down the middle like the list, under its own large title only.
                .frame(maxWidth: SettingsMetrics.maxWidth)
                .frame(maxWidth: .infinity)
                .background(Palette.background.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
                #endif
        }
    }
}

/// The page for a route.
struct SettingsRouteView: View {
    @Environment(AppModel.self) private var app
    let route: SettingsRoute

    var body: some View {
        switch route {
        case .page(let page): SettingsPageView(page: page)
        case .newProfile: ProfileEditorPage(profile: nil)
        case .editProfile(let id):
            if let profile = app.profiles.first(where: { $0.id == id }) {
                ProfileEditorPage(profile: profile)
            } else {
                StateMessage(.empty, title: "Profile removed", message: "This profile is no longer on this device.")
            }
        }
    }
}

/// iPhone Settings' × (every page of its stack): Bluebox's own dark circle
/// with a hairline, like Downloads' ⋯, with no system glass behind it.
private struct SettingsCloseButton: ViewModifier {
    var close: (() -> Void)?

    func body(content: Content) -> some View {
        #if os(iOS) || os(tvOS)
        if let close {
            content.toolbar {
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .confirmationAction) { button(close) }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .confirmationAction) { button(close) }
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }

    private func button(_ close: @escaping () -> Void) -> some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Palette.glassFill))
                .overlay(Circle().strokeBorder(.white.opacity(0.12)))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Close Settings")
        .accessibilityIdentifier("settingsClose")
    }
}

struct SettingsPageView: View {
    let page: SettingsPage
    var body: some View {
        switch page {
        case .account: AccountSettingsPage()
        case .profiles: SettingsForm(.profiles) { ProfilesSection(); StatisticsLinkSection() }
        case .appearance: AppearanceSettingsPage()
        case .languages: ProfileLanguagesPage()
        case .myPlayback: PlaybackSettingsPage()
        case .hiddenTitles: HiddenTitlesSettingsPage()
        case .playback: PlaybackSettingsPage()
        case .subtitles: SubtitlesSettingsPage()
        case .picture: PictureSettingsPage()
        case .torrents: TorrentsSettingsPage()
        case .downloads: DownloadsSettingsPage()
        case .sources: SourcesSettingsPage()
        case .catalog: CatalogSettingsPage()
        case .mobileData: MobileDataSettingsPage()
        case .notifications: NotificationsSettingsPage()
        case .privacy: PrivacySettingsPage()
        case .statistics: StatisticsPage()
        case .profileFeatures: ProfileFeaturesSettingsPage()
        case .homeLayout: HomeLayoutSettingsPage()
        case .storage: StorageSettingsPage()
        case .advanced: AdvancedSettingsPage()
        case .about: AboutSettingsPage()
        }
    }
}
