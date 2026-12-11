import DesignSystem
import Domain
import Downloads
import SwiftUI

/// One line for a show's download rules: "Keeping next 2 · 1080p · Wi‑Fi ·
/// delete after watching". Pure, so it's tested directly.
enum DownloadRuleSummary {
    static func text(_ rule: DownloadRule, window: DownloadWindow, newEpisodes: Bool) -> String {
        guard rule.smartDownloads else {
            return newEpisodes ? "Smart Downloads off · new episodes download" : "Smart Downloads off · keeps what you download"
        }
        var parts = ["Keeping next \(rule.keepNext)"]
        if rule.quality != .best { parts.append(rule.quality.title) }
        if let max = rule.maxEpisodeBytes { parts.append("up to \(SettingsSizes.label(max)) an episode") }
        switch window {
        case .anyTime: parts.append("Wi‑Fi")
        case .overnight: parts.append("Wi‑Fi overnight")
        case .whileCharging: parts.append("Wi‑Fi while charging")
        }
        if let lang = rule.audioLanguage { parts.append(SettingsLanguages.name(lang) + " audio") }
        parts.append(rule.deleteAfterWatching ? "delete after watching" : "keep after watching")
        if newEpisodes { parts.append("new episodes") }
        return parts.joined(separator: " · ")
    }

    /// The card's tags: "Next 2", "1080p", "Wi‑Fi", "Deletes watched".
    static func tags(_ rule: DownloadRule, window: DownloadWindow, newEpisodes: Bool) -> [String] {
        guard rule.smartDownloads else {
            return ["Smart Downloads off"] + (newEpisodes ? ["New episodes"] : [])
        }
        var tags = ["Next \(rule.keepNext)"]
        if rule.quality != .best { tags.append(rule.quality.title) }
        if let max = rule.maxEpisodeBytes { tags.append("Up to \(SettingsSizes.label(max))") }
        switch window {
        case .anyTime: tags.append("Wi‑Fi")
        case .overnight: tags.append("Wi‑Fi overnight")
        case .whileCharging: tags.append("Wi‑Fi while charging")
        }
        if let lang = rule.audioLanguage { tags.append(SettingsLanguages.name(lang) + " audio") }
        tags.append(rule.deleteAfterWatching ? "Deletes watched" : "Keeps watched")
        if newEpisodes { tags.append("New episodes") }
        return tags
    }

    /// The same line for showing: each part's words held together with
    /// no-break spaces, so it wraps only between parts, never inside
    /// "delete after watching".
    static func unbroken(_ text: String) -> String {
        text.components(separatedBy: " · ").map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
            .joined(separator: " · ")
    }
}

/// Byte sizes in Settings' pickers: "3 GB".
enum SettingsSizes {
    static func label(_ bytes: Int64) -> String { "\(bytes / 1_000_000_000) GB" }
}

/// A show's "Download Rules" card: whose rules they are ("Same as Settings"
/// or "Its own rules") and the rules as small tags, with Edit. On the title
/// page beside the season bar, and on the show's Downloads page.
struct ShowDownloadRulesCard: View {
    @Environment(AppModel.self) private var app
    let series: MediaKey
    let showName: String
    @State private var editing = false

    var body: some View {
        let settings = app.downloadSettings
        let rule = settings.rule(for: series)
        let custom = rule.isCustom || app.newEpisodeSettings.autoDownloadShows[series.rawValue] != nil
        let newEpisodes = app.autoDownloadsNewEpisodes(series)
        let summary = DownloadRuleSummary.text(rule, window: settings.window, newEpisodes: newEpisodes)
        Button { editing = true } label: {
            HStack(spacing: Spacing.m) {
                Image(systemName: "arrow.down.circle")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(rule.smartDownloads ? Palette.textPrimary : Palette.textTertiary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("Download Rules").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                        Text(custom ? "Its own rules" : "Same as Settings").font(.caption).foregroundStyle(Palette.textTertiary)
                    }
                    FlowLayout(spacing: 4) {
                        ForEach(DownloadRuleSummary.tags(rule, window: settings.window, newEpisodes: newEpisodes), id: \.self) { tag in
                            Text(ui: tag)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Palette.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous))
                        }
                    }
                }
                Spacer(minLength: Spacing.s)
                Text("Edit").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.brandBright)
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s + 2)
            .frame(minHeight: 52)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Download rules, \(custom ? "its own rules" : "same as Settings"), \(summary)")
        .accessibilityHint("Edits this show's download rules")
        .accessibilityIdentifier("showDownloadRules")
        .sheet(isPresented: $editing) {
            ShowDownloadRulesSheet(series: series, showName: showName).environment(app)
        }
    }
}

/// Editing one show's rules: Smart Downloads (with keep next, quality, audio
/// language and delete after watching under it) and download new episodes.
/// They start as Settings' rules; changing any of them gives the show its
/// own, and Reset to Settings goes back.
struct ShowDownloadRulesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let series: MediaKey
    let showName: String

    private var settings: DownloadSettings { app.downloadSettings }
    private var raw: String { series.rawValue }
    private var isCustom: Bool {
        settings.showRules[raw] != nil || app.newEpisodeSettings.autoDownloadShows[raw] != nil
    }

    var body: some View {
        let current = settings.rule(for: series)
        NavigationStack {
            SettingsForm(title: "Download Rules") {
                // Whose rules these are, first, with Reset beside it: dimmed
                // until the show has its own.
                Section {
                    HStack(spacing: Spacing.s) {
                        Text(verbatim: showName).lineLimit(1)
                        Text(isCustom ? "Its own rules" : "Same as Settings")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous))
                        Spacer(minLength: Spacing.s)
                        Button("Reset") { resetToSettings() }
                            .buttonStyle(.plain)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isCustom ? Palette.brandBright : Palette.textTertiary)
                            .disabled(!isCustom)
                            .accessibilityHint("Follows Settings › Downloads again")
                    }
                }

                Section {
                    Toggle(isOn: rule(\.smartDownloads, current.smartDownloads)) {
                        Self.labelled("Smart Downloads",
                                      note: "Keeps the next unwatched episodes downloaded on Wi‑Fi, so there's always one to watch offline.")
                    }
                    if current.smartDownloads {
                        ChoiceChipsRow(title: "Keep Next", selection: rule(\.keepNext, current.keepNext),
                                       options: DownloadSettings.keepNextChoices.map { ("\($0)", $0) })
                        ChoiceChipsRow(title: "Quality", selection: rule(\.quality, current.quality),
                                       options: DownloadQuality.allCases.map { ($0.title, $0) })
                        SettingsChoiceLink("Audio", selection: audio,
                                           options: [.init("Profile's Language", value: nil)] + SettingsLanguages.options)
                        Toggle(isOn: rule(\.deleteAfterWatching, current.deleteAfterWatching)) {
                            Self.labelled("Delete After Watching",
                                          note: settings.allowsDeleting
                                          ? "Frees the space once you've finished an episode."
                                          : "Nothing is deleted: Settings › Downloads › Smart Downloads Can Delete Watched Downloads is off.")
                        }
                        .disabled(!settings.allowsDeleting)
                    }
                } header: {
                    Text("Keep episodes ready")
                }

                Section {
                    Toggle(isOn: Binding(get: { app.autoDownloadsNewEpisodes(series) }, set: {
                        app.setAutoDownloadNewEpisodes($0, for: series)
                    })) {
                        Self.labelled("Download New Episodes", note: "On Wi‑Fi, as they come out.")
                    }
                } header: {
                    Text("New episodes")
                } footer: {
                    Text("Changing anything here gives this show its own rules. Reset brings back Settings › Downloads.")
                }
            }
            // Smart Downloads' four rows, and Reset once the show has its own
            // rules, ease in and out instead of snapping the form.
            .animation(Motion.standard(reduceMotion), value: current.smartDownloads)
            .animation(Motion.standard(reduceMotion), value: isCustom)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #else
        .presentationDetents([.large])
        .presentationBackground(Palette.background)
        #endif
        .preferredColorScheme(.dark)
    }

    /// One override: shows the rule in force; setting it makes the show Custom.
    private func rule<T>(_ keyPath: WritableKeyPath<ShowDownloadRule, T?>, _ current: T) -> Binding<T> {
        Binding {
            settings.showRules[raw]?[keyPath: keyPath] ?? current
        } set: { value in
            var own = settings.showRules[raw] ?? snapshot()
            own[keyPath: keyPath] = value
            app.setShowDownloadRule(own, for: series)
        }
    }

    private var audio: Binding<String?> {
        Binding {
            settings.rule(for: series).audioLanguage
        } set: { value in
            var own = settings.showRules[raw] ?? snapshot()
            own.audioLanguage = value
            app.setShowDownloadRule(own, for: series)
        }
    }

    /// The rule in force now, as the show's own: Custom starts from it.
    private func snapshot() -> ShowDownloadRule {
        let r = settings.rule(for: series)
        return ShowDownloadRule(smartDownloads: r.smartDownloads, keepNext: r.keepNext, quality: r.quality,
                                audioLanguage: settings.audioLanguage == r.audioLanguage ? nil : r.audioLanguage,
                                deleteAfterWatching: settings.allowsDeleting ? r.deleteAfterWatching : settings.deleteWatchedEpisodes)
    }

    /// A switch's name with what it does under it, in the row itself.
    private static func labelled(_ title: LocalizedStringKey, note: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(note).font(.footnote).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func resetToSettings() {
        app.setShowDownloadRule(nil, for: series)
        app.setAutoDownloadNewEpisodes(nil, for: series)
    }
}

/// A short choice as chips in its row, one tap each: beside its name when
/// they fit, wrapped under it when they don't (Quality on a narrow iPhone).
private struct ChoiceChipsRow<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [(String, Value)]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.m) {
                Text(title)
                Spacer(minLength: Spacing.s)
                HStack(spacing: 6) { chips }.fixedSize()
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(title)
                FlowLayout(spacing: 6) { chips }
            }
        }
        .accessibilityElement(children: .contain)
        .animation(Motion.snappy(reduceMotion), value: selection)
    }

    private var chips: some View {
        ForEach(options.indices, id: \.self) { i in
            CategoryChip(options[i].0, selected: options[i].1 == selection) { selection = options[i].1 }
        }
    }
}
