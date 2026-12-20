//
//  AddonDirectoryView.swift
//  Bluebox
//
//  Settings › Torrents & Debrid › Add-ons › Add-on Directory:
//  browse community Stremio add-ons with square CategoryChip filters, search,
//  manifest preview, direct Install, Configure via Safari/ASWebAuthenticationSession
//  (handling `bluebox://install-addon?manifest=...` callbacks and clipboard
//  manifest-URL detection — NEVER registering or hijacking `stremio://`), and
//  a clear third-party disclaimer.
//

import Addons
#if canImport(AuthenticationServices) && !os(tvOS)
import AuthenticationServices
#endif
import DesignSystem
import Domain
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct AddonDirectoryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var entries: [AddonDirectoryEntry] = []
    @State private var loading = true
    @State private var usedFallback = false
    @State private var selectedCategory: AddonDirectoryCategory = .all
    @State private var searchQuery = ""
    @State private var expandedEntryID: String?
    @State private var installingID: String?
    @State private var statusBanner: (ok: Bool, message: String)?
    @State private var clipboardManifestURL: URL?
    @State private var dismissedClipboardURL: URL?

    #if canImport(AuthenticationServices) && !os(tvOS)
    @State private var webSessionCoordinator = WebAuthSessionCoordinator()
    #endif

    private var filteredEntries: [AddonDirectoryEntry] {
        AddonDirectory.filter(entries, category: selectedCategory, query: searchQuery)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.l) {
                disclaimerCard

                if let detected = clipboardManifestURL, detected != dismissedClipboardURL, !isAlreadyInstalled(base: detected) {
                    clipboardBanner(url: detected)
                }

                if let statusBanner {
                    statusCard(ok: statusBanner.ok, message: statusBanner.message)
                }

                searchBar
                categoryChips

                if loading {
                    HStack(spacing: Spacing.m) {
                        ProgressView().tint(Palette.brandBright)
                        Text("Loading community add-ons…")
                            .font(.subheadline)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .padding(.vertical, Spacing.xl)
                    .frame(maxWidth: .infinity)
                } else if filteredEntries.isEmpty {
                    VStack(spacing: Spacing.s) {
                        Image(systemName: "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(Palette.textTertiary)
                        Text("No matching add-ons")
                            .font(.headline)
                            .foregroundStyle(Palette.textPrimary)
                        Text("Try another search term or category.")
                            .font(.subheadline)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .padding(.vertical, Spacing.xxl)
                    .frame(maxWidth: .infinity)
                } else {
                    if usedFallback {
                        Text("Showing curated community add-ons while the live directory is unreachable.")
                            .font(.caption)
                            .foregroundStyle(Palette.textTertiary)
                    }
                    LazyVStack(spacing: Spacing.m) {
                        ForEach(filteredEntries) { entry in
                            entryCard(entry)
                        }
                    }
                }
            }
            .padding(Spacing.l)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .blueboxScreen()
        .navigationTitle("Add-on Directory")
        .task {
            await loadDirectory()
            checkClipboard()
            await consumePendingCallbackIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                checkClipboard()
            }
        }
        .onChange(of: app.pendingAddonInstallURL) { _, _ in
            Task { await consumePendingCallbackIfNeeded() }
        }
    }

    // MARK: - Header & Controls

    private var disclaimerCard: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Palette.brandBright)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("Third-Party Community Add-ons")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text("Add-ons in this directory are built and hosted by independent third parties, not Bluebox. Bluebox does not host, control, or endorse their content. Only install add-ons you trust.")
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
    }

    private func clipboardBanner(url: URL) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(Palette.brandBright)
            VStack(alignment: .leading, spacing: 2) {
                Text("Add-on link found on clipboard")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text(verbatim: AddonURL.displayHost(url.absoluteString))
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 0)
            Button("Install") {
                Task {
                    await installLink(url.absoluteString, id: "clipboard")
                    dismissedClipboardURL = url
                    clipboardManifestURL = nil
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xs + 2)
            .background(Palette.brand, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .foregroundStyle(Color.white)
            .buttonStyle(.plain)

            Button {
                withAnimation(Motion.snappy(reduceMotion)) {
                    dismissedClipboardURL = url
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.textTertiary)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss clipboard add-on")
        }
        .padding(Spacing.m)
        .background(Palette.brand.opacity(0.14), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.brand.opacity(0.5), lineWidth: 1))
    }

    private func statusCard(ok: Bool, message: String) -> some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Palette.brandBright : Palette.warning)
            Text(ui: message)
                .font(.subheadline)
                .foregroundStyle(Palette.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(Spacing.m)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
    }

    private var searchBar: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.textTertiary)
            TextField("Search add-ons", text: $searchQuery)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s + 2)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.chipGap) {
                ForEach(AddonDirectoryCategory.allCases) { category in
                    CategoryChip(category.title, systemImage: category.systemImage, selected: selectedCategory == category) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            selectedCategory = category
                        }
                    }
                }
            }
        }
    }

    // MARK: - Entry Card

    private func entryCard(_ entry: AddonDirectoryEntry) -> some View {
        let installed = isAlreadyInstalled(base: entry.baseURL)
        let expanded = expandedEntryID == entry.id
        let isInstalling = installingID == entry.id

        return VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(alignment: .top, spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: Spacing.s) {
                        Text(verbatim: entry.name)
                            .font(.headline)
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)
                        if let version = entry.version, !version.isEmpty {
                            Text(verbatim: "v\(version)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(Palette.textTertiary)
                        }
                    }
                    Text(verbatim: entry.hostLabel)
                        .font(.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                    if let desc = entry.description {
                        Text(verbatim: desc)
                            .font(.subheadline)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(expanded ? nil : 2)
                    }
                }
                Spacer(minLength: 0)
            }

            // Category & capability tags (square corners: Radius.tag)
            HStack(spacing: Spacing.xs + 2) {
                ForEach(AddonDirectoryCategory.allCases.filter { $0 != .all && entry.categories.contains($0) }) { cat in
                    Text(ui: cat.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.textSecondary)
                        .padding(.horizontal, Spacing.s)
                        .padding(.vertical, 3)
                        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous))
                }
                if entry.isConfigurable {
                    Text("Configurable")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.brandBright)
                        .padding(.horizontal, Spacing.s)
                        .padding(.vertical, 3)
                        .background(Palette.brand.opacity(0.18), in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous))
                }
            }

            // Expandable manifest preview
            if expanded {
                manifestPreview(entry)
            }

            // Actions row
            HStack(spacing: Spacing.s) {
                Button {
                    withAnimation(Motion.standard(reduceMotion)) {
                        expandedEntryID = expanded ? nil : entry.id
                    }
                } label: {
                    Label(expanded ? "Hide Manifest" : "Manifest", systemImage: expanded ? "chevron.up" : "doc.text")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.textSecondary)
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, Spacing.xs + 3)
                        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                if installed {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                        Text("Installed")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.xs + 3)
                    .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous))
                } else {
                    if let configureURL = entry.configureURL {
                        Button {
                            openConfigure(url: configureURL)
                        } label: {
                            Label("Configure", systemImage: "safari")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Palette.textPrimary)
                                .padding(.horizontal, Spacing.m)
                                .padding(.vertical, Spacing.xs + 3)
                                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    if entry.canDirectInstall {
                        Button {
                            Task { await installLink(entry.transportURL.absoluteString, id: entry.id) }
                        } label: {
                            HStack(spacing: 6) {
                                if isInstalling {
                                    ProgressView().controlSize(.mini).tint(.white)
                                }
                                Text(isInstalling ? "Installing…" : "Install")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, Spacing.m)
                            .padding(.vertical, Spacing.xs + 3)
                            .background(Palette.brand, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(isInstalling)
                    }
                }
            }
        }
        .padding(Spacing.m)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1))
    }

    private func manifestPreview(_ entry: AddonDirectoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            manifestRow("ID", value: entry.manifestID)
            if !entry.resources.isEmpty {
                manifestRow("Resources", value: entry.resources.joined(separator: ", "))
            }
            if !entry.types.isEmpty {
                manifestRow("Types", value: entry.types.joined(separator: ", "))
            }
            if !entry.manifest.catalogs.isEmpty {
                manifestRow("Catalogs", value: "\(entry.manifest.catalogs.count)")
            }
            manifestRow("Manifest URL", value: entry.transportURL.absoluteString)
        }
        .padding(Spacing.s + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.chrome, in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous))
    }

    private func manifestRow(_ label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            Text(ui: label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Palette.textTertiary)
                .frame(width: 82, alignment: .leading)
            Text(verbatim: value)
                .font(.caption2.monospaced())
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }

    // MARK: - Actions

    private func loadDirectory() async {
        loading = true
        let directory = AddonDirectory()
        let result = await directory.fetchWithFallback()
        withAnimation(Motion.standard(reduceMotion)) {
            entries = result.entries
            usedFallback = result.usedFallback
            loading = false
        }
    }

    private func isAlreadyInstalled(base: URL) -> Bool {
        let normalized = base.absoluteString.lowercased()
        return app.addonSettings.customLinks.values.contains { $0.lowercased() == normalized }
    }

    private func installLink(_ link: String, id: String) async {
        installingID = id
        statusBanner = nil
        defer { installingID = nil }
        do {
            let addon = try await app.addAddon(link: link)
            withAnimation(Motion.standard(reduceMotion)) {
                statusBanner = (true, "Installed \(addon.name).")
            }
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error, context: .addons)
            withAnimation(Motion.standard(reduceMotion)) {
                statusBanner = (false, msg)
            }
        }
    }

    private func openConfigure(url: URL) {
        #if canImport(AuthenticationServices) && !os(tvOS)
        webSessionCoordinator.start(url: url, callbackScheme: AddonInstallLink.callbackScheme) { callbackURL in
            Task { @MainActor in
                if let callbackURL, let manifestBase = AddonInstallLink.parseCallback(callbackURL) {
                    await installLink(manifestBase.absoluteString, id: "callback")
                } else {
                    checkClipboard()
                }
            }
        } onFallbackOpen: {
            openURL(url)
        }
        #else
        openURL(url)
        #endif
    }

    private func consumePendingCallbackIfNeeded() async {
        guard let pending = app.pendingAddonInstallURL else { return }
        app.pendingAddonInstallURL = nil
        await installLink(pending.absoluteString, id: "callback")
    }

    private func checkClipboard() {
        #if os(iOS)
        let text = UIPasteboard.general.hasStrings ? UIPasteboard.general.string : nil
        #elseif os(macOS)
        let text = NSPasteboard.general.string(forType: .string)
        #else
        let text: String? = nil
        #endif
        let detected = AddonInstallLink.detectManifestLink(in: text)
        withAnimation(Motion.snappy(reduceMotion)) {
            clipboardManifestURL = detected
        }
    }
}

// MARK: - ASWebAuthenticationSession Coordinator

#if canImport(AuthenticationServices) && !os(tvOS)
@MainActor
private final class WebAuthSessionCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func start(
        url: URL,
        callbackScheme: String,
        onComplete: @escaping (URL?) -> Void,
        onFallbackOpen: @escaping () -> Void
    ) {
        let authSession = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
            Task { @MainActor in
                self?.session = nil
                if let callbackURL {
                    onComplete(callbackURL)
                } else if (error as? ASWebAuthenticationSessionError)?.code == .presentationContextInvalid {
                    onFallbackOpen()
                } else {
                    onComplete(nil)
                }
            }
        }
        authSession.presentationContextProvider = self
        authSession.prefersEphemeralWebBrowserSession = false
        self.session = authSession
        if !authSession.start() {
            self.session = nil
            onFallbackOpen()
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first?.windows.first(where: \.isKeyWindow) ?? scenes.first?.windows.first ?? ASPresentationAnchor()
        #elseif os(macOS)
        return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #endif
    }
}
#endif
