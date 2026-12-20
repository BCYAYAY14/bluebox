import DesignSystem
import Domain
import Playback
import SwiftUI

/// Keep the remote's first press at the configured interval. Only a held
/// direction accelerates. A new press always starts at the smallest step.
enum TVTransport {
    static func step(seconds: Int, repeatIndex: Int) -> TimeInterval {
        let multiplier = repeatIndex < 3 ? 1 : repeatIndex < 7 ? 2 : 4
        return Double(seconds) * Double(multiplier)
    }

    static func finish(position: TimeInterval, duration: TimeInterval?, rate: Float, now: Date) -> Date? {
        guard let left = PlaybackTimeline(position: position, duration: duration).remaining(),
              left > 0, rate.isFinite, rate > 0 else { return nil }
        return now.addingTimeInterval(left / Double(rate))
    }
}

#if os(tvOS)
import UIKit

/// One of the Apple TV player's tabs: each opens the card the bar's button
/// opens on the Mac and iPad, so every file gets the same player whichever
/// engine plays it (the Apple TV player question: one look for all).
enum TVPlayerTab: String, CaseIterable, Identifiable {
    case tracks, timing, releases, episodes, chapters, speed, tools
    var id: String { rawValue }

    var panel: PlayerPanelKind? {
        switch self {
        case .tracks, .timing: .tracks
        case .releases: nil
        case .episodes: .episodes
        case .chapters: .chapters
        case .speed: .speed
        case .tools: .tools
        }
    }

    var title: String {
        switch self {
        case .tracks: "Audio & Subtitles"
        case .timing: "Timing"
        case .releases: "Switch Release"
        case .episodes: "Episodes"
        case .chapters: "Chapters"
        case .speed: "Playback Speed"
        case .tools: "Tools"
        }
    }

    var symbol: String {
        switch self {
        case .tracks: "captions.bubble"
        case .timing: "clock"
        case .releases: "arrow.triangle.2.circlepath"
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
    let panelOpen: Bool
    var focusedTab: FocusState<TVPlayerTab?>.Binding
    let choose: (TVPlayerTab) -> Void

    private var release: String? {
        guard let variant = session.currentResource?.variant else { return nil }
        return ReleaseFacts.streamLabel(variant)
    }

    private func label(_ tab: TVPlayerTab) -> String {
        switch tab {
        case .tracks:
            let subtitle = TrackRows.subtitles(session, preferred: []).first(where: \.selected)?.title
            return subtitle ?? String(localized: "Subtitles Off")
        case .timing: return session.subtitleOffset.isDefault ? String(localized: "Timing") : session.subtitleOffset.label
        case .speed: return PlaybackSpeed.label(session.slowSnapshot.rate)
        case .releases: return String(localized: "Releases")
        default: return String(localized: String.LocalizationValue(tab.title))
        }
    }

    private func button(_ tab: TVPlayerTab) -> some View {
        let active = focusedTab.wrappedValue == tab
        let text = label(tab)
        return Button { choose(tab) } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: tab.symbol)
                Text(verbatim: text).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(active ? Color.black : .white)
            .padding(.horizontal, Spacing.xl)
            .frame(minHeight: 76)
            .background(Color.white.opacity(active ? 1 : 0.17), in: Capsule())
        }
        .buttonStyle(TransportStyle())
        .focusEffectDisabled()
        .focused(focusedTab, equals: tab)
        .animation(Motion.focus(reduceMotion), value: active)
        .accessibilityLabel(Text(ui: tab.title))
        .accessibilityValue(text)
        .accessibilityIdentifier("tvPlayer." + tab.rawValue)
    }

    @ViewBuilder private var status: some View {
        if session.isRecovering {
            Label("Trying the next release…", systemImage: "arrow.triangle.2.circlepath")
        } else {
            switch session.slowSnapshot.status {
            case .paused: Label("Paused", systemImage: "pause.fill")
            case .loading: Label("Opening", systemImage: "hourglass")
            case .buffering: Label("Buffering", systemImage: "hourglass")
            default: EmptyView()
            }
        }
    }

    // A system lift would clip the first pill against the scroll view's leading edge.
    private struct TransportStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            HStack(spacing: Spacing.xl) {
                Text(verbatim: session.item?.title ?? "").font(.title2.bold()).lineLimit(1)
                Spacer(minLength: 0)
                status.font(.callout.weight(.medium)).foregroundStyle(Palette.brandBright)
                    .lineLimit(1).layoutPriority(1)
            }
            HStack(spacing: Spacing.xl) {
                if let sub = session.item?.subtitle { Text(verbatim: sub) }
                if let audio = TrackRows.audio(session).first(where: \.selected)?.title {
                    Label(audio, systemImage: "speaker.wave.2.fill")
                }
                Label(label(.tracks), systemImage: "captions.bubble")
                if let release { Label(release, systemImage: "film") }
                if session.slowSnapshot.rate != 1 { Text(PlaybackSpeed.label(session.slowSnapshot.rate)) }
            }
            .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.9))
            .shadow(color: .black, radius: 4)
            .lineLimit(1).accessibilityElement(children: .combine)
            PlayheadReader(session: session) { position in
                TVProgressLine(position: position, duration: session.slowSnapshot.duration, rate: session.slowSnapshot.rate,
                               buffered: session.bufferedUntil, chapters: session.slowSnapshot.chapters)
            }
            if showsTabs, !panelOpen {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Spacing.xl) { ForEach(tabs) { tab in button(tab) } }
                }
                .scrollClipDisabled()
                .focusSection()
                .transition(Motion.nudge(from: .bottom, reduceMotion))
            } else if !panelOpen {
                Label("Swipe down for Audio & Subtitles and more", systemImage: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(.trailing, panelOpen ? 0 : 60)
        .frame(maxWidth: panelOpen ? 720 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 60)
        .padding(.bottom, 56)
    }
}

/// The line under the title: played in the theme colour, loaded in grey,
/// with the time gone on the left and the time left on the right.
private struct TVProgressLine: View {
    let position: TimeInterval
    let duration: TimeInterval?
    let rate: Float
    let buffered: TimeInterval
    let chapters: [Playback.Chapter]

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
                        if chapters.count < 100 {
                            ForEach(chapters.indices, id: \.self) { index in
                                let fraction = timeline.fraction(at: chapters[index].start)
                                if fraction > 0, fraction < 1 {
                                    Rectangle().fill(.black.opacity(0.75)).frame(width: 3)
                                        .offset(x: geo.size.width * fraction)
                                }
                            }
                        }
                        Circle().fill(.white).frame(width: 18, height: 18)
                            .offset(x: (geo.size.width - 18) * timeline.fraction)
                    }
                }
            }
            .frame(height: 9)
            .padding(.vertical, Spacing.s)
            HStack {
                Text(Formatters.duration(timeline.position))
                Spacer(minLength: 0)
                if let end = TVTransport.finish(position: position, duration: duration, rate: rate, now: .now) {
                    HStack(spacing: Spacing.s) {
                        Text("Ends at")
                        Text(end, style: .time)
                        Text("·")
                    }
                }
                Text(timeline.remaining(at: timeline.position).map { "−" + Formatters.duration($0) } ?? "--:--")
            }
            .font(.footnote.weight(.semibold)).monospacedDigit()
            .foregroundStyle(.white)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Formatters.duration(timeline.position) + (timeline.duration.map { " / " + Formatters.duration($0) } ?? ""))
        .accessibilityIdentifier("tvPlayer.timeline")
    }
}

/// Move commands also cover swipes and taps, but have no release event.
/// Observe just the two directional presses while the player owns focus.
struct TVHeldSeek: UIViewRepresentable {
    let enabled: Bool
    let seek: (Bool, Int) -> Void

    func makeUIView(context: Context) -> Observer { Observer() }
    func updateUIView(_ view: Observer, context: Context) {
        view.seek = seek
        view.enabled = enabled
    }

    final class Observer: UIView {
        var seek: ((Bool, Int) -> Void)?
        private var repeating: Task<Void, Never>?
        private var recognizers: [UILongPressGestureRecognizer] = []
        var enabled = false {
            didSet { if oldValue != enabled { updatePresses() } }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updatePresses()
        }

        private func updatePresses() {
            repeating?.cancel()
            for press in recognizers { press.view?.removeGestureRecognizer(press) }
            recognizers.removeAll()
            guard enabled, let window else { return }
            for direction in [UIPress.PressType.leftArrow, .rightArrow] {
                let press = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
                press.allowedPressTypes = [NSNumber(value: direction.rawValue)]
                press.allowedTouchTypes = []
                press.minimumPressDuration = 0.45
                recognizers.append(press)
                window.addGestureRecognizer(press)
            }
        }

        @objc private func held(_ press: UILongPressGestureRecognizer) {
            if press.state == .changed { return }
            repeating?.cancel()
            guard press.state == .began else { return }
            let forward = press === recognizers.last
            repeating = Task { [weak self] in
                var tick = 0
                while !Task.isCancelled, self?.enabled == true {
                    self?.seek?(forward, tick)
                    tick += 1
                    try? await Task.sleep(for: .milliseconds(370))
                }
            }
        }
    }
}
#endif
