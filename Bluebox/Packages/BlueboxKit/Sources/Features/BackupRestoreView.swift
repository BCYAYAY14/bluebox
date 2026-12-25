import Addons
import DesignSystem
import Domain
import Foundation
import Persistence
import SwiftUI
import Sync
import UniformTypeIdentifiers

// MARK: - UTType & FileDocument

#if !os(tvOS)
extension UTType {
    static var blueboxBackup: UTType {
        UTType(exportedAs: "app.bluebox.backup", conformingTo: .json)
    }
}

struct BackupSnapshotDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.blueboxBackup, .json] }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw BackupSnapshotError.invalidFormat
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#endif

// MARK: - Settings › Account & Sync Card

/// Card in Settings › Account & Sync for exporting, restoring, and LAN-transferring
/// `.blueboxbackup` snapshots.
struct BackupRestoreCard: View {
    @Environment(AppModel.self) private var app
    @State private var showExport = false
    @State private var showRestore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccountSectionHeader(title: "Backup & Restore")
                .settingsRow("Backup & Restore")
                .accountRow("Backup & Restore")
            Hairline()
            #if !os(tvOS)
            AccountActionRow(
                title: "Export Backup",
                detail: "Save your profiles, settings, add-ons, and optionally your library or passphrase-encrypted keys to a .blueboxbackup file."
            ) {
                showExport = true
            }
            .accessibilityIdentifier("exportBackupButton")
            AccountActionRow(
                title: "Restore Backup",
                detail: "Open a .blueboxbackup file, preview what's inside, and merge or replace this device's setup."
            ) {
                showRestore = true
            }
            .accessibilityIdentifier("restoreBackupButton")
            #else
            AccountInfoRow(
                title: "Transfer from iPhone",
                detail: "Export a backup on your iPhone and choose Send to Apple TV to restore your profiles, settings, add-ons, and library over your local network."
            ) {
                Text("Ready")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.brandBright)
            }
            #endif
        }
        #if !os(tvOS)
        .sheet(isPresented: $showExport) {
            BackupExportSheet()
        }
        .sheet(isPresented: $showRestore) {
            BackupRestoreSheet()
        }
        #if os(iOS)
        .onChange(of: app.backupToPreview, initial: true) { _, url in
            if url != nil { showRestore = true }
        }
        #endif
        #endif
    }
}

// MARK: - Export Sheet

#if !os(tvOS)
struct BackupExportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Defaults to Settings & Structure Only (no secrets, no local library).
    @State private var includeSecrets = false
    @State private var includeLibrary = false
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""

    @State private var isBuilding = false
    @State private var exportDocument: BackupSnapshotDocument?
    @State private var showExporter = false
    @State private var errorMessage: String?
    @State private var successMessage: String?
    #if os(iOS)
    @State private var snapshotToSendToTV: BackupSnapshot?
    #endif

    private var passphraseValid: Bool {
        !includeSecrets || (passphrase.count >= BackupCrypto.minimumPassphraseLength && passphrase == confirmPassphrase)
    }

    private var passphraseHint: String? {
        guard includeSecrets else { return nil }
        if passphrase.isEmpty {
            return "Enter a passphrase of at least \(BackupCrypto.minimumPassphraseLength) characters."
        }
        if passphrase.count < BackupCrypto.minimumPassphraseLength {
            return "Passphrase must be at least \(BackupCrypto.minimumPassphraseLength) characters."
        }
        if !confirmPassphrase.isEmpty && passphrase != confirmPassphrase {
            return "Passphrases don't match."
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    headerCard
                    optionsSection
                    if includeSecrets {
                        passphraseSection
                            .transition(.opacity)
                    }
                    if let errorMessage {
                        AccountErrorText(text: errorMessage)
                    }
                    if let successMessage {
                        AccountHelperText(text: successMessage, ok: true)
                    }
                    actionsSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.xl)
            }
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Export Backup")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.brand)
        .animation(Motion.standard(reduceMotion), value: includeSecrets)
        .animation(Motion.standard(reduceMotion), value: includeLibrary)
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument ?? BackupSnapshotDocument(),
            contentType: .blueboxBackup,
            defaultFilename: defaultFileName()
        ) { result in
            switch result {
            case .success:
                errorMessage = nil
                successMessage = "Backup exported."
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    errorMessage = error.localizedDescription
                }
            }
        }
        #if os(iOS)
        .sheet(item: Binding(
            get: { snapshotToSendToTV.map(IdentifiableSnapshot.init) },
            set: { snapshotToSendToTV = $0?.snapshot }
        )) { item in
            SendSnapshotToAppleTVSheet(snapshot: item.snapshot)
        }
        #endif
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Settings & Structure Only by default")
                .font(.headline.weight(.bold))
                .foregroundStyle(Palette.textPrimary)
            Text("Exports your profiles, preferences, non-secret sources, and add-on metadata. API keys and custom add-on links are never written in plain text.")
                .font(.subheadline)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s) {
                BackupTag(text: "Schema v\(BackupSnapshot.currentSchemaVersion)")
                if includeSecrets {
                    BackupTag(text: "AES-256-GCM", accent: true)
                }
                if includeLibrary {
                    BackupTag(text: "With Library", accent: true)
                }
            }
            .padding(.top, Spacing.xs)
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Palette.edge, lineWidth: 1)
        )
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            AccountInfoRow(
                title: "Include API keys & add-on links (encrypted with passphrase)",
                detail: "Encrypts your API keys, custom add-on manifest links, and media server credentials with PBKDF2 + AES-256-GCM."
            ) {
                Toggle("Include API keys & add-on links (encrypted with passphrase)", isOn: $includeSecrets)
                    .labelsHidden()
                    .tint(Palette.brand)
                    .accessibilityIdentifier("exportIncludeSecretsToggle")
            }
            AccountInfoRow(
                title: "Include local library",
                detail: "Adds My List, watch progress, and custom lists for the current profile."
            ) {
                Toggle("Include local library", isOn: $includeLibrary)
                    .labelsHidden()
                    .tint(Palette.brand)
                    .accessibilityIdentifier("exportIncludeLibraryToggle")
            }
        }
    }

    private var passphraseSection: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Encryption Passphrase")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.textPrimary)
            SecureField("Passphrase (at least 8 characters)", text: $passphrase)
                .textFieldStyle(.plain)
                .padding(.horizontal, Spacing.m)
                .frame(height: AccountTheme.fieldHeight)
                .background(AccountTheme.fieldFill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(AccountTheme.fieldBorder, lineWidth: 1)
                )
                .accessibilityIdentifier("exportPassphraseField")
            SecureField("Confirm passphrase", text: $confirmPassphrase)
                .textFieldStyle(.plain)
                .padding(.horizontal, Spacing.m)
                .frame(height: AccountTheme.fieldHeight)
                .background(AccountTheme.fieldFill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(AccountTheme.fieldBorder, lineWidth: 1)
                )
                .accessibilityIdentifier("exportConfirmPassphraseField")
            if let passphraseHint {
                Text(ui: passphraseHint)
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private var actionsSection: some View {
        VStack(spacing: Spacing.m) {
            Button {
                Task { await exportToFile() }
            } label: {
                if isBuilding {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Export .blueboxbackup")
                }
            }
            .buttonStyle(AccountPrimaryButtonStyle())
            .disabled(isBuilding || !passphraseValid)
            .accessibilityIdentifier("confirmExportBackupButton")

            #if os(iOS)
            Button {
                Task { await prepareForAppleTV() }
            } label: {
                Label("Send to Apple TV", systemImage: "appletv.fill")
            }
            .buttonStyle(SecondaryButtonStyle(fullWidth: true))
            .disabled(isBuilding || !passphraseValid)
            .accessibilityIdentifier("exportSendToAppleTVButton")
            #endif
        }
        .padding(.top, Spacing.s)
    }

    private func defaultFileName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return "Bluebox-\(formatter.string(from: Date()))"
    }

    private func exportToFile() async {
        isBuilding = true
        errorMessage = nil
        successMessage = nil
        defer { isBuilding = false }
        do {
            let snapshot = try await app.buildBackupSnapshot(
                includeLibrary: includeLibrary,
                includeSecrets: includeSecrets,
                passphrase: includeSecrets ? passphrase : nil
            )
            let data = try snapshot.encodedData()
            exportDocument = BackupSnapshotDocument(data: data)
            showExporter = true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    #if os(iOS)
    private func prepareForAppleTV() async {
        isBuilding = true
        errorMessage = nil
        defer { isBuilding = false }
        do {
            snapshotToSendToTV = try await app.buildBackupSnapshot(
                includeLibrary: includeLibrary,
                includeSecrets: includeSecrets,
                passphrase: includeSecrets ? passphrase : nil
            )
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
    #endif
}

// MARK: - Restore Sheet

struct BackupRestoreSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var snapshot: BackupSnapshot?
    @State private var mode: BackupRestoreMode = .merge
    @State private var passphrase = ""
    @State private var decryptedSecrets: BackupSecretsPayload?
    @State private var showImporter = false
    @State private var selectedFile: URL?
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var restoreReport: BackupRestoreReport?
    #if os(iOS)
    @State private var showSendToTV = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var localBackups: [URL] = []
    #endif

    init(initialSnapshot: BackupSnapshot? = nil) {
        _snapshot = State(initialValue: initialSnapshot)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    if let snapshot {
                        diffPreviewCard(snapshot)
                        if snapshot.encryptedSecrets != nil {
                            secretsUnlockSection(snapshot)
                        }
                        modeSelectorSection
                        if let errorMessage {
                            AccountErrorText(text: errorMessage)
                        }
                        if let restoreReport {
                            AccountHelperText(text: restoreReport.summary, ok: true)
                        }
                        restoreActions(snapshot)
                    } else if selectedFile != nil {
                        ProgressView()
                    } else {
                        emptyPickerState
                        if let errorMessage {
                            AccountErrorText(text: errorMessage)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.xl)
            }
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Restore Backup")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.brand)
        .animation(Motion.standard(reduceMotion), value: snapshot != nil)
        .animation(Motion.snappy(reduceMotion), value: mode)
        .animation(Motion.standard(reduceMotion), value: decryptedSecrets != nil)
        // Ask Files for the original URL. A provider can present an older
        // backup as a generic item. Check the extension and schema ourselves.
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item]) { result in
            handleImportedFile(result)
        }
        .task(id: selectedFile) {
            guard let url = selectedFile else { return }
            let read = await Task.detached(priority: .userInitiated) {
                Result { try BackupSnapshot.readBackup(at: url) }
            }.value
            guard !Task.isCancelled, selectedFile == url else { return }
            selectedFile = nil
            switch read {
            case .success(let backup): snapshot = backup
            case .failure(let error):
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        #if os(iOS)
        .onChange(of: app.backupToPreview, initial: true) { _, url in
            guard let url else { return }
            app.backupToPreview = nil
            showImporter = false
            handleImportedFile(.success(url))
        }
        .sheet(isPresented: $showSendToTV) {
            if let snapshot {
                SendSnapshotToAppleTVSheet(snapshot: snapshot)
            }
        }
        #endif
    }

    private var emptyPickerState: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Choose a .blueboxbackup file to inspect what's inside before restoring.")
                .font(.subheadline)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showImporter = true
            } label: {
                Label("Choose .blueboxbackup File", systemImage: "doc.badge.arrow.up")
            }
            .buttonStyle(AccountPrimaryButtonStyle())
            .accessibilityIdentifier("chooseBackupFileButton")
            #if os(iOS)
            Text("You can also copy a backup into this app’s folder in Files, then select it here.")
                .font(.subheadline)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    do {
                        let files = try await Task.detached {
                            try BackupSnapshot.localBackups(in: AppFolders.documents)
                        }.value
                        if !Task.isCancelled { localBackups = files }
                    } catch {
                        if !Task.isCancelled { errorMessage = error.localizedDescription }
                    }
                }
            ForEach(localBackups, id: \.self) { url in
                Button {
                    handleImportedFile(.success(url))
                } label: {
                    HStack {
                        Image(systemName: "doc.text")
                        Text(verbatim: url.lastPathComponent)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityIdentifier("localBackupFile")
            }
            #endif
        }
    }

    private func diffPreviewCard(_ snapshot: BackupSnapshot) -> some View {
        let diff = snapshot.diffSummary
        return VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Diff Preview")
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(Palette.textSecondary)
            Text(diff.headline)
                .font(.headline.weight(.bold))
                .foregroundStyle(Palette.textPrimary)
                .accessibilityIdentifier("backupDiffHeadline")

            AccountFlowLayout(spacing: Spacing.s, lineSpacing: Spacing.s) {
                BackupTag(text: diff.profileCount == 1 ? "1 profile" : "\(diff.profileCount) profiles")
                BackupTag(text: diff.addonCount == 1 ? "1 add-on" : "\(diff.addonCount) add-ons")
                BackupTag(text: diff.settingCount == 1 ? "1 setting" : "\(diff.settingCount) settings")
                if diff.sourceCount > 0 {
                    BackupTag(text: diff.sourceCount == 1 ? "1 source" : "\(diff.sourceCount) sources")
                }
                if diff.watchlistCount > 0 {
                    BackupTag(text: "\(diff.watchlistCount) My List")
                }
                if diff.progressCount > 0 {
                    BackupTag(text: "\(diff.progressCount) progress")
                }
                if diff.customListCount > 0 {
                    BackupTag(text: diff.customListCount == 1 ? "1 list" : "\(diff.customListCount) lists")
                }
                if diff.hasEncryptedSecrets {
                    BackupTag(text: decryptedSecrets != nil ? "Secrets unlocked" : "Encrypted secrets", accent: true)
                }
            }

            Text("Exported \(snapshot.exportedAt.formatted(date: .abbreviated, time: .shortened)) · Bluebox \(snapshot.appVersion)")
                .font(.caption)
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Palette.edge, lineWidth: 1)
        )
    }

    private func secretsUnlockSection(_ snapshot: BackupSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let decryptedSecrets {
                AccountHelperText(
                    text: "Unlocked \(decryptedSecrets.totalCount) secret(s). They will be restored to this device's Keychain.",
                    ok: true
                )
            } else {
                Text("This backup includes encrypted API keys & add-on links")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text("Enter the backup passphrase to restore them, or leave blank to restore only non-secret settings.")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Spacing.s) {
                    SecureField("Passphrase", text: $passphrase)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, Spacing.m)
                        .frame(height: AccountTheme.fieldHeight)
                        .background(AccountTheme.fieldFill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .strokeBorder(AccountTheme.fieldBorder, lineWidth: 1)
                        )
                        .accessibilityIdentifier("restorePassphraseField")
                    Button("Unlock") {
                        unlockSecrets(from: snapshot)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(passphrase.isEmpty)
                    .accessibilityIdentifier("unlockBackupSecretsButton")
                }
            }
        }
    }

    /// Square-cornered Merge vs Replace chip selector (never Capsule, never segmented Picker).
    private var modeSelectorSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Restore Mode")
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(Palette.textSecondary)
            HStack(spacing: Spacing.s) {
                ForEach(BackupRestoreMode.allCases) { option in
                    let selected = mode == option
                    Button {
                        withAnimation(Motion.snappy(reduceMotion)) { mode = option }
                    } label: {
                        Text(ui: option.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Spacing.m)
                            .background(
                                selected ? Palette.wash : Palette.elevated,
                                in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                    .strokeBorder(selected ? Palette.brand : Palette.edge, lineWidth: selected ? 1.5 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("restoreMode_\(option.rawValue)")
                }
            }
            Text(ui: mode.summary)
                .font(.footnote)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func restoreActions(_ snapshot: BackupSnapshot) -> some View {
        VStack(spacing: Spacing.m) {
            Button {
                Task { await applyRestore(snapshot) }
            } label: {
                if isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Text(mode == .merge ? "Merge Backup" : "Replace with Backup")
                }
            }
            .buttonStyle(AccountPrimaryButtonStyle())
            .disabled(isWorking)
            .accessibilityIdentifier("confirmRestoreBackupButton")

            #if os(iOS)
            Button {
                showSendToTV = true
            } label: {
                Label("Send to Apple TV", systemImage: "appletv.fill")
            }
            .buttonStyle(SecondaryButtonStyle(fullWidth: true))
            .disabled(isWorking)
            .accessibilityIdentifier("restoreSendToAppleTVButton")
            #endif

            Button("Choose Another File") {
                self.snapshot = nil
                self.decryptedSecrets = nil
                self.passphrase = ""
                self.errorMessage = nil
                self.restoreReport = nil
                showImporter = true
            }
            .buttonStyle(SecondaryButtonStyle(fullWidth: true))
            .disabled(isWorking)
        }
        .padding(.top, Spacing.s)
    }

    private func handleImportedFile(_ result: Result<URL, Error>) {
        errorMessage = nil
        restoreReport = nil
        decryptedSecrets = nil
        passphrase = ""
        switch result {
        case .success(let url):
            snapshot = nil
            mode = .merge
            selectedFile = url
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func unlockSecrets(from snapshot: BackupSnapshot) {
        guard let box = snapshot.encryptedSecrets else { return }
        do {
            decryptedSecrets = try BackupCrypto.decrypt(box, passphrase: passphrase)
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func applyRestore(_ snapshot: BackupSnapshot) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        let report = await app.restoreBackupSnapshot(snapshot, mode: mode, decryptedSecrets: decryptedSecrets)
        restoreReport = report
    }
}
#endif

// MARK: - Square-Cornered Tag Helper

/// Compact square-cornered badge using `Radius.tag` (never `Capsule()`).
struct BackupTag: View {
    let text: String
    var accent: Bool = false

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(accent ? Palette.brandBright : Palette.textSecondary)
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 4)
            .background(
                accent ? Palette.wash : Palette.elevated,
                in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                    .strokeBorder(accent ? Palette.brand.opacity(0.6) : Palette.edge, lineWidth: 1)
            )
    }
}

private struct IdentifiableSnapshot: Identifiable {
    let id = UUID()
    let snapshot: BackupSnapshot
}

// MARK: - Send Snapshot to Apple TV (iOS LAN Push)

#if os(iOS)
struct SendSnapshotToAppleTVSheet: View {
    let snapshot: BackupSnapshot

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sender = KeyHandoffSender()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.xl)
            }
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Send to Apple TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.brand)
        .animation(Motion.standard(reduceMotion), value: sender.phase)
        .animation(Motion.standard(reduceMotion), value: sender.tvs)
        .onAppear { sender.startBrowsing() }
        .onDisappear { sender.stop() }
    }

    @ViewBuilder private var content: some View {
        switch sender.phase {
        case .browsing:
            Text("On the Apple TV, open Bluebox and go to Settings › Account & Sync. It shows up here.")
                .foregroundStyle(Palette.textSecondary)
            BackupTag(text: snapshot.diffSummary.headline, accent: true)
            if sender.tvs.isEmpty {
                if let browseError = sender.browseError {
                    AccountErrorText(text: browseError)
                } else {
                    HStack(spacing: Spacing.m) {
                        ProgressView()
                        Text("Looking for Apple TVs…").foregroundStyle(Palette.textSecondary)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(sender.tvs) { tv in
                        Button { Task { await sender.pair(with: tv) } } label: {
                            HStack {
                                Label(tv.name, systemImage: "appletv.fill").foregroundStyle(Palette.textPrimary)
                                Spacer(minLength: 0)
                                SettingsChevron()
                            }
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SettingsRowPressStyle())
                        Hairline()
                    }
                }
            }
            KeyHandoffManualAddressSection(sender: sender)
        case .connecting:
            HStack(spacing: Spacing.m) {
                ProgressView()
                Text("Connecting…").foregroundStyle(Palette.textSecondary)
            }
        case .comparing(let code, _):
            Text("Does the Apple TV show this number?").font(.headline)
            Text(code)
                .font(.system(size: 52, weight: .bold, design: .rounded).monospacedDigit())
            Text("If it doesn't, someone else may be answering. Don't send.")
                .font(.footnote).foregroundStyle(Palette.textSecondary)
            Button { Task { await sender.sendSnapshot(snapshot) } } label: {
                Text("It Matches, Send Backup")
            }
            .buttonStyle(AccountPrimaryButtonStyle())
            Button("It Doesn't Match") { sender.cancel() }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true))
        case .sending:
            HStack(spacing: Spacing.m) {
                ProgressView()
                Text("Sending backup…").foregroundStyle(Palette.textSecondary)
            }
        case .sent:
            Label("Sent", systemImage: "checkmark.circle.fill")
                .font(.title3.weight(.bold))
                .foregroundStyle(Palette.brandBright)
            Text("Choose Merge or Replace on the Apple TV to finish restoring.")
                .foregroundStyle(Palette.textSecondary)
            Button("Done") { dismiss() }
                .buttonStyle(AccountPrimaryButtonStyle())
        case .failed(let message):
            AccountErrorText(text: message)
            Button("Try Again") { sender.cancel() }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true))
        }
    }
}
#endif

// MARK: - AppModel Export & Restore Logic

public struct BackupRestoreReport: Equatable, Sendable {
    public var profilesApplied: Int
    public var preferencesApplied: Int
    public var addonsApplied: Int
    public var libraryItemsApplied: Int
    public var secretsApplied: Int

    public var summary: String {
        var parts: [String] = []
        if profilesApplied > 0 { parts.append("\(profilesApplied) profile(s)") }
        if addonsApplied > 0 { parts.append("\(addonsApplied) add-on(s)") }
        if preferencesApplied > 0 { parts.append("\(preferencesApplied) setting(s)") }
        if libraryItemsApplied > 0 { parts.append("\(libraryItemsApplied) library item(s)") }
        if secretsApplied > 0 { parts.append("\(secretsApplied) secret(s)") }
        return parts.isEmpty ? "Backup applied." : "Restored \(parts.joined(separator: " · "))."
    }
}

extension AppModel {
    /// Builds a `.blueboxbackup` snapshot of this device.
    /// Secrets are NEVER included unless `includeSecrets == true` AND encrypted with a valid passphrase.
    func buildBackupSnapshot(
        includeLibrary: Bool,
        includeSecrets: Bool,
        passphrase: String?
    ) async throws -> BackupSnapshot {
        let exportedProfiles = profileStore.active()

        // Collect synced non-secret preferences (never includes `PreferenceKey.addons` raw custom links,
        // because `AddonSettings` strips custom links to Keychain and we export `addonMetadata` explicitly).
        var exportedPrefs: [String: String] = [:]
        var prefKeys = Self.syncedPreferenceKeys
        for key in prefs.keys(withPrefix: "bluebox.profile.") {
            if Self.syncedProfileKeySuffixes.contains(where: { key.hasSuffix($0) }) {
                prefKeys.insert(key)
            }
        }
        for key in prefKeys.sorted() {
            guard key != PreferenceKey.addons else { continue }
            if let raw = prefs.rawData(for: key), let text = String(data: raw, encoding: .utf8) {
                exportedPrefs[key] = text
            }
        }

        // Add-on metadata: strip custom URLs to origin-only.
        let metadata: [BackupAddonMetadata] = addonSettings.addons.map { addon in
            switch addon.kind {
            case .preset(let preset):
                return BackupAddonMetadata(
                    id: addon.id,
                    kind: .preset,
                    origin: preset.rawValue,
                    name: addon.name,
                    isEnabled: addon.isEnabled,
                    version: addon.version,
                    summary: addon.summary,
                    types: addon.types,
                    catalogsOnly: addon.catalogsOnly,
                    profiles: addon.profiles
                )
            case .custom(let base):
                return BackupAddonMetadata(
                    id: addon.id,
                    kind: .custom,
                    origin: BackupSnapshot.originOnly(base),
                    name: addon.name,
                    isEnabled: addon.isEnabled,
                    version: addon.version,
                    summary: addon.summary,
                    types: addon.types,
                    catalogsOnly: addon.catalogsOnly,
                    profiles: addon.profiles
                )
            }
        }

        // Home catalog layouts per profile (enabled add-on catalog IDs).
        var layouts: [String: [String]] = [:]
        let enabledCatalogs = addonSettings.addons.flatMap { addon in
            (addon.catalogs ?? []).filter(\.isShown).map { "\(addon.id):\($0.id)" }
        }
        if !enabledCatalogs.isEmpty {
            layouts[currentProfileID] = enabledCatalogs
        }

        // Non-secret sources (local folder bookmarks and credentials are stripped).
        let sources = sourceConfigurations
            .filter { $0.kind != .localFolder }
            .map(BackupSnapshot.sanitizingSource)

        // Optional local library.
        var library: BackupLibrary?
        if includeLibrary {
            let watchlist = (try? await store.watchlistEntries()) ?? []
            let progress = (try? await store.recent(limit: 100_000)) ?? []
            let lists = (try? await store.lists()) ?? []
            let entriesMap = (try? await store.entriesByList()) ?? [:]
            let entries = entriesMap.values.flatMap { $0 }
            library = BackupLibrary(
                watchlist: watchlist,
                progress: progress,
                lists: lists,
                listEntries: entries
            )
        }

        // Optional passphrase-encrypted secrets.
        var encryptedBox: EncryptedSecretsBox?
        if includeSecrets {
            guard let passphrase else {
                throw BackupCryptoError.passphraseTooShort(minimum: BackupCrypto.minimumPassphraseLength)
            }
            let payload = collectBackupSecrets()
            if !payload.isEmpty {
                encryptedBox = try BackupCrypto.encrypt(payload, passphrase: passphrase)
            }
        }

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return BackupSnapshot(
            schemaVersion: BackupSnapshot.currentSchemaVersion,
            exportedAt: Date(),
            appVersion: appVersion,
            profiles: exportedProfiles,
            homeLayouts: layouts,
            preferences: exportedPrefs,
            nonSecretSources: sources,
            addonMetadata: metadata,
            library: library,
            encryptedSecrets: encryptedBox
        )
    }

    private func collectBackupSecrets() -> BackupSecretsPayload {
        var apiKeys: [String: String] = [:]
        for account in Self.syncedSecretAccounts {
            if let value = (try? secrets.read(account)).flatMap({ $0 }), !value.isEmpty {
                apiKeys[account] = value
            }
        }
        var addonLinks: [String: String] = [:]
        for addon in addonSettings.addons {
            guard case .custom = addon.kind else { continue }
            if let link = addonSettings.customLinks[addon.id].flatMap({ $0.isEmpty ? nil : $0 })
                ?? (try? secrets.read(SecretAccount.addonLink(addon.id))).flatMap({ $0 }),
               !link.isEmpty {
                addonLinks[addon.id] = link
            }
        }
        var sourceSecrets: [String: String] = [:]
        for config in sourceConfigurations where [.jellyfin, .emby, .plex, .webdav].contains(config.kind) {
            if let secret = (try? secrets.read(SecretAccount.source(config.id.rawValue))).flatMap({ $0 }), !secret.isEmpty {
                sourceSecrets[config.id.rawValue] = secret
            }
        }
        return BackupSecretsPayload(
            apiKeys: apiKeys,
            addonLinks: addonLinks,
            sourceSecrets: sourceSecrets,
            connectLink: account.connectLink?.absoluteString
        )
    }

    /// Restores a `.blueboxbackup` snapshot onto this device using `mode` (`.merge` or `.replace`).
    func restoreBackupSnapshot(
        _ snapshot: BackupSnapshot,
        mode: BackupRestoreMode,
        decryptedSecrets: BackupSecretsPayload?
    ) async -> BackupRestoreReport {
        var profilesApplied = 0
        var preferencesApplied = 0
        var addonsApplied = 0
        var libraryItemsApplied = 0
        var secretsApplied = 0

        // 1. Profiles
        if !snapshot.profiles.isEmpty {
            if mode == .replace {
                profileStore.resetToDefault()
            }
            profilesApplied = profileStore.applyRemote(snapshot.profiles)
            reloadProfiles()
        }

        // 2. Non-secret preferences
        for (key, value) in snapshot.preferences {
            // Never let a backup enable local plugins or replace device-only settings.
            let profileSetting = key.hasPrefix("bluebox.profile.") && Self.syncedProfileKeySuffixes.contains { key.hasSuffix($0) }
            guard key != PreferenceKey.addons, Self.syncedPreferenceKeys.contains(key) || profileSetting else { continue }
            prefs.setRawData(Data(value.utf8), for: key)
            preferencesApplied += 1
        }
        if preferencesApplied > 0 {
            settings.reloadFromPreferences()
            features.reloadFromPreferences()
            featureSwitches.reloadFromPreferences()
            if let speed = prefs.value(Float.self, for: PreferenceKey.playbackSpeed) {
                defaultSpeed = speed
            }
        }

        // 3. Add-on metadata (and decrypted custom links if unlocked)
        if !snapshot.addonMetadata.isEmpty {
            var updatedAddons = addonSettings
            let incoming: [InstalledAddon] = snapshot.addonMetadata.compactMap { meta in
                switch meta.kind {
                case .preset:
                    guard let preset = AddonPreset(rawValue: meta.origin) else { return nil }
                    var item = InstalledAddon.preset(preset, enabled: meta.isEnabled)
                    item.profiles = meta.profiles
                    return item
                case .custom:
                    var item = InstalledAddon(
                        id: meta.id,
                        kind: .custom(base: BackupSnapshot.originOnly(meta.origin)),
                        name: meta.name,
                        isEnabled: meta.isEnabled,
                        version: meta.version,
                        summary: meta.summary,
                        types: meta.types,
                        catalogsOnly: meta.catalogsOnly
                    )
                    item.profiles = meta.profiles
                    return item
                }
            }
            if mode == .replace {
                updatedAddons.addons = incoming
            } else {
                var existingByID = Dictionary(uniqueKeysWithValues: updatedAddons.addons.map { ($0.id, $0) })
                for item in incoming {
                    if existingByID[item.id] == nil {
                        updatedAddons.addons.append(item)
                        existingByID[item.id] = item
                    }
                }
            }
            if let links = decryptedSecrets?.addonLinks {
                for (addonID, link) in links where !link.isEmpty {
                    try? secrets.write(link, for: SecretAccount.addonLink(addonID))
                    updatedAddons.customLinks[addonID] = link
                    secretsApplied += 1
                }
            }
            setAddonSettings(updatedAddons)
            addonsApplied = incoming.count
        }

        // 4. Decrypted API keys & server credentials
        if let decryptedSecrets {
            for (account, value) in decryptedSecrets.apiKeys where !value.isEmpty {
                try? secrets.write(value, for: account)
                if account == SecretAccount.debrid {
                    setDebridKey(value)
                }
                secretsApplied += 1
            }
            for config in snapshot.nonSecretSources {
                if let secret = decryptedSecrets.sourceSecrets[config.id.rawValue], !secret.isEmpty, !hasServer(config) {
                    if (try? await addSentServer(KeyBundle.SentServer(config: config, secret: secret))) != nil {
                        secretsApplied += 1
                    }
                }
            }
            if let linkString = decryptedSecrets.connectLink,
               let url = URL(string: linkString),
               ConnectLink.matches(url) {
                handleOpenURL(url)
                secretsApplied += 1
            }
        }

        // 5. Optional local library
        if let library = snapshot.library {
            if mode == .replace {
                try? await store.eraseLibrary()
            }
            if !library.watchlist.isEmpty {
                libraryItemsApplied += (try? await store.applyRemoteWatchlist(library.watchlist)) ?? 0
            }
            if !library.progress.isEmpty {
                libraryItemsApplied += (try? await store.applyRemote(library.progress)) ?? 0
            }
            if !library.lists.isEmpty {
                libraryItemsApplied += (try? await store.applyRemoteLists(library.lists)) ?? 0
            }
            if !library.listEntries.isEmpty {
                libraryItemsApplied += (try? await store.applyRemoteListEntries(library.listEntries)) ?? 0
            }
            libraryRevision += 1
        }

        return BackupRestoreReport(
            profilesApplied: profilesApplied,
            preferencesApplied: preferencesApplied,
            addonsApplied: addonsApplied,
            libraryItemsApplied: libraryItemsApplied,
            secretsApplied: secretsApplied
        )
    }
}
