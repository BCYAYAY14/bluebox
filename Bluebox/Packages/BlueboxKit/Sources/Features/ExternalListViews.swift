import DesignSystem
import Domain
import Metadata
import SwiftUI
import Sync

/// Full-page view for an MDBList or Trakt custom list (from Home's "See All" or
/// My Library › Lists).
struct ExternalListDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let list: PinnedExternalList

    @State private var titles: [Title] = []
    @State private var isLoading = true
    @State private var error: Error?

    private var isPinned: Bool {
        app.externalLists.isPinned(list.homeRowID)
    }

    private var sourceBadge: RowSourceBadge {
        switch list.source {
        case .mdblist: RowSourceBadge("MDBList", tone: .brand)
        case .trakt: RowSourceBadge("Trakt", tone: .warm)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let inset = Spacing.pageInset(for: geo.size.width)
            let metrics = CardMetrics(containerWidth: geo.size.width)
            let grid = FittedGrid(width: geo.size.width - inset * 2, minimum: metrics.posterWidth, gap: Spacing.cardGap)

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    header(inset: inset)
                    content(grid: grid, inset: inset)
                }
                .padding(.vertical, Spacing.l)
            }
            .reportsHeaderScroll()
        }
        .blueboxScreen()
        .navigationTitle(list.title)
        .task(id: "\(list.id)-\(app.currentProfileID)-\(app.contentFilterRevision)-\(app.catalogMode == .live)") {
            await load()
        }
        .refreshable { await load() }
        .reloadsWhenBackOnline(error != nil) { await load() }
    }

    private func header(inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .center, spacing: Spacing.s) {
                Text(verbatim: list.title)
                    .font(Typography.pageTitle)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(2)
                RowSourceBadgeView(sourceBadge)
                Spacer(minLength: Spacing.s)
                Button {
                    withAnimation(Motion.snappy(reduceMotion)) {
                        app.externalLists.togglePin(list)
                    }
                } label: {
                    Label(isPinned ? "Pinned to Home" : "Pin to Home",
                          systemImage: isPinned ? "pin.fill" : "pin")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isPinned ? .white : Palette.textPrimary)
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, Spacing.s)
                        .background(
                            isPinned ? Palette.brand : Palette.surface,
                            in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .strokeBorder(isPinned ? Palette.brand : Palette.edge)
                        )
                }
                .buttonStyle(PressableStyle())
                .accessibilityIdentifier("externalList.pinToggle")
            }

            if let owner = list.owner, !owner.isEmpty {
                HStack(spacing: 4) {
                    Text("by")
                    Text(verbatim: owner)
                }
                .font(.footnote)
                .foregroundStyle(Palette.textTertiary)
            }
        }
        .padding(.horizontal, inset)
    }

    @ViewBuilder
    private func content(grid: FittedGrid, inset: CGFloat) -> some View {
        if isLoading && titles.isEmpty {
            LazyVGrid(columns: grid.columns, alignment: .leading, spacing: Spacing.cardGap) {
                ForEach(0..<(grid.count * 2), id: \.self) { _ in
                    SkeletonBlock(width: grid.itemWidth, height: grid.itemWidth * 1.5)
                }
            }
            .shimmering()
            .padding(.horizontal, inset)
            .accessibilityElement()
            .accessibilityLabel("Loading")
        } else if let error {
            if app.settings.isOffline || UserFacingError.isOffline(error) {
                OfflineMessage(reason: "External lists need an internet connection.") {
                    Task { await load() }
                }
            } else {
                StateMessage(
                    .failed,
                    title: "Couldn't load list",
                    message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                    actionTitle: "Try Again"
                ) {
                    Task { await load() }
                }
            }
        } else if titles.isEmpty {
            StateMessage(
                systemImage: "list.bullet.rectangle",
                title: "No titles to show",
                message: "This list has no movies or shows matching this profile's settings."
            )
        } else {
            LazyVGrid(columns: grid.columns, alignment: .leading, spacing: Spacing.cardGap) {
                ForEach(titles) { title in
                    TitleCardLink(title) {
                        PosterCard(title: title, app: app, width: grid.itemWidth)
                    }
                }
            }
            .padding(.horizontal, inset)
        }
    }

    private func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            titles = try await app.externalListReader.titles(for: list)
        } catch is CancellationError {
            return
        } catch {
            self.error = error
        }
    }
}

/// Browsing & pinning UI for MDBList and Trakt custom lists inside My Library › Lists.
struct ExternalListsBrowserView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pushRoute) private var pushRoute
    @Environment(\.openSettingsPage) private var openSettingsPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let source: ExternalListSource
    let inset: CGFloat

    // MDBList state
    @State private var urlInput = ""
    @State private var urlError: String?
    @State private var addingURL = false
    @State private var searchQuery = ""
    @State private var mdbUserLists: [MDBListSummary] = []
    @State private var mdbSearchResults: [MDBListSummary] = []
    @State private var loadingMDB = false
    @State private var searchingMDB = false
    @State private var mdbError: String?

    // Trakt state
    @State private var traktOwn: [TraktExternalList] = []
    @State private var traktLiked: [TraktExternalList] = []
    @State private var loadingTrakt = false
    @State private var traktError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            switch source {
            case .mdblist: mdblistContent
            case .trakt: traktContent
            }
        }
        .padding(.horizontal, inset)
        .task(id: "\(source.rawValue)-\(app.hasMDBListKey)-\(app.trakt.isConnected)") {
            await loadForSource()
        }
    }

    // MARK: - MDBList

    @ViewBuilder
    private var mdblistContent: some View {
        // Add by URL or numeric ID
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Add MDBList by URL or ID")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.textPrimary)

            HStack(spacing: Spacing.s) {
                TextField("https://mdblist.com/lists/user/slug or ID", text: $urlInput)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, 10)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            .strokeBorder(urlError != nil ? Palette.warning : Palette.edge)
                    )
                    .onSubmit { Task { await addMDBListFromInput() } }
                    .accessibilityIdentifier("mdblist.urlInput")

                Button {
                    Task { await addMDBListFromInput() }
                } label: {
                    Group {
                        if addingURL {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Pin")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, 10)
                    .background(Palette.brand, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .disabled(addingURL || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("mdblist.addButton")
            }

            if let urlError {
                Text(verbatim: urlError)
                    .font(.caption)
                    .foregroundStyle(Palette.warning)
            } else {
                Text("Public mdblist.com/lists/user/slug URLs work without an API key.")
                    .font(.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        }

        // Pinned MDBList lists
        let pinned = app.externalLists.pinnedLists(for: .mdblist)
        if !pinned.isEmpty {
            listSection("Pinned on Home") {
                ForEach(pinned) { list in
                    pinnedListRow(list)
                }
            }
        }

        // Optional API key features: own lists & search
        if app.hasMDBListKey {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Search Public Lists")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                HStack(spacing: Spacing.s) {
                    TextField("Search MDBList lists…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, 10)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .strokeBorder(Palette.edge)
                        )
                        .onSubmit { Task { await searchMDBLists() } }
                    Button {
                        Task { await searchMDBLists() }
                    } label: {
                        Group {
                            if searchingMDB {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Search")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .foregroundStyle(Palette.textPrimary)
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, 10)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .strokeBorder(Palette.edge)
                        )
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(searchingMDB || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !mdbSearchResults.isEmpty {
                listSection("Search Results") {
                    ForEach(mdbSearchResults) { summary in
                        externalListRow(PinnedExternalList.from(summary), subtitle: summary.owner)
                    }
                }
            }

            if loadingMDB && mdbUserLists.isEmpty {
                HStack(spacing: Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Loading your MDBList lists…")
                        .font(.footnote)
                        .foregroundStyle(Palette.textSecondary)
                }
            } else if let mdbError {
                Text(verbatim: mdbError)
                    .font(.footnote)
                    .foregroundStyle(Palette.warning)
            } else if !mdbUserLists.isEmpty {
                listSection("Your MDBList Lists") {
                    ForEach(mdbUserLists) { summary in
                        externalListRow(PinnedExternalList.from(summary), subtitle: summary.owner)
                    }
                }
            }
        } else {
            HStack(spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Want your own lists and search?")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Palette.textPrimary)
                    Text("Add a free MDBList API key in Settings › Catalog & Ratings.")
                        .font(.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
                Spacer(minLength: Spacing.s)
                Button("Settings") {
                    openSettingsPage(.catalog)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .padding(Spacing.m)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .strokeBorder(Palette.edge)
            )
        }
    }

    // MARK: - Trakt

    @ViewBuilder
    private var traktContent: some View {
        let pinned = app.externalLists.pinnedLists(for: .trakt)
        if !pinned.isEmpty {
            listSection("Pinned on Home") {
                ForEach(pinned) { list in
                    pinnedListRow(list)
                }
            }
        }

        if !app.trakt.isConnected {
            StateMessage(
                systemImage: "list.bullet.rectangle",
                title: "Connect Trakt to browse your lists",
                message: "Pin your own Trakt lists and liked community lists to Home, independent of library list syncing.",
                actionTitle: "Open Account Settings"
            ) {
                openSettingsPage(.account)
            }
        } else if loadingTrakt && traktOwn.isEmpty && traktLiked.isEmpty {
            HStack(spacing: Spacing.s) {
                ProgressView().controlSize(.small)
                Text("Loading your Trakt lists…")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
        } else if let traktError {
            StateMessage(
                .failed,
                title: "Couldn't load Trakt lists",
                message: traktError,
                actionTitle: "Try Again"
            ) {
                Task { await loadTraktLists() }
            }
        } else if traktOwn.isEmpty && traktLiked.isEmpty {
            StateMessage(
                systemImage: "list.bullet.rectangle",
                title: "No Trakt lists yet",
                message: "Create or like a list on trakt.tv and it will appear here ready to pin to Home."
            )
        } else {
            if !traktOwn.isEmpty {
                listSection("Your Trakt Lists") {
                    ForEach(traktOwn) { list in
                        externalListRow(PinnedExternalList.from(list), subtitle: "\(list.itemCount) items")
                    }
                }
            }
            if !traktLiked.isEmpty {
                listSection("Liked Trakt Lists") {
                    ForEach(traktLiked) { list in
                        externalListRow(PinnedExternalList.from(list), subtitle: "by \(list.owner) · \(list.itemCount) items")
                    }
                }
            }
        }
    }

    // MARK: - Shared Row Components

    private func listSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(ui: title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.textSecondary)
            VStack(spacing: Spacing.xs) {
                content()
            }
        }
    }

    private func pinnedListRow(_ list: PinnedExternalList) -> some View {
        externalListRow(list, subtitle: list.owner.map { "by \($0)" })
    }

    private func externalListRow(_ list: PinnedExternalList, subtitle: String?) -> some View {
        let pinned = app.externalLists.isPinned(list.homeRowID)
        let badge = list.source == .mdblist
            ? RowSourceBadge("MDBList", tone: .brand)
            : RowSourceBadge("Trakt", tone: .warm)

        return HStack(spacing: Spacing.m) {
            Button {
                pushRoute(.externalList(list))
            } label: {
                HStack(spacing: Spacing.s) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: Spacing.s) {
                            Text(verbatim: list.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Palette.textPrimary)
                                .lineLimit(1)
                            RowSourceBadgeView(badge)
                        }
                        if let subtitle, !subtitle.isEmpty {
                            Text(verbatim: subtitle)
                                .font(.caption)
                                .foregroundStyle(Palette.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: Spacing.s)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(Motion.snappy(reduceMotion)) {
                    app.externalLists.togglePin(list)
                }
            } label: {
                Label(pinned ? "Pinned" : "Pin", systemImage: pinned ? "pin.fill" : "pin")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(pinned ? .white : Palette.textSecondary)
                    .padding(.horizontal, Spacing.s + 2)
                    .padding(.vertical, 6)
                    .background(
                        pinned ? Palette.brand : Palette.elevated,
                        in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                            .strokeBorder(pinned ? Palette.brand : Palette.edge)
                    )
            }
            .buttonStyle(PressableStyle())
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 2)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                .strokeBorder(Palette.edge)
        )
    }

    // MARK: - Actions

    private func loadForSource() async {
        switch source {
        case .mdblist:
            guard app.hasMDBListKey else { return }
            await loadMDBUserLists()
        case .trakt:
            guard app.trakt.isConnected else { return }
            await loadTraktLists()
        }
    }

    private func loadMDBUserLists() async {
        loadingMDB = true
        mdbError = nil
        defer { loadingMDB = false }
        do {
            mdbUserLists = try await app.mdblistClient.userLists()
        } catch is CancellationError {
            return
        } catch {
            mdbError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func searchMDBLists() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchingMDB = true
        mdbError = nil
        defer { searchingMDB = false }
        do {
            mdbSearchResults = try await app.mdblistClient.searchLists(query: query)
        } catch is CancellationError {
            return
        } catch {
            mdbError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func addMDBListFromInput() async {
        urlError = nil
        guard let ref = MDBListReference.parse(urlInput) else {
            urlError = "Enter a valid mdblist.com/lists/user/slug URL or numeric list ID."
            return
        }
        if case .id = ref, !app.hasMDBListKey {
            urlError = "Numeric list IDs require an MDBList API key in Settings › Catalog & Ratings."
            return
        }
        addingURL = true
        defer { addingURL = false }
        do {
            let summary = try await app.mdblistClient.listInfo(for: ref)
            let pinned = PinnedExternalList.from(summary)
            withAnimation(Motion.snappy(reduceMotion)) {
                app.externalLists.pin(pinned)
                urlInput = ""
            }
            app.showToast(AppToast(pinned.title, message: "Pinned to Home", verbatim: .title))
        } catch {
            urlError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func loadTraktLists() async {
        loadingTrakt = true
        traktError = nil
        defer { loadingTrakt = false }
        do {
            let result = try await app.trakt.fetchCustomLists()
            traktOwn = result.own
            traktLiked = result.liked
        } catch is CancellationError {
            return
        } catch {
            traktError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
