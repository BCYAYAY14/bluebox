import Addons
import DesignSystem
import Foundation
import SwiftUI

extension AppModel {
    /// This permission belongs to one profile on this device. A new installation
    /// or a change of origin must never inherit approval.
    static func subtitleConsentKey(_ profile: String) -> String { "bluebox.profile.\(profile).localSubtitleAddons" }
    private var subtitleConsentKey: String { Self.subtitleConsentKey(currentProfileID) }

    var subtitleAddons: [InstalledAddon] {
        guard addonSettings.isEnabled else { return [] }
        return addonSettings.addons.filter {
            $0.isEnabled && $0.isUsed(by: addonProfileScope) && $0.preset == nil && !addonSettings.needsLink($0)
        }
    }

    func allowsSubtitleRequests(_ addon: InstalledAddon) -> Bool {
        _ = subtitleAddonRevision
        guard let link = addonSettings.customLinks[addon.id], addon.subtitleTypes?.isEmpty == false else { return false }
        return prefs.value([String: String].self, for: subtitleConsentKey)?[addon.id] == AddonURL.origin(link)
    }

    func allowSubtitleRequests(_ allowed: Bool, for addon: InstalledAddon) {
        guard let link = addonSettings.customLinks[addon.id] else { return }
        var permissions = prefs.value([String: String].self, for: subtitleConsentKey) ?? [:]
        permissions[addon.id] = allowed ? AddonURL.origin(link) : nil
        prefs.set(permissions, for: subtitleConsentKey)
        subtitleAddonRevision += 1
    }

    /// Installed before subtitle resources were recognised. Look at the
    /// manifest without sending the identity of any movie or episode.
    func checkSubtitleResources(_ addon: InstalledAddon) async throws {
        guard let link = addonSettings.customLinks[addon.id], let base = URL(string: link) else { return }
        let manifest = try await addonCatalogClient.manifest(base: base)
        var settings = addonSettings
        guard settings.customLinks[addon.id] == link,
              let i = settings.addons.firstIndex(where: { $0.id == addon.id }) else { return }
        settings.addons[i].subtitleTypes = manifest.subtitleTypes
        saveAddonSettings(settings, reloading: false)
    }
}

struct SubtitleAddonsSection: View {
    @Environment(AppModel.self) private var app
    @State private var checking: String?
    @State private var failed: String?

    var body: some View {
        Section {
            if app.subtitleAddons.isEmpty {
                Text("No active custom add-ons for this profile.")
                    .foregroundStyle(Palette.textSecondary)
                    .settingsRow("Subtitle Add-ons")
            }
            ForEach(app.subtitleAddons) { addon in
                Group {
                    if addon.subtitleTypes?.isEmpty == false {
                        Toggle(isOn: Binding(get: { app.allowsSubtitleRequests(addon) },
                                             set: { app.allowSubtitleRequests($0, for: addon) })) {
                            label(addon)
                        }
                    } else if addon.subtitleTypes == nil {
                        Button {
                            checking = addon.id
                            Task {
                                defer { checking = nil }
                                do { try await app.checkSubtitleResources(addon) }
                                catch { failed = addon.id }
                            }
                        } label: {
                            HStack {
                                label(addon)
                                Spacer()
                                if checking == addon.id { ProgressView() }
                                else if failed == addon.id { Text("Retry") }
                                else { Text("Check for subtitles") }
                            }
                        }
                        .disabled(checking != nil)
                    } else {
                        LabeledContent { Text("No subtitle support") } label: { label(addon) }
                    }
                }
                .settingsRow("Subtitle Add-ons")
            }
        } header: {
            SettingsScopeHeader("Subtitle Add-ons", scope: .profile(app.currentProfile))
        } footer: {
            Text("When enabled, this add-on receives the title ID and episode number for manual searches, automatic searches and downloads.")
        }
    }

    private func label(_ addon: InstalledAddon) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: addon.name)
            Text(verbatim: addon.hostLabel).font(.caption).foregroundStyle(Palette.textSecondary)
        }
    }
}
