import DesignSystem
import Domain
import Playback
import SwiftUI

/// The episode and profile must still match when the viewer answers.
struct SeriesSubtitleOffer: Identifiable {
    let id = UUID()
    let episode: MediaKey
    let show: String
    let profile: String
    let choice: TrackChoice

    @MainActor init?(session: PlayerSession, app: AppModel) {
        guard let key = session.item?.key, let series = key.seriesKey,
              let pick = session.episodeSubtitlePick?.seriesRule else { return nil }
        episode = key
        show = series.rawValue
        profile = app.currentProfileID
        choice = pick
    }

    @MainActor func apply(_ decision: ShowTrackMemory.SubtitleDecision, session: PlayerSession, app: AppModel) {
        guard episode == session.item?.key, profile == app.currentProfileID, choice == session.episodeSubtitlePick else { return }
        app.updateShowTracks { $0.decide(decision, choice: choice, for: show) }
    }

    var language: String {
        let name = choice.languageCode.map(SettingsLanguages.name) ?? ""
        return choice.details.contains("SDH") ? name + " · SDH" : name
    }
}

struct SeriesSubtitlePrompt: ViewModifier {
    @Environment(AppModel.self) private var app
    let session: PlayerSession
    @State private var offer: SeriesSubtitleOffer?

    func body(content: Content) -> some View {
        content
            .onChange(of: session.episodeSubtitlePick) { _, _ in
                guard let candidate = SeriesSubtitleOffer(session: session, app: app),
                      app.showTrackMemory.entry(for: candidate.show)?.subtitleDecision == nil else {
                    offer = nil
                    return
                }
                offer = candidate
            }
            .alert("Use for This Show?", isPresented: Binding(get: { offer != nil },
                   set: { if !$0 { offer = nil } }), presenting: offer) { candidate in
                Button("Save") { candidate.apply(.saved, session: session, app: app) }
                Button("Just Once", role: .cancel) { candidate.apply(.once, session: session, app: app) }
            } message: { candidate in
                let note = candidate.choice.details.contains("SDH")
                    ? String(localized: "If SDH is unavailable, use standard subtitles in this language.")
                    : String(localized: "Use this language for future episodes on this profile.")
                Text(verbatim: candidate.language + "\n" + note)
            }
    }
}

struct SeriesSubtitleControls: View {
    @Environment(AppModel.self) private var app
    let session: PlayerSession

    var body: some View {
        if let show = session.item?.key.seriesKey?.rawValue, let entry = app.showTrackMemory.entry(for: show),
           entry.subtitleDecision != nil || entry.subtitle != nil {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if let saved = entry.subtitle {
                    HStack {
                        Text("This Show")
                        if saved.isOff { Text("Off") }
                        else if let language = saved.languageCode {
                            Text(verbatim: SettingsLanguages.name(language) + (saved.details.contains("SDH") ? " · SDH" : ""))
                        }
                    }
                    .font(.caption).foregroundStyle(Palette.textSecondary)
                }
                FlowLayout(spacing: 6) {
                    if let pick = SeriesSubtitleOffer(session: session, app: app), pick.choice != entry.subtitle?.seriesRule {
                        Button("Save for This Show") { pick.apply(.saved, session: session, app: app) }
                            .buttonStyle(PlayerQuietButtonStyle())
                    }
                    Button("Reset Show Subtitles") {
                        session.clearEpisodeSubtitlePick()
                        app.updateShowTracks { $0.resetSubtitles(for: show) }
                    }
                    .buttonStyle(PlayerQuietButtonStyle())
                }
            }
        }
    }
}
