import DesignSystem
import Domain
import MediaSources
import SwiftUI
import Torrent
import UniformTypeIdentifiers

struct SourcesSettingsPage: View {
    @Environment(AppModel.self) private var app
    @State private var sources: [SourceRow] = []
    @State private var links: [DirectURLSource.Item] = []
    @State private var importingFolder = false
    @State private var addingLink = false
    @State private var addingServer: JellyfinSource.Flavour?
    @State private var addingWebDAV = false
    @State private var addingPlex = false
    /// Apple TV: Send Sources from iPhone's pairing sheet.
    @State private var receivingSources = false
    #if os(tvOS)
    /// The row whose actions are open (Apple TV, where a row is pressed for them).
    @State private var actionsFor: String?
    #endif
    @State private var confirmRemoveServer: SourceRow?

    struct SourceRow: Identifiable {
        let id: SourceID
        let name: String
        let kind: SourceKind
        let capabilities: SourceCapabilities
        var enabled: Bool
        var health: SourceHealth?
        /// Sources this row also switches: your own torrents and add-on releases share one "Torrents" row.
        var merged: [SourceID] = []
    }

    var body: some View {
        SettingsForm(.sources) {
            Section {
                ForEach($sources) { $row in
                    VStack(alignment: .leading, spacing: 4) {
                        #if os(tvOS)
                        // One thing to aim at: the row says On or Off and opens its actions.
                        tvRow(row.name, detail: capabilitySummary(row), value: row.enabled ? "On" : "Off", id: "source.\(row.id.rawValue)") {
                            BlueboxMenuButton(row.enabled ? "Turn Off" : "Turn On", systemImage: row.enabled ? "pause.circle" : "play.circle") {
                                setEnabled(!row.enabled, row: $row)
                            }
                            sourceActions(row)
                        }
                        #else
                        HStack(spacing: Spacing.s) {
                            Toggle(isOn: Binding(get: { row.enabled }, set: { on in
                                setEnabled(on, row: $row)
                            })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.name)
                                    Text(capabilitySummary(row)).font(.caption).foregroundStyle(Palette.textSecondary)
                                }
                            }
                            // Test and Remove in sight, not only behind a Control-click or a hold.
                            // After the switch, outside the row's toggle.
                            rowMenu(row.name) { sourceActions(row) }
                        }
                        #endif
                        if let h = row.health {
                            Label(h.message, systemImage: h.ok ? "checkmark.circle" : "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(h.ok ? Palette.brand : Palette.warning)
                        }
                    }
                    .settingsRow(row.name)  // "Open Movies" and other sources by name
                    // A folder comes back with Undo; a server needs signing in again, so it asks first.
                    .contextMenu {
                        Button("Test Connection") { Task { await test(row.id) } }
                        if row.kind == .localFolder {
                            Button("Remove", role: .destructive) { removeFolder(row) }
                        } else if [.jellyfin, .emby, .webdav, .plex].contains(row.kind) {
                            Button("Remove…", role: .destructive) { confirmRemoveServer = row }
                        }
                    }
                }
                #if os(tvOS)
                // Apple TV: no folders to pick; servers and add-ons come from the iPhone.
                Button("Send Sources from iPhone…") { receivingSources = true }
                    .accessibilityIdentifier("sendSourcesFromIPhone")
                    .settingsRow("Send Sources from iPhone")
                #endif
                // One row for every kind of source (five rows of "Add …" crowded the page).
                BlueboxMenu("Add Source") {
                    #if !os(tvOS)
                    BlueboxMenuButton("Folder…", systemImage: "folder") { importingFolder = true }
                    #endif
                    BlueboxMenuButton("Jellyfin Server…", systemImage: "server.rack") { addingServer = .jellyfin }
                    BlueboxMenuButton("Emby Server…", systemImage: "server.rack") { addingServer = .emby }
                    BlueboxMenuButton("Plex Server…", systemImage: "server.rack") { addingPlex = true }
                    BlueboxMenuButton("WebDAV Folder…", systemImage: "externaldrive.connected.to.line.below") { addingWebDAV = true }
                } label: {
                    Text("Add Source…")
                        .foregroundStyle(.tint)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("addSourceButton")
                .settingsRow("Add Source")
                // VLC could play smb:// but not list a share, and downloads and subtitles can't read it, so
                // SMB isn't a source; this says what works instead.
                #if os(tvOS)
                Text("Folders and .torrent files stay on your iPhone and Mac: an Apple TV has no files to open.")
                    .font(.caption).foregroundStyle(Palette.textSecondary)
                    .settingsRow("Folders on Apple TV")
                #else
                VStack(alignment: .leading, spacing: 2) {
                    Text("SMB Shares")
                    #if os(macOS)
                    Text("Bluebox can't open SMB (Windows) shares by itself. Connect to the share in Finder with Go › Connect to Server, then add it with Add Source › Folder. Or turn on WebDAV on the NAS and add that.")
                        .font(.caption).foregroundStyle(Palette.textSecondary)
                    #else
                    Text("Bluebox can't open SMB (Windows) shares by itself. Turn on WebDAV on the NAS or computer sharing them, then add it with Add Source › WebDAV Folder.")
                        .font(.caption).foregroundStyle(Palette.textSecondary)
                    #endif
                }
                .settingsRow("SMB Shares")
                #endif
                Button("Test All Sources") { Task { for s in sources { await test(s.id) } } }
                    .settingsRow("Test All Sources")
            } header: {
                Text("Sources")
            } footer: {
                Text("Bluebox plays from sources you're allowed to use. Add-ons and debrid are in Torrents & Debrid.")
            }

            Section {
                ForEach(links, id: \.url) { item in
                    #if os(tvOS)
                    tvRow(item.title, detail: Redactor.redact(item.url), value: nil, id: "link.\(item.url.absoluteString)") {
                        BlueboxMenuButton("Remove", systemImage: "trash", role: .destructive) { removeLink(item) }
                    }
                    #else
                    HStack(spacing: Spacing.s) {
                        VStack(alignment: .leading) {
                            Text(item.title)
                            Text(Redactor.redact(item.url)).font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        rowMenu(item.title) {
                            BlueboxMenuButton("Remove", systemImage: "trash", role: .destructive) { removeLink(item) }
                        }
                    }
                    .contextMenu { Button("Remove", role: .destructive) { removeLink(item) } }
                    #endif
                }
                Button("Add Link…") { addingLink = true }
                    .settingsRow("Add Link")
            } header: {
                Text("Direct Links")
            } footer: {
                Text("Video files or HLS streams you're allowed to watch.")
            }

            Section {
                if let name = app.debridLibraryName {
                    SettingsLink("Open \(name) Library") { DebridLibraryView() }
                        .settingsRow("Debrid Library")
                } else {
                    // Not set up: the way to set it up, rather than a disabled row.
                    SettingsPageLink("Set Up a Debrid Service", page: .torrents)
                        .settingsRow("Debrid Library")
                }
            } header: {
                Text("Debrid Library")
            } footer: {
                Text(app.debridLibraryName == nil
                     ? "With a debrid service, everything you've saved there plays here too."
                     : "Everything saved in your \(app.debridLibraryName ?? "debrid") account, ready to play.")
            }

            TorrentsSection()
        }
        .task(id: app.sourcesRevision) { await loadSources() }
        #if !os(tvOS)  // tvOS has no files to pick
        .fileImporter(isPresented: $importingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): Task { await app.addFolderReporting(url) }
            case .failure(let error): app.alert = AppAlert(title: "Couldn't add folder", message: UserFacingError.message(for: error))
            }
        }
        #endif
        .sheet(isPresented: $addingLink) { AddLinkSheet { await loadSources() } }
        .sheet(item: $addingServer) { AddMediaServerSheet(flavour: $0) }
        .sheet(isPresented: $addingWebDAV) { AddWebDAVSheet() }
        .sheet(isPresented: $addingPlex) { AddPlexSheet() }
        #if os(tvOS)
        .sheet(isPresented: $receivingSources) {
            ScrollView { KeyHandoffReceiveCard().padding(Spacing.xxl) }
        }
        #endif
        .confirmationDialog("Remove \(confirmRemoveServer?.name ?? "this server")?",
                            isPresented: Binding(get: { confirmRemoveServer != nil }, set: { if !$0 { confirmRemoveServer = nil } }),
                            titleVisibility: .visible, presenting: confirmRemoveServer) { row in
            Button("Remove", role: .destructive) { Task { await app.removeSource(row.id); await loadSources() } }
        } message: { row in
            Text(ui: row.kind == .plex ? "Bluebox forgets its sign-in. To add it again, you'll need to sign in to Plex."
                 : "Bluebox forgets its sign-in. To add it again, you'll need your username and password.")
        }
    }

    /// The ⋯ menu's entries, the same as the row's context menu. A folder comes
    /// back with Undo; a server needs signing in again, so it asks first.
    @BlueboxMenuBuilder private func sourceActions(_ row: SourceRow) -> [BlueboxMenuEntry] {
        BlueboxMenuButton("Test Connection", systemImage: "checkmark.circle") { Task { await test(row.id) } }
        if row.kind == .localFolder {
            BlueboxMenuButton("Remove", systemImage: "trash", role: .destructive) { removeFolder(row) }
        } else if [.jellyfin, .emby, .webdav, .plex].contains(row.kind) {
            BlueboxMenuButton("Remove…", systemImage: "trash", role: .destructive) { confirmRemoveServer = row }
        }
    }

    private func setEnabled(_ on: Bool, row: Binding<SourceRow>) {
        row.wrappedValue.enabled = on
        let ids = [row.wrappedValue.id] + row.wrappedValue.merged
        Task { for id in ids { await app.setSourceEnabled(id, on) } }
    }

    #if os(tvOS)
    /// A source or link on the TV: the whole row is pressed for its actions,
    /// with no small switch or ⋯ to aim at (the Apple TV polish page, question 3).
    private func tvRow(_ name: String, detail: String, value: LocalizedStringKey?, id: String,
                       @BlueboxMenuBuilder _ entries: @escaping @MainActor () -> [BlueboxMenuEntry]) -> some View {
        Button { actionsFor = id } label: {
            HStack(spacing: Spacing.l) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name)
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: Spacing.l)
                if let value { Text(value).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(TVSourceRowStyle())
        .blueboxMenu(isPresented: Binding(get: { actionsFor == id }, set: { actionsFor = $0 ? id : nil }),
                     title: name, content: entries)
        .accessibilityIdentifier(id)
    }

    /// A row, not a link: white words (not the list's theme-coloured ones),
    /// turning dark on the white of the focused row, like the menu it opens.
    private struct TVSourceRowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration) }
        struct RowBody: View {
            let configuration: Configuration
            @Environment(\.isFocused) private var focused
            @Environment(\.accessibilityReduceMotion) private var reduceMotion
            var body: some View {
                configuration.label
                    .foregroundStyle(focused ? Color.black : Palette.textPrimary)
                    .padding(.horizontal, Spacing.l).padding(.vertical, Spacing.s)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(.white.opacity(focused ? 1 : 0)))
                    .scaleEffect(focused && !reduceMotion ? (configuration.isPressed ? 1 : 1.02) : 1)
                    .animation(Motion.focus(reduceMotion), value: focused)
                    .padding(.horizontal, -Spacing.l)  // the words stay lined up with the other rows
            }
        }
    }
    #endif

    /// ⋯ at the end of a row: its actions where they can be seen and tapped.
    private func rowMenu(_ name: String, @BlueboxMenuBuilder _ entries: @escaping @MainActor () -> [BlueboxMenuEntry]) -> some View {
        BlueboxMenu(name, content: entries) {
            Image(systemName: "ellipsis.circle")
                .font(.body)
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .fixedSize()
        .accessibilityLabel("Actions for \(name)")
    }

    /// Removes a folder at once, with Undo: the folder itself isn't touched.
    private func removeFolder(_ row: SourceRow) {
        let config = app.sourceConfigurations.first { $0.id == row.id }
        Task {
            await app.removeSource(row.id)
            await loadSources()
            app.showToast(AppToast("Removed \(row.name)", actionTitle: "Undo") { [app] in
                guard let config else { return }
                Task { await app.restoreLocalFolder(config) }
            })
        }
    }

    /// Removes a direct link at once, with Undo.
    private func removeLink(_ item: DirectURLSource.Item) {
        Task {
            await app.removeDirectLink(item.url)
            await loadSources()
            app.showToast(AppToast("Removed \(item.title)", actionTitle: "Undo") { [app] in
                Task { try? await app.addDirectLink(url: item.url, title: item.title, matching: item.mediaKey) }
            })
        }
    }

    private func capabilitySummary(_ row: SourceRow) -> String {
        var parts: [String] = []
        if row.capabilities.contains(.play) { parts.append("Streams") }
        if row.capabilities.contains(.download) { parts.append("Downloads") }
        if row.capabilities.contains(.externalSubtitles) { parts.append("Subtitles") }
        return parts.joined(separator: " · ")
    }

    private func loadSources() async {
        var rows: [SourceRow] = []
        for s in await app.registry.all() {
            // The debrid library only means something once a debrid service is set up.
            if s.id == SidebarSource.debridLibraryID && app.debridLibraryName == nil { continue }
            #if os(tvOS)
            // Apple TV keeps no downloads (tvOS can clear its storage at any time).
            if s.id == SourceID("downloads") { continue }
            #endif
            rows.append(SourceRow(id: s.id, name: s.displayName, kind: s.kind, capabilities: s.capabilities,
                                  enabled: await app.registry.isEnabled(s.id)))
        }
        sources = Self.mergingTorrents(rows)
        links = await app.directLinkItems()
    }

    /// Your own torrents and add-on releases ("Torrents & Debrid") are both
    /// torrents to the user, so they share one "Torrents" row and switch together.
    static func mergingTorrents(_ rows: [SourceRow]) -> [SourceRow] {
        guard let mine = rows.firstIndex(where: { $0.kind == .torrent }),
              let addons = rows.firstIndex(where: { $0.kind == .addons }) else { return rows }
        var out = rows
        let other = rows[addons]
        out[mine] = SourceRow(id: rows[mine].id, name: "Torrents", kind: .torrent,
                              capabilities: rows[mine].capabilities.union(other.capabilities),
                              enabled: rows[mine].enabled || other.enabled, merged: [other.id])
        out.remove(at: addons)
        return out
    }

    private func test(_ id: SourceID) async {
        guard let source = await app.registry.source(id) else { return }
        let health = await source.testConnection()
        if let i = sources.firstIndex(where: { $0.id == id }) { sources[i].health = health }
    }
}

extension AppModel {
    /// Undo for removing a folder source: adds the same folder back from its bookmark.
    func restoreLocalFolder(_ config: SourceConfiguration) async {
        guard let b64 = config.settings["bookmark"], let data = Data(base64Encoded: b64) else { return }
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        do { try await addLocalFolder(url) } catch {
            alert = AppAlert(title: "Couldn't add the folder back", message: UserFacingError.message(for: error))
        }
    }
}

struct TorrentsSection: View {
    @Environment(AppModel.self) private var app
    @State private var items: [TorrentSource.Item] = []
    @State private var statuses: [InfoHash: TorrentStatus] = [:]
    @State private var adding = false
    /// Removing deletes the downloaded files, which Undo can't bring back, so it asks first.
    @State private var confirmRemove: TorrentSource.Item?

    var body: some View {
        Section {
            ForEach(items, id: \.infoHash) { item in
                TorrentRow(item: item, status: statuses[item.infoHash])
                    .contextMenu { Button("Remove and Delete Files…", role: .destructive) { confirmRemove = item } }
            }
            // The sheet and polling hang off this row: SettingsForm reads sections
            // by their content, so the Section itself carries no modifiers.
            Button("Add Torrent…") { adding = true }
                .accessibilityIdentifier("addTorrentButton")
                .settingsRow("Add Torrent")
                .sheet(isPresented: $adding) { AddTorrentSheet { await load() } }
                .confirmationDialog("Remove “\(confirmRemove?.title ?? "this torrent")”?",
                                    isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                                    titleVisibility: .visible, presenting: confirmRemove) { item in
                    Button("Remove and Delete Files", role: .destructive) { Task { await remove(item) } }
                } message: { _ in
                    Text("Its downloaded files are deleted from this device.")
                }
                .task(id: app.sourcesRevision) {
                    await load()
                    while !Task.isCancelled {
                        for item in items { statuses[item.infoHash] = await app.torrentStatus(item.infoHash) }
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
        } header: {
            Text("Your Torrents")
        } footer: {
            Text("A magnet link or .torrent file for something you have the right to watch. It downloads in order, so you can start watching at once. Bluebox never searches for torrents.")
        }
    }

    private func load() async { items = await app.torrentItems() }

    private func remove(_ item: TorrentSource.Item) async {
        await app.removeTorrent(item.infoHash)
        await load()
    }
}

struct TorrentRow: View {
    let item: TorrentSource.Item
    let status: TorrentStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).lineLimit(1)
            if let status {
                if case .downloading = status.phase { ProgressView(value: status.fraction).tint(Palette.brand).animation(Motion.progress, value: status.fraction) }
                Text(detail(status)).font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ s: TorrentStatus) -> String {
        let size = ByteCountFormatter.string(fromByteCount: s.wantedBytes, countStyle: .file)
        let matched = item.matches.isEmpty ? "Not matched to the catalog" : "\(item.matches.count) matched"
        switch s.phase {
        case .fetchingMetadata: return "Getting file list…"
        case .complete: return "Downloaded · \(size) · \(matched)"
        case .paused: return "Paused · \(Int(s.fraction * 100))% of \(size) · \(matched)"
        case .failed(let reason): return reason
        case .downloading:
            let rate = ByteCountFormatter.string(fromByteCount: Int64(s.bytesPerSecond), countStyle: .file)
            return "\(Int(s.fraction * 100))% of \(size) · \(s.peers) peer\(s.peers == 1 ? "" : "s") · \(rate)/s · \(matched)"
        }
    }
}

struct AddTorrentSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onDone: () async -> Void
    @State private var magnet = ""
    @State private var error: String?
    @State private var working = false
    @State private var picking = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("magnet:?xt=urn:btih:…", text: $magnet, axis: .vertical)
                    .lineLimit(1...4)
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("magnetField")
                #if !os(tvOS)  // an Apple TV has no files to pick
                Button { picking = true } label: { Label("Choose a .torrent File…", systemImage: "doc") }
                #endif
                if working {
                    HStack { ProgressView().controlSize(.small); Text("Getting the file list…").font(.footnote) }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(Palette.warning) }
                Text("Only add torrents you have the right to download and watch. Video files are matched to the catalog by name. MP4, MOV and M4V play while downloading.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .formStyle(.grouped)
            .navigationTitle("Add Torrent")
            // A sheet's error and progress ease in rather than popping into the form.
            .animation(Motion.standard(reduceMotion), value: error)
            .animation(Motion.standard(reduceMotion), value: working)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await run { try await app.addTorrent(magnet: magnet) } } }
                        .disabled(magnet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
                }
            }
            #if !os(tvOS)
            .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "torrent") ?? .data]) { result in
                guard case .success(let url) = result else { return }
                Task { await run { try await app.addTorrent(file: url) } }
            }
            #endif
        }
        .frame(minWidth: 420, minHeight: 320)
        .preferredColorScheme(.dark)
    }

    private func run(_ body: () async throws -> TorrentSource.Item) async {
        working = true; error = nil
        defer { working = false }
        do {
            _ = try await body()
            await onDone()
            dismiss()
        } catch {
            self.error = UserFacingError.message(for: error)
        }
    }
}

/// Signs in to a Jellyfin or Emby server. They take the same details; the
/// differences (Emby's `/emby` path and its own auth headers) are handled by
/// `JellyfinSource` once the server says which it is.
struct AddMediaServerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let flavour: JellyfinSource.Flavour
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Server Address", text: $server)
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("jellyfinServerField")
                TextField("Username", text: $username)
                    .textContentType(.username)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.password)
                if let error { Text(error).font(.footnote).foregroundStyle(Palette.warning) }
                Text("The server's address, such as https://media.example.com or http://192.168.1.20:8096. Bluebox signs in once and keeps only the server's access token, in your Keychain. Use https:// for servers outside your home network.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                Text("What you watch here and on the server's own apps stays in step: watched, unwatched and where you stopped.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .formStyle(.grouped)
            .navigationTitle(flavour == .emby ? Text("Add Emby Server") : Text("Add Jellyfin Server"))
            .animation(Motion.standard(reduceMotion), value: error)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(working ? "Signing In…" : "Sign In") { Task { await save() } }
                        .disabled(server.isEmpty || username.isEmpty || working)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .preferredColorScheme(.dark)
    }

    private func save() async {
        working = true; error = nil
        defer { working = false }
        do {
            try await app.addMediaServer(flavour, server: server, username: username, password: password)
            dismiss()
        } catch SourceError.unauthorized {
            error = "The server didn't accept that username and password."
        } catch {
            self.error = UserFacingError.message(for: error)
        }
    }
}

struct AddWebDAVSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Folder Address", text: $server)
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("webdavServerField")
                TextField("Username", text: $username)
                    .textContentType(.username)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.password)
                if let error { Text(error).font(.footnote).foregroundStyle(Palette.warning) }
                Text("A folder of videos on a NAS, Nextcloud or other WebDAV server, by its address, such as https://nas.example.com/dav/Movies. Its subfolders are scanned and matched to the catalog by file name. The password is kept in your Keychain. Use https:// for servers outside your home network.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .formStyle(.grouped)
            .navigationTitle("Add WebDAV Folder")
            .animation(Motion.standard(reduceMotion), value: error)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(working ? "Connecting…" : "Add") { Task { await save() } }
                        .disabled(server.isEmpty || working)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .preferredColorScheme(.dark)
    }

    private func save() async {
        working = true; error = nil
        defer { working = false }
        do {
            try await app.addWebDAV(server: server, username: username, password: password)
            dismiss()
        } catch SourceError.unauthorized {
            error = "The server didn't accept that username and password."
        } catch {
            self.error = UserFacingError.message(for: error)
        }
    }
}

/// Plex sign-in: plex.tv in the browser (finds the server by itself), or a
/// server address and token typed in.
struct AddPlexSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var server = ""
    @State private var token = ""
    @State private var pin: PlexSource.PIN?
    /// Waiting on plex.tv; closing the sheet stops it.
    @State private var signIn: Task<Void, Never>?
    @State private var signInError: String?
    @State private var connectError: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let pin {
                        HStack { ProgressView().controlSize(.small); Text("Waiting for you to allow Bluebox on plex.tv…").font(.footnote) }
                        LabeledContent("Code", value: pin.code)
                        Button("Open plex.tv Again") { openURL(pin.authURL) }
                    } else {
                        Button("Sign In with Plex…") { signIn = Task { await signInWithPlex() } }
                            .disabled(working)
                            .accessibilityIdentifier("plexSignInButton")
                    }
                    // Each error sits with the way in that caused it, like the other sheets' errors.
                    if let signInError { Text(signInError).font(.footnote).foregroundStyle(Palette.warning) }
                } footer: {
                    Text("Opens plex.tv in your browser. Bluebox finds your server and keeps only its access token, in your Keychain.")
                }
                Section {
                    TextField("Server Address", text: $server)
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("plexServerField")
                    SecureField("Token", text: $token)
                    Button(working && pin == nil ? "Connecting…" : "Connect") { Task { await connect() } }
                        .disabled(server.isEmpty || token.isEmpty || working)
                    if let connectError { Text(connectError).font(.footnote).foregroundStyle(Palette.warning) }
                } header: {
                    Text("Or Enter the Server")
                } footer: {
                    Text("The address with its port, such as https://plex.example.com:32400 or http://192.168.1.20:32400. Use https:// for servers outside your home network. The token is your X-Plex-Token.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Plex Server")
            .animation(Motion.standard(reduceMotion), value: signInError)
            .animation(Motion.standard(reduceMotion), value: connectError)
            .animation(Motion.standard(reduceMotion), value: pin == nil)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .preferredColorScheme(.dark)
        .onDisappear { signIn?.cancel() }
    }

    private func signInWithPlex() async {
        working = true; signInError = nil; connectError = nil
        defer { working = false; pin = nil }
        do {
            let pin = try await app.startPlexSignIn()
            self.pin = pin
            openURL(pin.authURL)
            if try await app.finishPlexSignIn(pin) { dismiss() } else { signInError = "Plex sign-in timed out. Try again." }
        } catch is CancellationError {
        } catch {
            signInError = UserFacingError.message(for: error)
        }
    }

    private func connect() async {
        working = true; signInError = nil; connectError = nil
        defer { working = false }
        do {
            try await app.addPlex(server: server, token: token)
            dismiss()
        } catch SourceError.unauthorized {
            connectError = "The server didn't accept that token."
        } catch {
            connectError = UserFacingError.message(for: error)
        }
    }
}

struct AddLinkSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onDone: () async -> Void
    @State private var urlText = ""
    @State private var title = ""
    @State private var match = true
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("https://…/movie.mp4", text: $urlText)
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                TextField("Title", text: $title)
                Toggle("Match to catalog by title", isOn: $match)
                    .settingsRow("Match to Catalog by Title")
                if let error { Text(error).font(.footnote).foregroundStyle(Palette.warning) }
                Text("Only add links you have the right to stream. MP4, MOV, M4V and HLS (.m3u8) are supported.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .formStyle(.grouped)
            .navigationTitle("Add Link")
            .animation(Motion.standard(reduceMotion), value: error)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await save() } }.disabled(urlText.isEmpty || title.isEmpty || saving)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .preferredColorScheme(.dark)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespaces)) else { error = "That isn't a valid URL."; return }
        var key: MediaKey?
        if match {
            key = await app.makeMatcher()(MediaNameParser.parse(filename: title))
        }
        do {
            try await app.addDirectLink(url: url, title: title, matching: key)
            await onDone()
            dismiss()
        } catch {
            self.error = UserFacingError.message(for: error)
        }
    }
}
