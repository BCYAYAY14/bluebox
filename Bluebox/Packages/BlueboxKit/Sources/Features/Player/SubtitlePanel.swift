import DesignSystem
import Observation
import Playback
import Subtitles
import SwiftUI

/// The pages inside the Audio & Subtitles card: Style (look and position),
/// Timing and Second line. Every change shows on the video straight away
/// (with a sample line when nothing is being said).

// MARK: - Second line

/// A second language under the first, from a subtitle file or a text track
/// in the video that Bluebox draws (VLC with MKV: SubRip, WebVTT, plain ASS).
struct SecondLinePage: View {
    let session: PlayerSession
    @Binding var style: SubtitleStyle
    let onBack: () -> Void

    /// Embedded tracks that can be a second line: drawn by Bluebox, and not the first line.
    private var embeddedCandidates: [MediaTrack] {
        let primary: String? = if case .embedded(let id) = session.subtitleSelection { id } else { nil }
        return session.slowSnapshot.embeddedSubtitles.filter { $0.drawnByBluebox && $0.id != primary }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PlayerPageHeader("Second Line", onBack: onBack)
            let candidates = session.externalSubtitles + embeddedCandidates
            if candidates.isEmpty {
                Text(session.slowSnapshot.embeddedSubtitles.isEmpty
                     ? "Add or download a subtitle file to show a second language under the first."
                     : "A second line comes from a subtitle file, or a plain text track in an MKV. Add or download a file in another language.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let labels = TrackLabel.labels(for: candidates)
                VStack(spacing: 2) {
                    PanelPickRow(title: "Off", symbol: "nosign", selected: session.secondarySubtitleID == nil) {
                        session.selectSecondarySubtitle(nil)
                    }
                    ForEach(candidates) { t in
                        PanelPickRow(title: labels[t.id]?.title ?? t.label, detail: labels[t.id]?.detail,
                                     symbol: t.isExternal ? "doc.text" : "film",
                                     selected: session.secondarySubtitleID == t.id) {
                            session.selectSecondarySubtitle(t.id)
                        }
                    }
                }
                if session.secondarySubtitleID != nil {
                    PanelSlider(title: "Size", value: $style.secondaryScale, range: 0.5...1.2, defaultValue: SubtitleStyle().secondaryScale,
                                format: { "\(Int(($0 * 100).rounded()))%" })
                    ColorSwatches(title: "Colour", color: $style.secondaryColor)
                }
            }
        }
    }
}

// MARK: - Lines

/// Every line of the subtitles with its time: the one on screen highlighted
/// and kept in view, a search that filters them, and a click that plays from
/// a line. A file's lines are all there; a track in the video lists what's
/// been read so far.
struct SubtitleLinesPage: View {
    let session: PlayerSession
    let onBack: () -> Void
    @State private var query = ""
    @FocusState private var searching: Bool
    /// The line on screen, followed apart from the list (see `SubtitleLinesFollower`).
    @State private var follower = SubtitleLinesFollower()
    @State private var search = SubtitleLineSearch()

    var body: some View {
        // A track in the video lists lines as they're read: look again when there are more.
        let _ = follower.cueCount
        let cues = session.subtitleCues
        let offset = session.subtitleOffset
        let shown = search.indices(cues, query: query)
        VStack(alignment: .leading, spacing: 8) {
            PlayerPageHeader("Lines", onBack: onBack)
            if session.subtitleSelection == .off {
                note("Turn on subtitles to see their lines.")
            } else if cues.isEmpty {
                note(session.knowsAllSubtitleCues ? "This subtitle file has no lines."
                     : "This track's lines appear here as Bluebox reads them. Styled and picture subtitles are drawn by the player, so they aren't listed.")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(Palette.textTertiary)
                    TextField("Search lines", text: $query)
                        .textFieldStyle(.plain).font(.subheadline)
                        .focused($searching)
                        .accessibilityIdentifier("lines.search")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.textTertiary) }
                            .buttonStyle(.plain).accessibilityLabel("Clear Search")
                    }
                }
                .padding(.horizontal, 8).frame(height: PanelMetrics.control)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(shown, id: \.self) { i in
                                SubtitleLineRow(session: session, cue: cues[i], index: i,
                                                time: offset.playerTime(forCueTime: cues[i].start), follower: follower)
                                    .id(i)
                            }
                        }
                    }
                    .frame(height: PanelMetrics.dense ? 180 : 300)
                    .background { SubtitleLinesScroller(follower: follower, proxy: proxy, follows: query.isEmpty) }
                }
                if shown.isEmpty { note("No line has “\(query)”.") }
                if !session.knowsAllSubtitleCues {
                    Text("Lines from the video's own track appear as they're read.")
                        .font(.caption).foregroundStyle(Palette.textTertiary)
                }
            }
        }
        .background { SubtitleLinesTracker(session: session, follower: follower) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The Lines page's line on screen and how many lines there are, kept apart
/// from the list: the playhead moves several times a second, and the list
/// (every line, searched) shouldn't be worked out again each time. Only the
/// rows that light up or go out redraw when the line changes.
@Observable
@MainActor
final class SubtitleLinesFollower {
    /// The line on screen, or the last one before it.
    private(set) var current: Int?
    /// How many lines the track has so far (a track in the video grows as it's read).
    private(set) var cueCount = 0

    func update(current: Int?, cueCount: Int) {
        if current != self.current { self.current = current }
        if cueCount != self.cueCount { self.cueCount = cueCount }
    }
}

/// The Lines page's search, kept until the query or the lines change: the
/// page can redraw without the case- and accent-blind search over every line.
@MainActor
final class SubtitleLineSearch {
    private struct Key: Equatable {
        let query: String; let count: Int; let first: SubtitleCue?; let last: SubtitleCue?
    }
    private var cached: (key: Key, indices: [Int])?

    func indices(_ cues: [SubtitleCue], query: String) -> [Int] {
        let key = Key(query: query, count: cues.count, first: cues.first, last: cues.last)
        if let cached, cached.key == key { return cached.indices }
        let found = SubtitleLines.search(cues, query: query)
        cached = (key, found)
        return found
    }
}

/// Follows the playhead for the Lines page, from a view that draws nothing.
private struct SubtitleLinesTracker: View {
    let session: PlayerSession
    let follower: SubtitleLinesFollower

    var body: some View {
        let cues = session.subtitleCues
        let current = SubtitleLines.currentIndex(cues, at: session.position, offset: session.subtitleOffset)
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: current, initial: true) { follower.update(current: current, cueCount: cues.count) }
            .onChange(of: cues.count, initial: true) { follower.update(current: current, cueCount: cues.count) }
    }
}

/// Keeps the line on screen in view, unless a search is narrowing the list.
private struct SubtitleLinesScroller: View {
    let follower: SubtitleLinesFollower
    let proxy: ScrollViewProxy
    let follows: Bool

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { if let current = follower.current { proxy.scrollTo(current, anchor: .center) } }
            .onChange(of: follower.current) { old, new in
                guard follows, let new else { return }
                // The first answer, as the page opens, goes straight there.
                if old == nil { proxy.scrollTo(new, anchor: .center); return }
                withAnimation(Motion.appear) { proxy.scrollTo(new, anchor: .center) }
            }
    }
}

/// One line of the Lines page, with its time: lit while it's the line on screen.
private struct SubtitleLineRow: View {
    let session: PlayerSession
    let cue: SubtitleCue
    let index: Int
    let time: TimeInterval
    let follower: SubtitleLinesFollower

    var body: some View {
        let current = follower.current == index
        Button { Task { await session.jump(to: cue) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Formatters.duration(max(0, time)))
                    .font(.caption.monospacedDigit()).foregroundStyle(current ? Palette.brandBright : Palette.textTertiary)
                    .frame(minWidth: 44, alignment: .leading)
                Text(cue.text.replacingOccurrences(of: "\n", with: " "))
                    .font(.subheadline.weight(current ? .semibold : .regular))
                    .foregroundStyle(Palette.textPrimary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background {
                if current { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.brand.opacity(0.22)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PanelPressStyle())
        .accessibilityLabel("\(Formatters.duration(max(0, time))), \(cue.text)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityHint("Plays from this line")
    }
}

// MARK: - Timing

/// Subtitle timing: the delay (steps, a slider, keys), "Match a Line" (one
/// or two lines you heard), and fixes for subtitles that drift.
struct SubtitleTimingPage: View {
    let session: PlayerSession
    let onBack: () -> Void
    @State private var subtitleFPS = 25.0
    @State private var videoFPS = 24000.0 / 1001
    @State private var showsDrift = false
    #if !os(tvOS)  // Sync to the Audio needs the Speech framework
    /// The player's, so a sync carries on when this page or the card closes.
    @Environment(SubtitleAudioSync.self) private var sharedSync: SubtitleAudioSync?
    @State private var ownSync = SubtitleAudioSync()
    private var audioSync: SubtitleAudioSync { sharedSync ?? ownSync }
    /// Optional: the page also renders in snapshots without the app.
    @Environment(AppModel.self) private var app: AppModel?
    /// Off in Settings › Privacy & Features hides it, unless one is still running.
    private var showsAudioSync: Bool { app?.settings.offersAudioSync ?? true || audioSync.isRunning }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PlayerPageHeader("Timing", onBack: onBack) {
                if !session.subtitleOffset.isDefault {
                    Button("Reset All") { session.resetSubtitleOffset() }
                        .font(.caption.weight(.semibold)).buttonStyle(PlayerQuietButtonStyle()).foregroundStyle(Palette.brandBright)
                }
            }
            if !session.canAdjustSubtitleTiming {
                Text(session.subtitleSelection == .off
                     ? "Turn on subtitles to adjust their timing."
                     : "This video's own subtitles play in step with it here, so their timing can't be moved. Add a subtitle file to retime it.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                #if !os(tvOS)
                if showsAudioSync && (session.canRetimeSubtitleLines || !session.subtitleCues.isEmpty) { syncToAudio }
                #endif
                #if os(tvOS)
                if session.canRetimeSubtitleLines {
                    TVLineMatch(session: session)
                        .id(session.subtitleSelection)
                }
                #else
                if session.canRetimeSubtitleLines { nowShowing }
                #endif
                ValueDial(title: "Subtitle delay", value: session.subtitleOffset.seconds, range: Self.delayRange(session.subtitleOffset.seconds),
                          defaultValue: 0, fine: 0.1, coarse: 1, format: Self.delayText, meaning: Self.meaning, keys: ("{", "}"), coarseKeys: ("⌥{", "⌥}"),
                          stepLabel: { String(format: $0 > 0 ? "+%g s" : "−%g s", abs($0)) },
                          limit: -SubtitleOffset.limit...SubtitleOffset.limit) { new in
                    session.nudgeSubtitles(by: new - session.subtitleOffset.seconds)
                }
                if session.canRetimeSubtitleLines {
                    #if !os(tvOS)
                    matchLine
                    #endif
                    drift
                } else {
                    Text("Match a Line and drift fixes need the lines themselves, so they work with subtitle files.")
                        .font(.caption).foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    #if !os(tvOS)
    /// Sync to the Audio: Bluebox listens and sets the timing; says what it did, with Undo.
    @ViewBuilder private var syncToAudio: some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelActionButton(title: audioSync.isRunning ? progressTitle : "Sync to the Audio", symbol: "waveform") {
                if audioSync.isRunning { audioSync.cancel() } else { audioSync.start(session) }
            }
            .accessibilityIdentifier("timing.syncToAudio")
            .accessibilityHint(audioSync.isRunning ? "Stops listening" : "Listens to the speech and lines the subtitles up")
            switch audioSync.phase {
            case .idle, .listening, .matching:
                Text(audioSync.isRunning ? "Listening on this device. Tap again to stop."
                     : "Listens to a couple of minutes of speech and lines the subtitles up, drift included.")
                    .font(.caption).foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            case .done(let offset, _, let drift, let here):
                HStack(spacing: 6) {
                    // A delay for this part only: the timing changes elsewhere in the film (a cut).
                    Label("Synced · \(offset.label)" + (drift ? ", drift fixed" : here ? ", for this part of the video" : ""),
                          systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(Palette.brandBright)
                    Spacer(minLength: 0)
                    Button("Undo") { audioSync.undo(session) }
                        .font(.caption.weight(.semibold)).buttonStyle(PlayerQuietButtonStyle()).foregroundStyle(Palette.brandBright)
                }
            case .failed(let message):
                Text(ui: message).font(.caption).foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var progressTitle: String {
        switch audioSync.phase {
        case .listening(let part, let total): total > 1 ? "Listening… \(part) of \(total)" : "Listening…"
        case .matching: "Matching…"
        default: "Sync to the Audio"
        }
    }
    #endif

    /// The slider's reach: ±10 s, or out to the next 10 s past a bigger delay
    /// (Sync to the Audio sets tens of seconds), so the thumb isn't pinned at an end.
    static func delayRange(_ s: Double) -> ClosedRange<Double> {
        let reach = max(10, (abs(s) / 10).rounded(.up) * 10)
        return -reach...reach
    }

    static func delayText(_ s: Double) -> String {
        abs(s) < 0.05 ? "0.0 s" : String(format: s > 0 ? "+%.1f s" : "−%.1f s", abs(s))
    }

    static func meaning(_ s: Double) -> String {
        if abs(s) < 0.05 { return "As timed in the subtitles" }
        return String(format: "Subtitles show %.1f s %@", abs(s), s > 0 ? "later" : "earlier")
    }

    /// The line on screen now, so a nudge can be judged against the voice.
    @ViewBuilder private var nowShowing: some View {
        let line = session.subtitleText?.replacingOccurrences(of: "\n", with: " ")
        HStack(spacing: 6) {
            Image(systemName: "captions.bubble").font(.caption).foregroundStyle(Palette.textTertiary)
            Text(line ?? "No line on screen right now")
                .font(.caption).italic(line == nil)
                .foregroundStyle(line == nil ? Palette.textTertiary : Palette.textPrimary)
                .lineLimit(1)
        }
        .animation(nil, value: line)
    }

    /// Pick the line you just heard: it starts now. A second pick later fixes drift too.
    @ViewBuilder private var matchLine: some View {
        PanelSection("Match a Line", accessory: {
            if session.pendingSyncPoint != nil {
                Button("Cancel") { session.clearPendingSync() }
                    .font(.caption.weight(.semibold)).buttonStyle(PlayerQuietButtonStyle()).foregroundStyle(Palette.brandBright)
            }
        }) {
            Text(session.pendingSyncPoint == nil
                 ? "When you hear a line, tap it here: Bluebox moves the subtitles so it starts now."
                 : "Done. If they slip again later, tap another line then and Bluebox fixes the drift as well.")
                .font(.caption).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            // The lines follow the playhead in a view of their own, so the rest of the page holds still.
            NearbyLinePicker(session: session)
        }
    }

    @ViewBuilder private var drift: some View {
        ExpandableSection(isExpanded: $showsDrift) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("For subtitles that start in sync and slowly slip: they were made for another frame rate.")
                    .font(.caption).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                BlueboxPicker("Subtitles made for", selection: $subtitleFPS, options: SubtitleSyncFrameRates.options)
                    .font(.subheadline)
                BlueboxPicker("Video is", selection: $videoFPS, options: SubtitleSyncFrameRates.options)
                    .font(.subheadline)
                PanelActionButton(title: "Convert Frame Rate", symbol: "arrow.left.arrow.right") {
                    session.convertSubtitleFrameRate(subtitleFPS: subtitleFPS, videoFPS: videoFPS)
                }
                .disabled(abs(subtitleFPS - videoFPS) < 0.001)
                PanelSlider(title: "Pace", value: Binding(get: { session.subtitleOffset.scale }, set: { session.setSubtitleSpeed($0) }),
                            range: SubtitleOffset.scaleRange, defaultValue: 1, format: { String(format: "%.3f×", $0) })
            }
            .padding(.top, Spacing.s)
        } label: {
            HStack {
                Text("Slipping Out of Sync?").font(.subheadline.weight(.semibold))
                if abs(session.subtitleOffset.scale - 1) > 0.0005 {
                    Text(String(format: "%.3f×", session.subtitleOffset.scale)).font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Palette.brandBright)
                }
            }
        }
        .tint(Palette.textSecondary)
        // From the video's own frame rate when the engine knows it, not always 25 → 23.976.
        .onAppear {
            if let pair = SubtitleSyncFrameRates.startingPair(videoFPS: session.engine.diagnostics().frameRate) {
                (subtitleFPS, videoFPS) = pair
            }
        }
    }
}

/// Match a Line's choices: the lines just before now, most recent first.
private struct NearbyLinePicker: View {
    let session: PlayerSession
    /// The lines, read once a second (and at once after a pick moves the
    /// timing) rather than redrawn on every tick of the playhead.
    @State private var cues: [SubtitleCue] = []

    var body: some View {
        Group {
            if cues.isEmpty {
                Text("No lines near this point.").font(.caption).foregroundStyle(Palette.textTertiary)
            } else {
                VStack(spacing: 2) {
                    ForEach(cues, id: \.self) { cue in
                        PanelPickRow(title: cue.text.replacingOccurrences(of: "\n", with: " "),
                                     detail: Formatters.duration(cue.start), selected: false) { session.syncCue(cue) }
                    }
                }
            }
        }
        .onAppear { refresh() }
        .task(id: session.subtitleOffset) {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Read outside `body`, so the position isn't something the view redraws for.
    private func refresh() {
        let now = session.position
        let all = session.nearbyCues
        let before = all.filter { session.subtitleOffset.playerTime(forCueTime: $0.start) <= now + 1 }
        let next = Array((before.isEmpty ? all : before).reversed().prefix(5))
        if next != cues { cues = next }
    }
}

/// Include both sides of the playhead: captions may be early or late.
enum TVLineChoices {
    static func nearest(_ cues: [SubtitleCue], position: TimeInterval, offset: SubtitleOffset) -> [SubtitleCue] {
        let split = cues.firstIndex { offset.playerTime(forCueTime: $0.start) > position } ?? cues.count
        let start = max(0, min(split - 3, cues.count - 5))
        return Array(cues.dropFirst(start).prefix(5))
    }
}

#if os(tvOS)
private struct TVLineMatch: View {
    let session: PlayerSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cues: [SubtitleCue] = []
    @State private var previous: SubtitleOffset?
    @State private var matched: SubtitleOffset?
    @FocusState private var focused: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                Text("Match a Line").font(.headline)
                Spacer(minLength: 0)
                Text(verbatim: session.subtitleOffset.label).monospacedDigit().font(.callout.bold())
                    .foregroundStyle(Palette.brandBright)
                    .accessibilityLabel("Subtitle delay")
                    .accessibilityValue(session.subtitleOffset.label)
            }
            Text("Select the line as you hear it.").font(.footnote).foregroundStyle(Palette.textSecondary)
            if cues.isEmpty {
                Text("No lines near this point.").font(.footnote)
            }
            ForEach(cues.indices, id: \.self) { index in
                line(cues[index], index: index)
            }
            HStack(spacing: Spacing.l) {
                Button("Refresh Lines") { refresh() }
                    .buttonStyle(SecondaryButtonStyle(fullWidth: true))
                Button("Undo") {
                    guard let previous, matched == session.subtitleOffset else { return }
                    session.applySubtitleOffset(previous)
                    self.previous = nil
                    matched = nil
                }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true))
                .disabled(previous == nil || matched != session.subtitleOffset)
            }
            .font(.footnote.weight(.semibold))
        }
        .onAppear {
            refresh()
            // Start near the last heard line, then never chase the clock.
            focused = cues.lastIndex {
                session.subtitleOffset.playerTime(forCueTime: $0.start) <= session.position
            } ?? cues.indices.first
        }
        .onChange(of: session.item?.key) { _, _ in
            previous = nil
            matched = nil
            refresh()
        }
        .onChange(of: session.subtitleOffset) { _, value in
            if matched != value { previous = nil; matched = nil }
        }
    }

    private func line(_ cue: SubtitleCue, index: Int) -> some View {
        let active = focused == index
        return Button {
            previous = session.subtitleOffset
            var next = session.subtitleOffset
            next.align(cueStart: cue.start, to: session.position)
            session.applySubtitleOffset(next)
            matched = next
        } label: {
            HStack(spacing: Spacing.m) {
                Text(Formatters.duration(cue.start)).font(.caption).monospacedDigit()
                Text(verbatim: cue.text).font(.callout).lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(Spacing.s)
            .frame(minHeight: PanelMetrics.control)
            .foregroundStyle(active ? Color.black : .white)
            .background(.white.opacity(active ? 1 : 0.09), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focused, equals: index)
        .animation(Motion.focus(reduceMotion), value: active)
        .accessibilityIdentifier("tvPlayer.line.\(index)")
    }

    // Hold this list steady while the picture plays. Refresh is explicit
    // so the remote can never select a newly arriving line by accident.
    private func refresh() {
        cues = TVLineChoices.nearest(session.nearbyCues, position: session.position, offset: session.subtitleOffset)
    }
}
#endif

enum SubtitleSyncFrameRates {
    static let all: [(String, Double)] = [("23.976", 24000.0 / 1001), ("24", 24), ("25", 25), ("29.97", 30000.0 / 1001), ("30", 30)]
    static var options: [BlueboxPickerOption<Double>] { all.map { BlueboxPickerOption("\($0.0) fps", value: $0.1) } }

    /// The convert's starting pair for a video playing at `videoFPS` (the
    /// engine's, when known): the video's own rate, and the rate subtitles
    /// for it are most often made at instead (25 for film rates, 23.976 for
    /// a 25 fps video, 30 for 29.97). Nil for a rate not in the list.
    static func startingPair(videoFPS: Double?) -> (subtitles: Double, video: Double)? {
        guard let videoFPS, let video = all.map(\.1).filter({ abs($0 - videoFPS) < 0.05 })
            .min(by: { abs($0 - videoFPS) < abs($1 - videoFPS) }) else { return nil }
        let subtitles: Double = switch video {
        case 25: 24000.0 / 1001
        case 30000.0 / 1001: 30
        case 30: 30000.0 / 1001
        default: 25
        }
        return (subtitles, video)
    }
}

// MARK: - Style

/// Subtitle Style: a panel beside the video (the picture moves left to make
/// room), or under it on an upright iPhone, so every change shows on the
/// real video, which can keep playing.
/// Presets, font, look and position in one scroll; the same pieces as
/// Settings › Subtitles.
struct SubtitleStyleInspector: View {
    @Binding var style: SubtitleStyle
    let session: PlayerSession
    let onClose: () -> Void
    /// Under the picture on an upright iPhone, as wide as the screen, rather
    /// than a column beside it.
    var wide = false
    static let width: CGFloat = 300
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Subtitle Style").font(.headline)
                Spacer(minLength: 4)
                if style.withoutPreferences != style.resetLook().withoutPreferences {
                    Button("Reset") { withAnimation(Motion.appear) { style = style.resetLook() } }
                        .font(.subheadline.weight(.semibold)).buttonStyle(PlayerQuietButtonStyle()).foregroundStyle(Palette.brandBright)
                        .help("Back to the standard look and position")
                }
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.subheadline.weight(.bold))
                        .frame(width: PanelMetrics.control, height: PanelMetrics.control)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlayerQuietButtonStyle())
                .foregroundStyle(Palette.textSecondary)
                .accessibilityLabel("Close Subtitle Style")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            Divider().opacity(0.6)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let note = SubtitleStyleNote.current(session) {
                        Label(note, systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    PanelSection("Presets") { SubtitlePresetGrid(style: $style) }
                    PanelSection("Font") {
                        SubtitleFontList(style: $style)
                        SubtitleWeightPicker(style: $style)
                    }
                    PanelSection("Look") { SubtitleLookRows(style: $style) }
                    PanelSection("Position") {
                        SubtitlePositionPad(style: $style)
                        Toggle("Move Up for Controls", isOn: $style.avoidControls)
                            .font(.subheadline).toggleStyle(.switch).tint(Palette.brand)
                        if !style.isDefaultPosition {
                            Button("Reset Position") { withAnimation(Motion.standard(reduceMotion)) { style.resetPosition() } }
                                .font(.subheadline.weight(.semibold)).buttonStyle(PlayerQuietButtonStyle())
                                .foregroundStyle(Palette.brandBright)
                                .accessibilityIdentifier("style.resetPosition")
                        }
                    }
                    Toggle(isOn: $style.hidesSoundCues) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Hide Sound Cues").font(.subheadline)
                            Text("Leaves out [sounds], (sighs), ♪ lyrics and “NAME:” labels.")
                                .font(.caption).foregroundStyle(Palette.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch).tint(Palette.brand)
                    .accessibilityIdentifier("style.hideSoundCues")
                    // VLC draws styled ASS and picture tracks itself: nothing on the
                    // video can be dragged, and it keeps only part of the position.
                    Text(SubtitleStyleNote.positionLimited(session) ? "Position is limited for this track."
                         : PanelMetrics.showsShortcuts ? "You can also drag subtitles on the video; − and = resize them."
                         : "You can also drag subtitles on the video, and pinch to resize.")
                        .font(.caption).foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Held to the panel's width: a row that would like more shrinks rather than spill.
                .frame(width: wide ? nil : Self.width - 28, alignment: .leading)
                .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
                .padding(14)
            }
            .scrollIndicators(.automatic)
        }
        .frame(width: wide ? nil : Self.width)
        .frame(maxWidth: wide ? .infinity : nil, maxHeight: .infinity)
        .background(Palette.surface.ignoresSafeArea())
        .overlay(alignment: wide ? .top : .leading) {
            if wide { Rectangle().fill(Palette.edge).frame(height: 1) }
            else { Rectangle().fill(Palette.edge).frame(width: 1).ignoresSafeArea() }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Subtitle Style")
        .accessibilityIdentifier("subtitleStyleInspector")
    }
}

/// A grid row: the title, then its control filling the rest of the line.
struct StyleRow<Control: View>: View {
    let title: String
    @ViewBuilder var control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) { self.title = title; self.control = control() }

    var body: some View {
        GridRow {
            Text(ui: title).font(.subheadline).foregroundStyle(Palette.textSecondary)
                .lineLimit(1).fixedSize()
            control.frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// Size in steps: smaller, the size as a percentage, larger.
struct SubtitleSizeStepper: View {
    @Binding var size: Double
    private static let step = 0.005

    var body: some View {
        HStack(spacing: 2) {
            button("textformat.size.smaller", label: "Smaller", by: -Self.step)
            Text("\(Int((size / SubtitleStyle().relativeSize * 100).rounded()))%")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .frame(minWidth: 52)
                .contentTransition(.numericText())
                .onTapGesture(count: 2) { size = SubtitleStyle().relativeSize }
            button("textformat.size.larger", label: "Larger", by: Self.step)
        }
        .padding(2)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Size")
        .accessibilityValue("\(Int((size / SubtitleStyle().relativeSize * 100).rounded())) percent")
        .accessibilityAdjustableAction { d in
            switch d { case .increment: change(Self.step); case .decrement: change(-Self.step); @unknown default: break }
        }
    }

    private func button(_ symbol: String, label: String, by d: Double) -> some View {
        Button { change(d) } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold))
                .frame(width: PanelMetrics.control + 6, height: PanelMetrics.control - 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(PanelPressStyle())
        .disabled(d < 0 ? size <= 0.02 + 0.0001 : size >= 0.12 - 0.0001)
        .accessibilityLabel(label)
    }

    private func change(_ d: Double) {
        withAnimation(Motion.press) { size = SubtitleStyle.clampSize(((size + d) / Self.step).rounded() * Self.step) }
    }
}

/// The one thing worth saying about the track showing now: when the style
/// can't reach it.
enum SubtitleStyleNote {
    @MainActor
    static func current(_ session: PlayerSession) -> String? {
        guard case .embedded(let id) = session.subtitleSelection,
              let track = session.slowSnapshot.embeddedSubtitles.first(where: { $0.id == id }) else { return nil }
        if track.isBitmap { return "This track is pictures (\(track.format ?? "PGS")), so it keeps its own look." }
        if session.slowSnapshot.drawsEmbeddedSubtitles, track.keepsOwnStyle { return "This ASS track keeps its own look. Size still applies." }
        return nil
    }

    /// VLC draws the chosen track (the same test as the player's): it can't be
    /// dragged on the video, keeps no sideways offset and no small margins.
    @MainActor
    static func positionLimited(_ session: PlayerSession) -> Bool {
        if case .embedded = session.subtitleSelection { return session.slowSnapshot.drawsEmbeddedSubtitles }
        return false
    }
}

extension SubtitleStyle {
    enum BackgroundChoice: CaseIterable, Hashable {
        case none, shade, box
        var title: String { switch self { case .none: "None"; case .shade: "Shade"; case .box: "Box" } }
        var opacity: Double { switch self { case .none: 0; case .shade: 0.4; case .box: 0.75 } }
    }

    var backgroundChoice: BackgroundChoice {
        get { backgroundOpacity < 0.01 ? .none : backgroundOpacity < 0.6 ? .shade : .box }
        set { backgroundOpacity = newValue.opacity; if newValue != .none { backgroundColor = .black } }
    }

    enum OutlineChoice: CaseIterable, Hashable {
        case off, thin, thick
        var title: String { switch self { case .off: "Off"; case .thin: "Thin"; case .thick: "Thick" } }
        var width: Double { switch self { case .off: 0; case .thin: 1; case .thick: 2.5 } }
    }

    var outlineChoice: OutlineChoice {
        get { outlineWidth < 0.1 ? .off : outlineWidth < 1.5 ? .thin : .thick }
        set { outlineWidth = newValue.width; if newValue != .off { outlineColor = .black } }
    }
}

/// Two or three choices as a row of chips (PanelChip), the chosen one filled.
struct PanelSegments<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(String, Value)]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(options, id: \.1) { title, value in
                let on = value == selection
                Button { selection = value } label: { PanelChip(on: on) { Text(ui: title) } }
                    .buttonStyle(PanelPressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(Motion.snappy(reduceMotion), value: selection)
    }
}

extension SubtitleStyle.Weight {
    /// Light, medium or bold: the three weights the card offers.
    var band: Int {
        switch self { case .regular: 0; case .medium, .semibold: 1; case .bold, .heavy: 2 }
    }
}

extension SubtitleStyle {
    /// The look and position only (languages are preferences, not style).
    var withoutPreferences: SubtitleStyle {
        var s = self; s.preferredLanguage = nil; s.secondaryLanguage = nil; s.secondaryScale = 0; s.secondaryColor = .white
        s.hidesSoundCues = false; s.savedLooks = []; s.turnsOn = .always
        return s
    }

    /// The standard look and position, keeping the languages and second line.
    func resetLook() -> SubtitleStyle {
        var s = SubtitleStyle()
        s.preferredLanguage = preferredLanguage; s.secondaryLanguage = secondaryLanguage
        s.secondaryScale = secondaryScale; s.secondaryColor = secondaryColor; s.hidesSoundCues = hidesSoundCues
        s.savedLooks = savedLooks; s.turnsOn = turnsOn
        return s
    }
}

/// A touch target of at least 44 × 44 pt around a smaller control, centred on
/// it, so a dot keeps its size on screen but is easy to hit with a finger.
/// (Neighbours a few points apart overlap by those points; each keeps its own middle.)
struct MinimumHitArea: Shape {
    var side: CGFloat = 44

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: min(rect.width - side, 0) / 2, dy: min(rect.height - side, 0) / 2))
    }
}

/// A row of colour dots plus the system colour picker.
struct ColorSwatches: View {
    let title: String
    @Binding var color: RGBA
    var choices: [RGBA] = [.white, .yellow, .lightBlue, .lightGray, RGBA(0.55, 1, 0.6)]
    /// Off when a row already names it (Subtitle Style).
    var showsTitle = true

    var body: some View {
        HStack(spacing: PanelMetrics.dense ? 2 : 6) {
            if showsTitle {
                Text(ui: title).font(.subheadline)
                Spacer(minLength: Spacing.s)
            }
            ForEach(choices, id: \.self) { c in
                let selected = abs(c.r - color.r) + abs(c.g - color.g) + abs(c.b - color.b) < 0.02
                Button { color = RGBA(c.r, c.g, c.b, color.a) } label: {
                    Circle().fill(c.color)
                        .frame(width: 22, height: 22)
                        .overlay(Circle().strokeBorder(.white.opacity(0.35)))
                        .padding(3)
                        .overlay(Circle().strokeBorder(Palette.brandBright, lineWidth: selected ? 2 : 0))
                        .frame(minWidth: 28, idealWidth: 34, maxWidth: 40, minHeight: 34)
                        #if os(iOS) || os(tvOS)
                        .contentShape(MinimumHitArea())
                        #else
                        .contentShape(Circle())
                        #endif
                }
                .buttonStyle(PanelPressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            // Any other colour: the system picker, in a dot like the rest.
            #if !os(tvOS)  // tvOS has no colour picker: the set colours only
            let custom = !choices.contains { abs($0.r - color.r) + abs($0.g - color.g) + abs($0.b - color.b) < 0.02 }
            ColorPicker(title, selection: Binding(get: { color.color }, set: { color = RGBA($0) }), supportsOpacity: true)
                .labelsHidden()
                .opacity(0.02)
                .frame(width: 22, height: 22)
                .background {
                    Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                        .overlay(Circle().fill(custom ? color.color : .clear).padding(5))
                        .allowsHitTesting(false)
                }
                .clipShape(Circle())
                .padding(3)
                .overlay(Circle().strokeBorder(Palette.brandBright, lineWidth: custom ? 2 : 0).allowsHitTesting(false))
                .frame(minWidth: 28, idealWidth: 34, maxWidth: 40, minHeight: 34)
                #if os(iOS)
                .contentShape(MinimumHitArea())
                #endif
                .help("Custom Colour")
                .accessibilityLabel("Custom \(title)")
            #endif
        }
    }
}
