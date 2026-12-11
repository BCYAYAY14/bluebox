#if os(tvOS)
import DesignSystem
import Playback
import SwiftUI

/// One of the Apple TV player's tabs: each opens the card the bar's button
/// opens on the Mac and iPad, so every file gets the same player whichever
/// engine plays it (the Apple TV player question: one look for all).
enum TVPlayerTab: String, CaseIterable, Identifiable {
    case tracks, episodes, chapters, speed, tools
    var id: String { rawValue }

    var panel: PlayerPanelKind {
        switch self {
        case .tracks: .tracks
        case .episodes: .episodes
        case .chapters: .chapters
        case .speed: .speed
        case .tools: .tools
        }
    }

    var title: String {
        switch self {
        case .tracks: "Audio & Subtitles"
        case .episodes: "Episodes"
        case .chapters: "Chapters"
        case .speed: "Playback Speed"
        case .tools: "Tools"
        }
    }

    var symbol: String {
        switch self {
        case .tracks: "captions.bubble"
        case .episodes: "rectangle.stack"
        case .chapters: "list.bullet"
        case .speed: "gauge.with.dots.needle.50percent"
        case .tools: "slider.horizontal.3"
        }
    }
}

/// The Apple TV player's bar, as the TV's own player has it: the title, a
/// progress line with the time gone and the time left, and, after a swipe
/// down, the tabs. The remote does the rest (PlayerView's tvOS commands).
struct TVPlayerBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: PlayerSession
    let tabs: [TVPlayerTab]
    let showsTabs: Bool
    let openPanel: PlayerPanelKind?
    var focusedTab: FocusState<TVPlayerTab?>.Binding
    @Binding var anchors: [PlayerPanelKind: CGRect]
    let choose: (TVPlayerTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            if showsTabs {
                HStack(spacing: Spacing.m) {
                    ForEach(tabs) { tab in
                        Button { choose(tab) } label: {
                            Label(LocalizedStringKey(tab.title), systemImage: tab.symbol)
                                .font(.callout.weight(.semibold))
                                .padding(.horizontal, Spacing.xl).padding(.vertical, Spacing.m)
                                .background(.white.opacity(openPanel == tab.panel ? 0.3 : 0.1), in: Capsule())
                        }
                        .buttonStyle(PressableStyle())
                        .focused(focusedTab, equals: tab)
                        .panelAnchor(tab.panel, in: $anchors)
                    }
                }
                .focusSection()
                .transition(Motion.slide(from: .bottom, reduceMotion))
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(session.item?.title ?? "").font(.title3.weight(.bold)).lineLimit(1)
                if let sub = session.item?.subtitle {
                    Text(sub).font(.callout).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            PlayheadReader(session: session) { position in
                TVProgressLine(position: position, duration: session.slowSnapshot.duration,
                               buffered: session.bufferedUntil)
            }
            if !showsTabs {
                Label("Swipe down for Audio & Subtitles and more", systemImage: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.textTertiary)
            }
        }
        .padding(.horizontal, 80)
        .padding(.bottom, 56)
    }
}

/// The line under the title: played in the theme colour, loaded in grey,
/// with the time gone on the left and the time left on the right.
private struct TVProgressLine: View {
    let position: TimeInterval
    let duration: TimeInterval?
    let buffered: TimeInterval

    var body: some View {
        let timeline = PlaybackTimeline(position: position, duration: duration)
        VStack(spacing: Spacing.s) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    // Unknown length: no fill (never a full bar at 0:00).
                    if timeline.isKnown {
                        Capsule().fill(.white.opacity(0.35)).frame(width: geo.size.width * timeline.fraction(at: buffered))
                        Capsule().fill(Palette.brand).frame(width: geo.size.width * timeline.fraction)
                    }
                }
            }
            .frame(height: 10)
            HStack {
                Text(Formatters.duration(timeline.position))
                Spacer(minLength: 0)
                Text(timeline.remaining(at: timeline.position).map { "−" + Formatters.duration($0) } ?? "--:--")
            }
            .font(.callout.weight(.semibold)).monospacedDigit()
            .foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Formatters.duration(timeline.position))
    }
}
#endif
