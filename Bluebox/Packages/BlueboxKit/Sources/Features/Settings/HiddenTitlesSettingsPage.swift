import DesignSystem
import Domain
import Persistence
import SwiftUI

/// Settings › <profile> › Hidden Titles: what this profile marked "Not
/// Interested", newest first, each with Show Again. The profile is the
/// current one (`AppModel.currentProfile`).
public struct HiddenTitlesSettingsPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public var body: some View {
        let hidden = app.hiddenTitleList()
        SettingsForm(.hiddenTitles) {
            Section {
                if hidden.isEmpty {
                    Text("Nothing hidden. Choose Not Interested on a poster to keep it off Home.")
                        .foregroundStyle(Palette.textSecondary)
                        .settingsRow("No Hidden Titles")
                } else {
                    ForEach(hidden) { item in
                        HiddenTitleRow(item: item) {
                            withAnimation(Motion.standard(reduceMotion)) { app.unhideTitle(item.title.key) }
                        }
                        .settingsRow("Hidden \(item.title.key.rawValue)")
                    }
                }
            } header: {
                Text("Not Interested")
                    .settingsRow("Hidden Titles")
            } footer: {
                Text("Hidden titles stay out of Home's rows. They still appear in Search and My List.")
            }
        }
        .accessibilityIdentifier("hiddenTitlesPage")
    }
}

private struct HiddenTitleRow: View {
    @Environment(AppModel.self) private var app
    let item: HiddenTitle
    let unhide: () -> Void

    var body: some View {
        HStack(spacing: Spacing.m) {
            ArtworkView(url: app.imageURL(item.title.poster, width: 32), fallbackTitle: item.title.name, kind: .poster,
                        pixelWidth: 64, showsFallbackTitle: false)
                .frame(width: 32, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title.name).lineLimit(1)
                Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: Spacing.s)
            Button("Show Again", action: unhide)
                .buttonStyle(TextActionStyle())
                .accessibilityLabel("Show \(item.title.name) Again")
        }
    }

    /// "2021 · Film · Hidden yesterday", as whole phrases so each translates as one.
    private var detail: String {
        let when = item.hiddenAt.formatted(.relative(presentation: .named))
        let film = item.title.kind == .movie
        guard let year = item.title.year else {
            return film ? String(localized: "Film · Hidden \(when)") : String(localized: "Series · Hidden \(when)")
        }
        return film ? String(localized: "\(String(year)) · Film · Hidden \(when)")
            : String(localized: "\(String(year)) · Series · Hidden \(when)")
    }
}
