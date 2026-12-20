//
//  StremioImportView.swift
//  Bluebox
//
//  Settings › Torrents & Debrid › Add-ons › Import from Stremio:
//  sign in with Stremio email & password (never persisted) or paste an authKey,
//  preview discovered add-ons (with Skipped tags for Cinemeta/installed) and
//  library summary, then import selected add-ons for the current profile and
//  merge watchlist + watch progress via CatalogKeyBridge without overwriting
//  newer local watch progress.
//

import Addons
import DesignSystem
import Domain
import Foundation
import Metadata
import Observation
import Persistence
import SwiftUI

// MARK: - View

struct StremioImportView: View {
    enum AuthMode: String, CaseIterable, Identifiable {
        case credentials
        case authKey

        var id: String { rawValue }
        var title: String {
            switch self {
            case .credentials: "Email & Password"
            case .authKey: "Auth Key"
            }
        }
    }

    enum Step: Equatable {
        case signIn
        case loading
        case preview
        case importing
        case completed(ImportSummary)
    }

    struct ImportSummary: Equatable {
        let addonsInstalled: Int
        let addonsFailed: Int
        let watchlistAdded: Int
        let progressMerged: Int
        let preservedLocalProgress: Int
    }

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var authMode: AuthMode = .credentials
    @State private var email = ""
    @State private var password = ""
    @State private var authKeyInput = ""

    @State private var step: Step = .signIn
    @State private var errorMessage: String?

    @State private var accountEmail: String?
    @State private var plannedAddons: [StremioAddonImportItem] = []
    @State private var selectedAddonIDs: Set<String> = []
    @State private var remoteLibrary: [StremioLibraryItem] = []
    @State private var importLibrary = true
    @State private var statusLine = ""

    private var selectableAddons: [StremioAddonImportItem] {
        plannedAddons.filter(\.isSelectable)
    }

    private var skippedAddons: [StremioAddonImportItem] {
        plannedAddons.filter { !$0.isSelectable }
    }

    private var libraryWatchlistCount: Int {
        remoteLibrary.filter { $0.isInWatchlist && StremioImportPlanner.mediaKey(for: $0) != nil }.count
    }

    private var libraryWatchedCount: Int {
        remoteLibrary.filter { item in
            guard StremioImportPlanner.mediaKey(for: item) != nil, let s = item.state else { return false }
            let pos = (s.timeOffsetMs ?? 0) / 1000.0
            return s.timesWatched > 0 || s.flaggedWatched > 0 || pos >= ProgressPolicy.standard.minimumResumePosition
        }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                switch step {
                case .signIn:
                    signInSection
                case .loading:
                    progressCard(title: "Reading Stremio Account…", detail: statusLine)
                case .preview:
                    previewSection
                case .importing:
                    progressCard(title: "Importing…", detail: statusLine)
                case .completed(let summary):
                    completedSection(summary)
                }

                if let errorMessage {
                    errorBanner(errorMessage)
                }
            }
            .padding(Spacing.l)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .blueboxScreen()
        .navigationTitle("Import from Stremio")
    }

    // MARK: - Sign In

    private var signInSection: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Bring your Stremio add-ons and library into Bluebox.")
                    .font(.headline)
                    .foregroundStyle(Palette.textPrimary)
                Text("Your password is sent directly to Stremio once to obtain a temporary session key and is never stored by Bluebox.")
                    .font(.subheadline)
                    .foregroundStyle(Palette.textSecondary)
            }

            HStack(spacing: Spacing.chipGap) {
                ForEach(AuthMode.allCases) { mode in
                    CategoryChip(mode.title, selected: authMode == mode) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            authMode = mode
                            errorMessage = nil
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: Spacing.m) {
                if authMode == .credentials {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Email")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.textSecondary)
                        TextField("you@example.com", text: $email)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.emailAddress)
                            .textContentType(.emailAddress)
                            #endif
                            .padding(Spacing.m)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
                    }

                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Password")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.textSecondary)
                        SecureField("Password", text: $password)
                            .textFieldStyle(.plain)
                            #if os(iOS)
                            .textContentType(.password)
                            #endif
                            .onSubmit { Task { await fetchAccountData() } }
                            .padding(Spacing.m)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
                    }
                } else {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Stremio Auth Key")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.textSecondary)
                        TextField("Paste authKey", text: $authKeyInput)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .onSubmit { Task { await fetchAccountData() } }
                            .padding(Spacing.m)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
                        Text("Use this if you prefer not to enter your password.")
                            .font(.caption)
                            .foregroundStyle(Palette.textTertiary)
                    }
                }
            }

            Button {
                Task { await fetchAccountData() }
            } label: {
                Text("Preview Import")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Spacing.m)
                    .background(canSubmitSignIn ? Palette.brand : Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .foregroundStyle(canSubmitSignIn ? Color.white : Palette.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmitSignIn)
        }
    }

    private var canSubmitSignIn: Bool {
        switch authMode {
        case .credentials:
            !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
        case .authKey:
            !authKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    // MARK: - Preview

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready to Import")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Palette.textPrimary)
                    if let accountEmail {
                        Text(verbatim: accountEmail)
                            .font(.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
                Spacer()
                Button("Change Account") {
                    withAnimation(Motion.standard(reduceMotion)) {
                        resetToSignIn()
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Palette.brandBright)
            }

            // Add-ons Checklist
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack {
                    Text("Add-ons")
                        .font(.headline)
                        .foregroundStyle(Palette.textPrimary)
                    Spacer()
                    if !selectableAddons.isEmpty {
                        Button(selectedAddonIDs.count == selectableAddons.count ? "Deselect All" : "Select All") {
                            withAnimation(Motion.snappy(reduceMotion)) {
                                if selectedAddonIDs.count == selectableAddons.count {
                                    selectedAddonIDs.removeAll()
                                } else {
                                    selectedAddonIDs = Set(selectableAddons.map(\.id))
                                }
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.brandBright)
                    }
                }

                if plannedAddons.isEmpty {
                    Text("No add-ons were found in this Stremio account.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.textSecondary)
                        .padding(Spacing.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                } else {
                    VStack(spacing: Spacing.s) {
                        ForEach(selectableAddons) { item in
                            addonChecklistRow(item, selected: selectedAddonIDs.contains(item.id))
                        }
                        ForEach(skippedAddons) { item in
                            skippedAddonRow(item)
                        }
                    }
                }
            }

            // Library Summary
            VStack(alignment: .leading, spacing: Spacing.m) {
                Toggle(isOn: $importLibrary) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Merge Stremio Library")
                            .font(.headline)
                            .foregroundStyle(Palette.textPrimary)
                        Text("\(libraryWatchlistCount) watchlist · \(libraryWatchedCount) watched or in progress")
                            .font(.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
                .tint(Palette.brand)
                .padding(Spacing.m)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))

                Text("Existing Bluebox watchlist items are kept, and newer local watch progress is never overwritten.")
                    .font(.caption)
                    .foregroundStyle(Palette.textTertiary)
            }

            let nothingSelected = selectedAddonIDs.isEmpty && (!importLibrary || (libraryWatchlistCount == 0 && libraryWatchedCount == 0))
            Button {
                Task { await performImport() }
            } label: {
                Text(importButtonTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Spacing.m)
                    .background(nothingSelected ? Palette.elevated : Palette.brand, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .foregroundStyle(nothingSelected ? Palette.textTertiary : Color.white)
            }
            .buttonStyle(.plain)
            .disabled(nothingSelected)
        }
    }

    private var importButtonTitle: String {
        let addonCount = selectedAddonIDs.count
        if addonCount > 0 && importLibrary {
            return "Import \(addonCount) Add-on\(addonCount == 1 ? "" : "s") & Merge Library"
        } else if addonCount > 0 {
            return "Import \(addonCount) Add-on\(addonCount == 1 ? "" : "s")"
        } else {
            return "Merge Library"
        }
    }

    private func addonChecklistRow(_ item: StremioAddonImportItem, selected: Bool) -> some View {
        Button {
            withAnimation(Motion.snappy(reduceMotion)) {
                if selected {
                    selectedAddonIDs.remove(item.id)
                } else {
                    selectedAddonIDs.insert(item.id)
                }
            }
        } label: {
            HStack(spacing: Spacing.m) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.title3)
                    .foregroundStyle(selected ? Palette.brandBright : Palette.textTertiary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.remote.manifest.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                    if let base = item.baseURL {
                        Text(verbatim: AddonURL.displayHost(base.absoluteString))
                            .font(.caption)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let version = item.remote.manifest.version, !version.isEmpty {
                    Text(verbatim: "v\(version)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(Palette.textTertiary)
                }
            }
            .padding(Spacing.m)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(selected ? Palette.brand.opacity(0.6) : Palette.edge, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func skippedAddonRow(_ item: StremioAddonImportItem) -> some View {
        let reason = item.skipReason ?? .unsupported
        return HStack(spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.remote.manifest.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                Text(ui: reason.explanation)
                    .font(.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Text(ui: reason.badgeTitle)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, 3)
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous))
        }
        .padding(Spacing.m)
        .background(Palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
    }

    // MARK: - Progress & Completed

    private func progressCard(title: String, detail: String) -> some View {
        HStack(spacing: Spacing.m) {
            ProgressView()
                .tint(Palette.brandBright)
            VStack(alignment: .leading, spacing: 2) {
                Text(ui: title)
                    .font(.headline)
                    .foregroundStyle(Palette.textPrimary)
                if !detail.isEmpty {
                    Text(ui: detail)
                        .font(.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.l)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
    }

    private func completedSection(_ summary: ImportSummary) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(spacing: Spacing.m) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Palette.brandBright)
                Text("Import Complete")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Palette.textPrimary)
            }

            VStack(alignment: .leading, spacing: Spacing.s) {
                summaryRow("Add-ons installed", value: "\(summary.addonsInstalled)")
                if summary.addonsFailed > 0 {
                    summaryRow("Add-ons skipped (unreachable)", value: "\(summary.addonsFailed)")
                }
                summaryRow("Watchlist titles added", value: "\(summary.watchlistAdded)")
                summaryRow("Watch progress merged", value: "\(summary.progressMerged)")
                if summary.preservedLocalProgress > 0 {
                    summaryRow("Newer local progress preserved", value: "\(summary.preservedLocalProgress)")
                }
            }
            .padding(Spacing.m)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))

            Button {
                withAnimation(Motion.standard(reduceMotion)) {
                    resetToSignIn()
                }
            } label: {
                Text("Import Another Account")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.brandBright)
            }
        }
    }

    private func summaryRow(_ label: String, value: String) -> some View {
        HStack {
            Text(ui: label)
                .font(.subheadline)
                .foregroundStyle(Palette.textSecondary)
            Spacer()
            Text(verbatim: value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(Palette.textPrimary)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.warning)
            Text(ui: message)
                .font(.subheadline)
                .foregroundStyle(Palette.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(Spacing.m)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
    }

    // MARK: - Actions

    private func resetToSignIn() {
        password = ""
        authKeyInput = ""
        accountEmail = nil
        plannedAddons = []
        selectedAddonIDs = []
        remoteLibrary = []
        errorMessage = nil
        step = .signIn
    }

    private func fetchAccountData() async {
        errorMessage = nil
        step = .loading
        statusLine = authMode == .credentials ? "Signing in to Stremio…" : "Checking auth key…"

        let client = StremioAccountClient()
        do {
            let session: StremioSession
            switch authMode {
            case .credentials:
                let currentPassword = password
                session = try await client.login(email: email, password: currentPassword)
                // Discard password immediately once authKey is obtained.
                password = ""
            case .authKey:
                session = try StremioAccountClient.session(fromAuthKey: authKeyInput)
            }

            accountEmail = session.email
            statusLine = "Fetching add-ons and library…"

            async let addonsTask = client.fetchAddonCollection(authKey: session.authKey)
            async let libraryTask = client.fetchLibraryItems(authKey: session.authKey)

            let remoteAddons = try await addonsTask
            let libraryItems = (try? await libraryTask) ?? []

            let plan = StremioImportPlanner.planAddons(remote: remoteAddons, existing: app.addonSettings)
            withAnimation(Motion.standard(reduceMotion)) {
                plannedAddons = plan
                selectedAddonIDs = Set(plan.filter(\.isSelectable).map(\.id))
                remoteLibrary = libraryItems
                step = .preview
            }
        } catch {
            // Ensure password is cleared on auth errors only if desired? Keep typed email, clear sensitive state on reset.
            withAnimation(Motion.standard(reduceMotion)) {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                step = .signIn
            }
        }
    }

    private func performImport() async {
        errorMessage = nil
        step = .importing

        var addonsInstalled = 0
        let addonsFailed = 0

        // 1. Install selected add-ons for the current profile.
        let chosen = selectableAddons.filter { selectedAddonIDs.contains($0.id) }
        for item in chosen {
            guard let base = item.baseURL else { continue }
            statusLine = "Installing \(item.remote.manifest.name)…"
            app.installImportedAddon(base: base, manifest: item.remote.manifest)
            addonsInstalled += 1
        }

        // 2. Merge library items via CatalogKeyBridge without overwriting newer local progress.
        var watchlistAdded = 0
        var progressMerged = 0
        var preservedLocal = 0

        if importLibrary && !remoteLibrary.isEmpty {
            statusLine = "Resolving titles…"
            let keyMap = await resolveKeysWithBridge(for: remoteLibrary)

            statusLine = "Merging watchlist and progress…"
            do {
                let existingWatchlist = Set((try await app.store.watchlist()).map(\.key))
                var existingProgress: [MediaKey: WatchProgress] = [:]
                for item in remoteLibrary {
                    guard let (rawKey, kind) = StremioImportPlanner.mediaKey(for: item) else { continue }
                    let resolved = keyMap[rawKey] ?? rawKey
                    if kind == .movie {
                        if let existing = try await app.store.progress(for: resolved) {
                            existingProgress[resolved] = existing
                        }
                    } else if let vid = item.state?.videoID,
                              let parsed = StremioImportPlanner.parseEpisodeVideoID(vid),
                              let epKey = resolved.episode(season: parsed.season, episode: parsed.episode),
                              let existing = try await app.store.progress(for: epKey) {
                        existingProgress[epKey] = existing
                    }
                }

                let mergePlan = StremioImportPlanner.planLibraryMerge(
                    items: remoteLibrary,
                    existingWatchlist: existingWatchlist,
                    existingProgress: existingProgress,
                    keyResolver: { keyMap[$0] ?? $0 }
                )

                if !mergePlan.titlesToCache.isEmpty {
                    try await app.store.store(mergePlan.titlesToCache)
                }
                if !mergePlan.watchlistToAdd.isEmpty {
                    try await app.store.setWatchlisted(mergePlan.watchlistToAdd, true)
                    watchlistAdded = mergePlan.watchlistToAdd.count
                }
                for progress in mergePlan.progressToSave {
                    try await app.store.save(progress)
                    progressMerged += 1
                }
                preservedLocal = mergePlan.preservedLocalProgressCount

                if !mergePlan.isEmpty {
                    app.libraryRevision += 1
                    app.account.scheduleSync()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }

        let summary = ImportSummary(
            addonsInstalled: addonsInstalled,
            addonsFailed: addonsFailed,
            watchlistAdded: watchlistAdded,
            progressMerged: progressMerged,
            preservedLocalProgress: preservedLocal
        )
        withAnimation(Motion.standard(reduceMotion)) {
            step = .completed(summary)
        }
    }

    /// Maps IMDb keys to TMDB keys via `CatalogKeyBridge` when Bluebox is in TMDB live catalog mode.
    private func resolveKeysWithBridge(for items: [StremioLibraryItem]) async -> [MediaKey: MediaKey] {
        guard app.catalogMode == .live else { return [:] }
        let bridge = app.keyBridge
        let uniqueKeys = Array(Set(items.compactMap { StremioImportPlanner.mediaKey(for: $0)?.key }.filter { $0.imdbID != nil }))
        guard !uniqueKeys.isEmpty else { return [:] }

        var resolved: [MediaKey: MediaKey] = [:]
        // Bounded concurrency so we don't overwhelm Cinemeta on large libraries.
        let batchSize = 8
        for start in stride(from: 0, to: uniqueKeys.count, by: batchSize) {
            let slice = uniqueKeys[start..<min(start + batchSize, uniqueKeys.count)]
            await withTaskGroup(of: (MediaKey, MediaKey?).self) { group in
                for key in slice {
                    group.addTask {
                        let mapped = await bridge.key(for: key, toTMDB: true)
                        return (key, mapped)
                    }
                }
                for await (raw, mapped) in group {
                    if let mapped { resolved[raw] = mapped }
                }
            }
        }
        return resolved
    }
}
