import DesignSystem
import Domain
import SwiftUI

// Send to Apple TV's two screens (KeyHandoff.swift has the pairing).

#if os(tvOS)
/// Apple TV, at the top of Account & Sync: waits for an iPhone while it's on
/// screen, shows the number to compare, then what arrived, to use or turn down.
struct KeyHandoffReceiveCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var receiver = KeyHandoffReceiver()
    @State private var using = false
    /// Keys that arrived but didn't work here (each is checked as if typed).
    @State private var failed: [String] = []
    @State private var used = false
    /// Arrived keys take focus, so Select uses them.
    @FocusState private var useFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            AccountSectionHeader(title: "Get Your Keys from iPhone")
                .accountRow("Get Your Keys from iPhone")
            switch receiver.phase {
            case .starting, .waiting:
                Text("On your iPhone, open Bluebox and choose Settings › Account & Sync › Send to Apple TV. Your keys, your account's server, media servers and add-ons come over, with nothing to type here.")
                    .foregroundStyle(Palette.textSecondary)
                if let address = receiver.listenAddress {
                    HStack(spacing: Spacing.s) {
                        Text("Not showing up? Enter this address on your iPhone:")
                            .font(.footnote).foregroundStyle(Palette.textSecondary)
                        Text(verbatim: address)
                            .font(.footnote.monospaced().weight(.semibold))
                            .foregroundStyle(Palette.textPrimary)
                    }
                }
                if used {
                    Text(failed.isEmpty ? "Your keys are in." : "Some keys didn't work here. Check them on your iPhone and send them again.")
                        .foregroundStyle(failed.isEmpty ? Palette.textPrimary : Palette.textSecondary)
                    if !failed.isEmpty { AccountErrorText(text: failed.joined(separator: ", ")) }
                }
                Text("No iPhone? Type each key on its own page in Settings with the remote: Torrents & Debrid, Catalog & Ratings and Subtitles.")
                    .font(.footnote).foregroundStyle(Palette.textTertiary)
            case .comparing(let code, _):
                Text("Check that your iPhone shows this number, then choose It Matches there.")
                    .foregroundStyle(Palette.textSecondary)
                Text(code)
                    .font(.system(size: 76, weight: .bold, design: .rounded).monospacedDigit())
                    .accessibilityIdentifier("keyHandoffCode")
                Button("Cancel") { receiver.reset() }
                    .buttonStyle(SecondaryButtonStyle())
            case .received(let bundle, _):
                Text("Your iPhone sent:").foregroundStyle(Palette.textSecondary)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    ForEach(bundle.names, id: \.self) { name in
                        Label(name, systemImage: "checkmark").foregroundStyle(Palette.textPrimary)
                    }
                }
                HStack(spacing: Spacing.l) {
                    Button { Task { await use(bundle) } } label: {
                        HStack(spacing: Spacing.s) {
                            if using { ProgressView().controlSize(.small) }
                            Text(using ? "Applying Keys…" : "Use These Keys")
                        }
                        .padding(.horizontal, Spacing.xl)
                    }
                    .buttonStyle(AccountPrimaryButtonStyle())
                    .disabled(using)
                    .fixedSize()
                    .focused($useFocused)
                    Button("Not Now") { receiver.reset() }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(using)
                }
            case .receivedSnapshot(let snapshot, _):
                Text("Your iPhone sent:").foregroundStyle(Palette.textSecondary)
                Text(verbatim: snapshot.diffSummary.headline).foregroundStyle(Palette.textPrimary)
                HStack(spacing: Spacing.l) {
                    Button { Task { await restore(snapshot, mode: .merge) } } label: {
                        Text("Merge Backup").padding(.horizontal, Spacing.xl)
                    }
                    .buttonStyle(AccountPrimaryButtonStyle())
                    .disabled(using)
                    .fixedSize()
                    .focused($useFocused)
                    Button("Replace with Backup") { Task { await restore(snapshot, mode: .replace) } }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(using)
                    Button("Not Now") { receiver.reset() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            case .failed(let message):
                AccountErrorText(text: message)
                Button("Try Again") { receiver.reset() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(.vertical, Spacing.l)
        .animation(Motion.standard(reduceMotion), value: receiver.phase)
        // Advertised only while this card is on screen.
        .onAppear { receiver.start(name: KeyHandoffReceiver.deviceName) }
        .onDisappear { receiver.stop() }
        .onChange(of: receiver.phase) { _, phase in
            if case .received = phase { useFocused = true }
            if case .receivedSnapshot = phase { useFocused = true }
        }
    }

    private func restore(_ snapshot: BackupSnapshot, mode: BackupRestoreMode) async {
        using = true
        _ = await app.restoreBackupSnapshot(snapshot, mode: mode, decryptedSecrets: nil)
        using = false
        used = true
        failed = []
        receiver.reset()
    }

    private func use(_ bundle: KeyBundle) async {
        using = true
        failed = await app.useKeyBundle(bundle)
        using = false
        used = true
        receiver.reset()
    }
}
#endif

#if os(iOS)
/// iPhone and iPad, on Account & Sync: opens Send to Apple TV.
struct SendToAppleTVRow: View {
    @State private var open = false

    var body: some View {
        AccountActionRow(title: "Send to Apple TV",
                         detail: "Sends your keys and your server to Bluebox on an Apple TV on this network, so nobody types them with a remote.") {
            open = true
        }
        .accountRow("Send to Apple TV")
        .sheet(isPresented: $open) { SendToAppleTVSheet() }
    }
}

/// The Apple TVs waiting for keys; then the number to compare; then sent.
struct SendToAppleTVSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sender = KeyHandoffSender()
    @State private var bundle = KeyBundle()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    content(bundle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.xl)
            }
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Send to Apple TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.brand)
        .animation(Motion.standard(reduceMotion), value: sender.phase)
        .animation(Motion.standard(reduceMotion), value: sender.tvs)
        .onAppear {
            bundle = app.keyBundleToSend()
            if !bundle.isEmpty { sender.startBrowsing() }
        }
        .onDisappear { sender.stop() }
    }

    @ViewBuilder private func content(_ bundle: KeyBundle) -> some View {
        switch sender.phase {
        case .browsing:
            if bundle.isEmpty {
                Text("There's nothing to send yet. Add your debrid service, keys or server in Settings first.")
                    .foregroundStyle(Palette.textSecondary)
            } else {
                Text("On the Apple TV, open Bluebox and go to Settings › Account & Sync. It shows up here.")
                    .foregroundStyle(Palette.textSecondary)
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
                            .accessibilityIdentifier("keyHandoffTV")
                            Hairline()
                        }
                    }
                }
                KeyHandoffManualAddressSection(sender: sender)
                sentList(bundle)
            }
        case .connecting:
            HStack(spacing: Spacing.m) {
                ProgressView()
                Text("Connecting…").foregroundStyle(Palette.textSecondary)
            }
        case .comparing(let code, _):
            Text("Does the Apple TV show this number?").font(.headline)
            Text(code)
                .font(.system(size: 52, weight: .bold, design: .rounded).monospacedDigit())
                .accessibilityIdentifier("keyHandoffCode")
            Text("If it doesn't, someone else may be answering. Don't send.")
                .font(.footnote).foregroundStyle(Palette.textSecondary)
            Button { Task { await sender.send(bundle) } } label: {
                Text("It Matches, Send")
            }
            .buttonStyle(AccountPrimaryButtonStyle())
            Button("It Doesn't Match") { sender.cancel() }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true))
        case .sending:
            HStack(spacing: Spacing.m) {
                ProgressView()
                Text("Sending…").foregroundStyle(Palette.textSecondary)
            }
        case .sent:
            Label("Sent", systemImage: "checkmark.circle.fill").font(.title3.weight(.bold)).foregroundStyle(Palette.brandBright)
            Text("Choose Use These Keys on the Apple TV.").foregroundStyle(Palette.textSecondary)
            Button("Done") { dismiss() }
                .buttonStyle(AccountPrimaryButtonStyle())
        case .failed(let message):
            AccountErrorText(text: message)
            Button("Try Again") { sender.cancel() }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true))
        }
    }

    /// What goes over, so you know before choosing a TV.
    private func sentList(_ bundle: KeyBundle) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Sends").font(.footnote.weight(.semibold)).textCase(.uppercase).foregroundStyle(Palette.textSecondary)
            ForEach(bundle.names, id: \.self) { name in
                Label(name, systemImage: "checkmark").foregroundStyle(Palette.textPrimary)
            }
        }
        .padding(.top, Spacing.m)
    }
}

/// Direct IP:port fallback when Bonjour discovery is unavailable (e.g. LiveContainer or routers blocking mDNS).
struct KeyHandoffManualAddressSection: View {
    let sender: KeyHandoffSender
    @State private var address = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Apple TV not showing up?")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.textSecondary)
            Text("Enter the address shown on your Apple TV's Account & Sync screen.")
                .font(.footnote)
                .foregroundStyle(Palette.textTertiary)
            FloatingField("Apple TV Address (IP:port)", text: $address, error: error,
                          contentType: .url, submitLabel: .go) { connect() }
                .onChange(of: address) { _, _ in if error != nil { error = nil } }
            Button("Connect by Address") { connect() }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true))
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.top, Spacing.s)
    }

    private func connect() {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard KeyHandoffSender.parseAddress(trimmed) != nil else {
            error = KeyHandoffError.invalidAddress.localizedDescription
            return
        }
        error = nil
        Task { await sender.pair(address: trimmed) }
    }
}
#endif
