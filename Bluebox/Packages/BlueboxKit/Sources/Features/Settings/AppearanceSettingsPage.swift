import CoreImage
import DesignSystem
import Domain
import os
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Appearance

/// Settings › Appearance: the theme colour, which recolours the accent
/// everywhere (selection, progress, links), the wordmark, and the app icon.
/// The app's language is here too; audio and subtitle languages are each profile's (Languages).
struct AppearanceSettingsPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var theme = ThemeStore.shared
        SettingsForm(.appearance) {
            ThemePreview(accent: theme.accent)
        } content: {
            Section {
                ThemeSwatches(selection: Binding {
                    theme.accent
                } set: { accent in
                    withAnimation(Motion.standard(reduceMotion)) { theme.accent = accent }
                    ThemeIcon.apply(accent)
                    // The widgets read the colour from the snapshot: write it now.
                    app.scheduleSystemRefresh(after: .zero)
                })
                .padding(.vertical, Spacing.s)
                .settingsRow("Theme Colour")
            } header: {
                Text("Theme Colour")
            } footer: {
                #if os(macOS)
                Text("Colours highlights, progress, the Bluebox logo and the Dock icon. Finder keeps showing the blue icon.")
                #else
                Text("Colours highlights, progress, the Bluebox logo and the app icon on your Home Screen.")
                #endif
            }
            // Poster rating badges (Off / Native Badges / RPDB).
            PosterBadgesSection()
            // The app's own language is the device's; audio and subtitle languages are each profile's.
            AppLanguageSection()
        }
    }
}

/// The app icon and wordmark in the chosen colour, with a few of the
/// controls the accent appears on.
private struct ThemePreview: View {
    let accent: ThemeAccent

    var body: some View {
        HStack(spacing: Spacing.xl) {
            Image("ThemeIcon-\(accent.rawValue.capitalized)", bundle: .main)
                .resizable()
                .interpolation(.high)
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.edge))
                .shadow(color: accent.brand.opacity(0.35), radius: 14, y: 4)
                .id(accent)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.m) {
                BlueboxWordmark(size: 26)
                HStack(spacing: Spacing.s) {
                    Capsule().fill(Palette.elevated).frame(width: 120, height: 4)
                        .overlay(alignment: .leading) { Capsule().fill(Palette.brand).frame(width: 78, height: 4) }
                    Text("New").font(.caption2.weight(.heavy)).textCase(.uppercase)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Palette.brand, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.brandBright)
                }
                .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.l)
        .background(
            RadialGradient(colors: [accent.deep.opacity(0.28), .clear], center: .topLeading, startRadius: 0, endRadius: 320),
            in: RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(Palette.edge))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview in \(accent.title)")
    }
}

/// The colours as round swatches, the chosen one ringed and ticked.
private struct ThemeSwatches: View {
    @Binding var selection: ThemeAccent

    /// A swatch's column and dot. The TV's caption text is about twice the
    /// size, and "Graphite" was cut off in a 64-point column.
    #if os(tvOS)
    static let column: CGFloat = 120, dot: CGFloat = 56
    #else
    static let column: CGFloat = 64, dot: CGFloat = 34
    #endif

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.column), spacing: Spacing.s)], alignment: .leading, spacing: Spacing.m) {
            ForEach(ThemeAccent.allCases) { accent in
                Swatch(accent: accent, selected: accent == selection) { selection = accent }
            }
        }
    }

    private struct Swatch: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let accent: ThemeAccent
        let selected: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(LinearGradient(colors: [accent.bright, accent.deep], startPoint: .top, endPoint: .bottom))
                            .frame(width: ThemeSwatches.dot, height: ThemeSwatches.dot)
                        Image(systemName: "checkmark")
                            .font(.system(size: ThemeSwatches.dot * 0.38, weight: .heavy))
                            .foregroundStyle(.white)
                            .scaleEffect(selected ? 1 : 0.4)
                            .opacity(selected ? 1 : 0)
                    }
                    .padding(4)
                    .overlay(Circle().strokeBorder(selected ? accent.bright : hovering ? Palette.separator : .clear, lineWidth: 2))
                    .scaleEffect(hovering && !selected ? 1.06 : 1)
                    Text(ui: accent.title)
                        .font(.caption)
                        .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(minWidth: ThemeSwatches.column, minHeight: ThemeSwatches.column)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .onHover { hovering = $0 }
            .animation(Motion.hover, value: hovering)
            .animation(Motion.snappy(reduceMotion), value: selected)
            .accessibilityLabel(Text(ui: accent.title))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

// MARK: - App icon

/// Puts the app icon in the theme colour. Mac: the Dock icon, redrawn from the
/// blue one at launch and on each change. iPhone and iPad: the alternate
/// icons in the asset catalog (tools/make-theme-icons.swift); iOS says so
/// with its own alert.
@MainActor
public enum ThemeIcon {
    public static func apply(_ accent: ThemeAccent) {
        #if os(macOS)
        // Blue puts the bundle's own icon back by name: handing the Dock nil
        // left the last colour showing on recent macOS.
        guard accent != .blue else { NSApp.applicationIconImage = blueIcon; return }
        // Drawn (or read from the cache) off the main thread; Core Image held
        // up launch. A later pick that lands first wins.
        Task {
            guard let icon = await tintedDockIcon(accent), ThemeStore.shared.accent == accent else { return }
            NSApp.applicationIconImage = icon
        }
        #else
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        // Blue is asked for even when iOS already reports the main icon: after
        // an earlier change failed (the app went to the background mid-alert,
        // or two taps overlapped) that answer can be stale.
        if accent != .blue, app.alternateIconName == accent.alternateIconName { return }
        app.setAlternateIconName(accent.alternateIconName) { error in
            guard let error else { return }
            Logger(subsystem: Log.subsystem, category: "appearance").error("Couldn't change the app icon: \(error.localizedDescription, privacy: .public)")
            // One retry for the main icon a moment later, once a change still in flight has finished.
            if accent.alternateIconName == nil {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    guard ThemeStore.shared.accent == accent, UIApplication.shared.alternateIconName != nil else { return }
                    UIApplication.shared.setAlternateIconName(nil) { _ in }
                }
            }
        }
        #endif
    }

    /// At launch (Mac): the Dock shows the bundle's blue icon until told otherwise.
    public static func applyAtLaunch() {
        #if os(macOS)
        let accent = ThemeStore.shared.accent
        if accent != .blue { apply(accent) }
        #endif
    }

    #if os(macOS)
    /// The blue icon as it is in the app bundle, which a Dock change never
    /// touches, so every colour is drawn from the blue and never from the last tint.
    private static let blueIcon: NSImage? = {
        guard let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String
                ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let icon = Bundle.main.image(forResource: name) ?? NSImage(named: name)
        else { return NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) }
        return icon
    }()

    /// The tinted icon, as a PNG kept in Caches per colour and app build (a
    /// new build may bring a new icon), so most launches only read a file.
    private static func tintedDockIcon(_ accent: ThemeAccent) async -> NSImage? {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let cached = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Bluebox/DockIcons/\(accent.rawValue)-\(build).png")
        if let data = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: cached) }).value,
           let image = NSImage(data: data) {
            image.size = blueIcon?.size ?? image.size
            return image
        }
        guard let icon = blueIcon,
              let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let png = await Task.detached(priority: .userInitiated) { () -> Data? in
            var image = CIImage(cgImage: cg)
                .applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: accent.iconHueRotation * .pi / 180])
            if accent.iconSaturation != 1 {
                image = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: accent.iconSaturation])
            }
            image = image.cropped(to: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let data = CIContext().pngRepresentation(of: image, format: .RGBA8,
                                                     colorSpace: cg.colorSpace ?? CGColorSpaceCreateDeviceRGB(), options: [:])
            if let data {
                try? FileManager.default.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: cached, options: .atomic)
            }
            return data
        }.value
        guard let png, let image = NSImage(data: png) else { return nil }
        image.size = icon.size
        return image
    }
    #endif
}

// MARK: - Poster rating badges

/// Settings › Appearance › Poster Rating Badges: choose between clean posters,
/// native corner score badges, or Rating Poster Database (RPDB) artwork.
private struct PosterBadgesSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rpdbKey = ""
    @State private var rpdbError: String?
    @State private var savingRPDB = false

    var body: some View {
        Section {
            HStack(spacing: Spacing.chipGap) {
                ForEach(PosterBadgeMode.allCases) { mode in
                    CategoryChip(mode.title, selected: app.settings.posterBadgeMode == mode) {
                        withAnimation(Motion.snappy(reduceMotion)) {
                            app.settings.posterBadgeMode = mode
                        }
                    }
                }
            }
            .padding(.vertical, Spacing.xs)
            .settingsRow("Poster Rating Badges")

            if app.settings.posterBadgeMode == .rpdb {
                if app.hasRPDBKey {
                    LabeledContent("RPDB API Key", value: "Connected")
                        .settingsRow("RPDB API Key")
                    Button("Remove Key", role: .destructive) {
                        app.removeRPDBKey()
                        rpdbError = nil
                    }
                } else {
                    SettingsKeyField(label: "RPDB API key", text: $rpdbKey, working: savingRPDB, error: rpdbError) {
                        await saveRPDBKey()
                    }
                    .settingsRow("RPDB API Key")
                    .accessibilityIdentifier("rpdbKeyField")
                }
            }
        } header: {
            Text("Poster Rating Badges")
        } footer: {
            Text(footerText)
        }
    }

    private var footerText: String {
        switch app.settings.posterBadgeMode {
        case .off:
            "Show clean posters without rating overlays."
        case .native:
            "Shows a compact score badge in the corner of each poster using catalog ratings."
        case .rpdb:
            "Loads posters with baked-in ratings from ratingposterdb.com and falls back to standard artwork if unavailable. Your API key stays in your Keychain."
        }
    }

    private func saveRPDBKey() async {
        guard !savingRPDB, !rpdbKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        savingRPDB = true
        defer { savingRPDB = false }
        do {
            try await app.saveRPDBKey(rpdbKey)
            rpdbKey = ""
            rpdbError = nil
        } catch MetadataError.unauthorized {
            rpdbError = "RPDB rejected that key. Check it at ratingposterdb.com."
        } catch {
            rpdbError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

// MARK: - App language

/// The language Bluebox's own words are in. "Same as System" follows the
/// device. A change takes effect when Bluebox next opens: the choice is
/// written to the app's `AppleLanguages`, which Foundation reads at launch.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case german = "de"
    case italian = "it"
    case portuguese = "pt-BR"
    case japanese = "ja"
    case korean = "ko"
    case chinese = "zh-Hans"

    var id: String { rawValue }

    /// Each language in its own words, so it can be found whatever the app is in.
    var title: String {
        switch self {
        case .system: String(localized: "Same as System")
        case .english: "English"
        case .spanish: "Español"
        case .french: "Français"
        case .german: "Deutsch"
        case .italian: "Italiano"
        case .portuguese: "Português (Brasil)"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .chinese: "简体中文"
        }
    }

    static let key = "bluebox.appLanguage"

    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    /// The language the app opened in (what's on screen now).
    static var running: String { Bundle.main.preferredLocalizations.first ?? "en" }

    /// Saves the choice for the next launch.
    static func choose(_ language: AppLanguage) {
        let defaults = UserDefaults.standard
        defaults.set(language.rawValue, forKey: key)
        if language == .system {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([language.rawValue], forKey: "AppleLanguages")
        }
    }

    /// Whether what's on screen already matches the choice.
    static var isApplied: Bool {
        let chosen = current
        if chosen == .system {
            let preferred = Locale.preferredLanguages.first ?? "en"
            return running.lowercased().hasPrefix(preferred.lowercased().prefix(2))
        }
        return running.lowercased().hasPrefix(chosen.rawValue.lowercased().prefix(2))
    }
}

/// Settings › Appearance › App Language. Choosing one asks straight away
/// whether to relaunch (Mac) or says when it takes effect (iPhone, iPad);
/// "Later" leaves the button below for when it suits.
struct AppLanguageSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choice = AppLanguage.current
    @State private var pending = !AppLanguage.isApplied
    @State private var asking = false

    var body: some View {
        Section {
            SettingsPicker("App Language", selection: Binding {
                choice
            } set: { new in
                guard new != choice else { return }
                choice = new
                AppLanguage.choose(new)
                withAnimation(Motion.standard(reduceMotion)) { pending = !AppLanguage.isApplied }
                asking = pending
            }, options: AppLanguage.allCases.map { .init($0.title, value: $0) })
                .settingsRow("App Language")
                .alert(Self.askTitle(choice), isPresented: $asking) {
                    #if os(macOS)
                    Button("Relaunch", action: Self.relaunch)
                    Button("Later", role: .cancel) {}
                    #else
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    Button("OK", role: .cancel) {}
                    #endif
                } message: {
                    #if os(macOS)
                    Text("Downloads and what's playing are saved first.")
                    #else
                    Text("Bluebox switches language the next time it opens. iOS can also set it, under Bluebox › Language.")
                    #endif
                }
            if pending {
                #if os(macOS)
                Button("Relaunch Bluebox Now", action: Self.relaunch)
                #else
                Button("Open Language in iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                #endif
            }
        } header: {
            SettingsScopeHeader("Bluebox", scope: .everyone)
        } footer: {
            if pending {
                #if os(macOS)
                Text("Bluebox switches language when it next opens. Downloads pick up where they left off.")
                #else
                Text("Bluebox switches language the next time it opens. iOS can also set it, under Bluebox › Language.")
                #endif
            } else {
                Text("Menus, buttons and messages. Titles and descriptions come from the catalog, in its language.")
            }
        }
    }

    /// "Relaunch Bluebox in Français?" (Mac), "Français next time Bluebox opens" (iOS).
    private static func askTitle(_ language: AppLanguage) -> String {
        let name = language == .system ? String(localized: "your system's language") : language.title
        #if os(macOS)
        return String(localized: "Relaunch Bluebox in \(name)?")
        #else
        return String(localized: "\(name) next time Bluebox opens")
        #endif
    }

    #if os(macOS)
    /// Opens a new copy once this one has quit (it saves first, see AppDelegate).
    private static func relaunch() {
        let bundle = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundle, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
    #endif
}
