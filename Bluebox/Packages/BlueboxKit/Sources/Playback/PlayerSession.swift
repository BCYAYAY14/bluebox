import CoreGraphics
import Domain
import Foundation
import Observation
import Subtitles

/// What is playing, independent of where the bytes come from.
public struct NowPlayingItem: Hashable, Sendable {
    /// Movie key or episode key; progress is stored under this.
    public let key: MediaKey
    public let title: String
    /// "S1·E3 · Episode name", or the year for movies.
    public let subtitle: String?
    public let artworkURL: URL?
    /// Live TV or sports stream: hides VOD scrubber and skips watch progress persistence.
    public let isLive: Bool
    public init(key: MediaKey, title: String, subtitle: String? = nil, artworkURL: URL? = nil, isLive: Bool = false) {
        self.key = key; self.title = title; self.subtitle = subtitle; self.artworkURL = artworkURL; self.isLive = isLive
    }
}

/// Something asked of the player's transport (`PlayerSession.onTransport`).
public enum PlayerTransportEvent: Equatable, Sendable {
    case play(at: TimeInterval)
    case pause(at: TimeInterval)
    case seek(to: TimeInterval, playing: Bool)
    case rate(Float)
}

public enum SubtitleSelection: Hashable, Sendable {
    case off
    case embedded(String)
    case external(String)
}

/// Supplies the episode after `key`, already resolved to a playable resource.
public typealias NextItemProvider = @MainActor @Sendable (MediaKey) async -> (NowPlayingItem, PlaybackResource)?

/// Drives one playback session: resume, progress persistence, subtitles,
/// speed, and up-next. UI binds to this; the engine stays swappable.
@Observable
@MainActor
public final class PlayerSession {
    public struct UpNext: Equatable, Sendable {
        public let item: NowPlayingItem
        public var secondsRemaining: Int
    }

    /// Everything the engine last reported, as one value. Reading it inside a
    /// view's body makes that view follow the playhead too (it changes several
    /// times a second while playing): views that don't show the time read
    /// `slowSnapshot`, and the ones that do read `position` in a small view of
    /// their own.
    public var snapshot: PlaybackSnapshot {
        var s = slowSnapshot
        s.position = position
        s.bufferedUntil = bufferedUntil
        s.embeddedSubtitleText = embeddedSubtitleText
        s.secondaryEmbeddedSubtitleText = secondaryEmbeddedSubtitleText
        return s
    }
    /// The engine's state without the parts that move while it plays: the
    /// position and buffered point are left at 0 and the embedded lines at nil
    /// (read `position`, `bufferedUntil` and `subtitleText`). It's only
    /// replaced when something in it changes, so a view that reads it isn't
    /// redrawn on every tick.
    public private(set) var slowSnapshot = PlaybackSnapshot()
    /// The engine's playhead (`snapshot.position`), observed on its own.
    public private(set) var position: TimeInterval = 0
    /// How far the engine has buffered (`snapshot.bufferedUntil`), observed on its own.
    public private(set) var bufferedUntil: TimeInterval = 0
    /// The engine's embedded lines, apart from the slow state: each new line
    /// would otherwise count as a change to it. Views read `subtitleText`.
    private var embeddedSubtitleText: String?
    private var secondaryEmbeddedSubtitleText: String?
    public private(set) var item: NowPlayingItem?
    public private(set) var externalSubtitles: [MediaTrack] = []
    public private(set) var subtitleSelection: SubtitleSelection = .off
    public private(set) var subtitleOffset = SubtitleOffset()
    public private(set) var subtitleText: String?
    /// Second subtitle track shown with the first (dual subtitles): a file, or an embedded track with `drawnByBluebox`.
    public private(set) var secondarySubtitleID: String?
    public private(set) var secondarySubtitleText: String?
    public private(set) var subtitleError: String?
    public private(set) var upNext: UpNext?
    /// What happened to the video that's playing, for Stats and the diagnostics report.
    public private(set) var events = PlaybackEventLog()

    // VLC-style tools
    /// Picture framing (aspect, crop, zoom, rotation). The view applies it.
    public var videoFraming = VideoFraming()
    public private(set) var videoAdjustments = VideoAdjustments()
    /// Dialogue boost and night mode; carried over when the engine changes.
    public private(set) var audioEffects = AudioEffects()
    /// A–B repeat: playback jumps back to `loopStart` on reaching `loopEnd`.
    public private(set) var loopStart: TimeInterval?
    public private(set) var loopEnd: TimeInterval?
    public enum SleepTimer: Equatable, Sendable { case off, at(Date), endOfItem }
    public private(set) var sleepTimer: SleepTimer = .off
    /// Output volume 0…1 and mute; kept across episodes and engine swaps.
    public private(set) var volume: Float = 1
    public private(set) var isMuted = false
    /// Sound against picture, in seconds (positive plays it later). VLC only.
    public private(set) var audioDelay: TimeInterval = 0
    /// Also sent to the engine, which draws embedded text subtitles itself (VLC).
    public var subtitleStyle = SubtitleStyle() {
        didSet {
            guard subtitleStyle != oldValue else { return }
            engine.setEmbeddedSubtitleStyle(subtitleStyle)
            if subtitleStyle.hidesSoundCues != oldValue.hidesSoundCues { cueCache = nil; updateSubtitleText() }
            pushBurnIn()
        }
    }
    /// Picture in Picture is on: the lines are drawn into the picture (the
    /// overlay can't follow it there). AirPlay does the same on its own
    /// (`snapshot.isExternalPlaybackActive`).
    public var drawsSubtitlesInPicture = false {
        didSet { if drawsSubtitlesInPicture != oldValue { pushBurnIn() } }
    }
    /// The audio and subtitle choices made in this session, applied to every
    /// item it plays next (Up Next, Next Episode, the Episodes list).
    public private(set) var rememberedAudio: TrackChoice?
    public private(set) var rememberedSubtitle: TrackChoice?
    /// Only changes after a viewer's pick. Restores and automatic searches
    /// must never open the prompt for a show preference.
    public private(set) var episodeSubtitlePick: TrackChoice?
    public func clearEpisodeSubtitlePick() { episodeSubtitlePick = nil }
    /// What this profile chose for an item's show before (`ShowTrackMemory`),
    /// asked as each item starts: it wins over the choices carried from the last
    /// item and over the preferred languages, so a new player keeps the show's.
    @ObservationIgnored public var showTrackChoices: ((MediaKey) -> ShowTrackMemory.Entry?)?
    /// A person picked audio or subtitles (or Off) for the item playing: the
    /// app keeps it for the show. Only the part that was picked is passed.
    @ObservationIgnored public var onTrackChosen: ((MediaKey, _ audio: TrackChoice?, _ subtitle: TrackChoice?) -> Void)?
    /// A subtitle file was chosen for the item playing (imported, downloaded,
    /// picked from Search Online): the app keeps it with the title.
    @ObservationIgnored public var onSubtitleFileChosen: ((MediaKey, URL) -> Void)?
    /// Subtitle picks made for the item playing (a track, Off or a file), so
    /// something that finishes later (the automatic search) can tell a person
    /// chose meanwhile and leave their choice alone.
    @ObservationIgnored public private(set) var subtitlePicks = 0
    /// Set while the remembered choices wait for the new item's tracks.
    @ObservationIgnored private var restoreTracksPending = false
    @ObservationIgnored private var savedSeriesSubtitles = false
    /// The play/pause state just asked for, shown until the engine agrees.
    public private(set) var optimisticPlaying: Bool?
    @ObservationIgnored private var optimisticTask: Task<Void, Never>?
    /// Where a seek is headed, shown on the timeline until the engine gets there.
    public private(set) var seekTarget: TimeInterval?
    /// Tells the stream layer (torrents) before AVPlayer/VLC opens a new range:
    /// `committed` on seek / scrub release, false after lingering while scrubbing.
    @ObservationIgnored public var onSeekHint: ((_ url: URL, _ fraction: Double, _ committed: Bool) -> Void)?
    /// Mid-stream recovery (expired debrid link after a long pause, or a dead
    /// torrent swarm): returns a fresh/fallback resource to reopen at the current
    /// playhead, or nil when recovery isn't possible.
    @ObservationIgnored public var onRecoverStream: (@MainActor (_ item: NowPlayingItem, _ failed: PlaybackResource, _ error: PlaybackError) async -> PlaybackResource?)?
    @ObservationIgnored private var scrubHintTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryAttempts = 0
    /// Recoveries in a row before the error is shown: 1 for a fresh link only,
    /// more when the app goes on to other releases (Settings › Playback).
    @ObservationIgnored public var maxRecoveries = 2
    /// This failure's recovery, counting from 1 since playback last ran.
    public var recoveryCount: Int { recoveryAttempts }
    /// True from a failure until recovery has found nothing, or what it found
    /// has opened: the player says it's trying the next release, not that none played.
    public private(set) var isRecovering = false
    /// Which recovery `recoveryTask` is, so one that was cancelled (`end`) and
    /// finishes late can't clear the flags of a newer one.
    @ObservationIgnored private var recoveryID = 0
    /// Set by `beginClosing`: the player is going away, so nothing may start
    /// playing again (a cancelled episode switch, the lock screen, AirPods).
    public private(set) var isClosing = false
    /// When false, an ending episode doesn't count down into the next one (Settings › Playback).
    public var autoplayNext = true

    public var error: PlaybackError? {
        if case .failed(let e) = slowSnapshot.status { return e }
        return nil
    }

    /// Observed: it can be replaced between items (see `engineSwitcher`).
    public private(set) var engine: any PlaybackEngine
    /// Returns a different engine when the next resource needs one (e.g. an MKV
    /// episode after an MP4 one); nil keeps the current engine.
    @ObservationIgnored public var engineSwitcher: (@MainActor (PlaybackResource, any PlaybackEngine) -> (any PlaybackEngine)?)?
    @ObservationIgnored let progress: any ProgressRepository
    /// After each saved position, with whether it's still playing (sync sends it to other devices).
    @ObservationIgnored public var onProgressSaved: (@MainActor (_ playing: Bool) -> Void)?
    @ObservationIgnored let policy: ProgressPolicy
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored let deviceID: String?
    @ObservationIgnored let subtitleLoader: SubtitleLoader
    @ObservationIgnored let nextProvider: NextItemProvider?
    @ObservationIgnored let upNextCountdown: Int
    @ObservationIgnored let saveInterval: TimeInterval

    @ObservationIgnored private var resource: PlaybackResource?
    @ObservationIgnored private var externalByID: [String: ExternalSubtitle] = [:]
    @ObservationIgnored private var timeline: SubtitleTimeline?
    @ObservationIgnored private var secondaryTimeline: SubtitleTimeline?
    @ObservationIgnored private var secondaryTask: Task<Void, Never>?
    /// Lines of tracks Bluebox is writing from the soundtrack while it plays
    /// (generated subtitles), by track id: they grow as they're written, so
    /// they're held here rather than read from a file.
    @ObservationIgnored private var liveCues: [String: SubtitleTimeline] = [:]
    /// The subtitle choice before C turned subtitles off, for turning them back on.
    @ObservationIgnored private var subtitleBeforeOff: SubtitleSelection?
    /// The lines of the selected track as shown (sound cues out when hidden), kept until they change.
    @ObservationIgnored private var cueCache: (key: CueKey, cues: [SubtitleCue])?
    private struct CueKey: Equatable { let selection: SubtitleSelection; let count: Int; let first: SubtitleCue?; let last: SubtitleCue?; let hides: Bool }
    @ObservationIgnored private var lastBurnIn: SubtitleBurnIn?
    /// The preferred language matched only a file from the torrent while the
    /// video's own tracks weren't known yet: decided once they are.
    @ObservationIgnored private var torrentPickPending = false
    /// The second line's language found no file and the video's own tracks
    /// weren't known yet: looked for among them once they are.
    @ObservationIgnored private var secondPickPending = false
    /// Turn On depends on the audio or the video's own tracks, not known yet.
    @ObservationIgnored private var rulePickPending = false
    /// What Turn On decided for this item (nil: nothing decided by it).
    @ObservationIgnored public private(set) var ruleDecision: SubtitleTurnOnRule.Decision?
    /// The first point of a two-point sync, waiting for the second.
    public private(set) var pendingSyncPoint: (cue: TimeInterval, heard: TimeInterval)?
    @ObservationIgnored private var lastSavedPosition: TimeInterval?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var upNextTask: Task<Void, Never>?
    /// What the provider returned for the Up Next card, reused when it plays.
    @ObservationIgnored private var upNextResource: (NowPlayingItem, PlaybackResource)?
    /// Called after any item starts (first play, Up Next, Next Episode), so the
    /// app can apply its playback defaults (speed, audio language, subtitle delay).
    @ObservationIgnored public var onItemStarted: (@MainActor (NowPlayingItem) async -> Void)?
    /// Called as any item begins opening, before it loads: what the app keeps
    /// per title (the releases tried) is cleared here for a different one, as
    /// a failure while opening already needs it.
    @ObservationIgnored public var onItemOpening: (@MainActor (NowPlayingItem) -> Void)?
    /// Play, pause, seek and speed as they're asked for here (Watch Together
    /// passes them on to the room). Told before the engine is.
    @ObservationIgnored public var onTransport: (@MainActor (PlayerTransportEvent) -> Void)?
    /// Called once per item about `nearEndFraction` of the way through, so the
    /// app can pick the next episode's release in the background.
    @ObservationIgnored public var onNearEnd: (@MainActor (MediaKey) -> Void)?
    @ObservationIgnored private var nearEndNoted = false
    public static let nearEndFraction = 0.85
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    /// Where subtitle timing fixes are kept between plays, per video and
    /// subtitle track (the app's preferences). Nil keeps them for this play only.
    @ObservationIgnored public var subtitleTimings: SubtitleTimingMemory?
    /// Settings' default delay: each item starts with it, and so does a track
    /// with no timing of its own saved.
    @ObservationIgnored public var defaultSubtitleDelay: TimeInterval = 0
    /// The track `subtitleOffset` belongs to (`timingKey`); nil while it's
    /// still the default no track has claimed.
    @ObservationIgnored private var offsetTrack: String?
    /// The playhead for subtitle files, between the engine's updates.
    @ObservationIgnored private var subtitleClock = PlayheadClock()
    /// Wakes at the next line change, so lines keep their times at any speed.
    @ObservationIgnored private var cueWake: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var looping = false
    /// True while `start` swaps items: the old engine may still report positions, which
    /// mustn't be saved under the new item.
    @ObservationIgnored private var isStarting = false
    /// Bumped by every `start` and by `end`: a start that is still opening when
    /// the player closes (or another item starts) sees it and stands down,
    /// rather than loading and playing with nothing on screen.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var traceID = DiagnosticTrail.operation()
    @ObservationIgnored private var stateSince = ContinuousClock.now

    public init(
        engine: any PlaybackEngine, progress: any ProgressRepository, policy: ProgressPolicy = .standard,
        deviceID: String? = nil, subtitleLoader: SubtitleLoader = SubtitleLoader(),
        nextProvider: NextItemProvider? = nil, upNextCountdown: Int = 10, saveInterval: TimeInterval = 10,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.engine = engine; self.progress = progress; self.policy = policy; self.deviceID = deviceID
        self.subtitleLoader = subtitleLoader; self.nextProvider = nextProvider
        self.upNextCountdown = upNextCountdown; self.saveInterval = saveInterval; self.now = now
        engine.onChange = { [weak self] s in self?.engineChanged(s) }
        engine.setEmbeddedSubtitleStyle(subtitleStyle)
    }

    // MARK: Lifecycle

    /// Loads and starts playback, resuming from saved progress when appropriate.
    /// - Parameter startAt: an explicit position (Handoff) that wins over `resume`
    ///   and saved progress.
    public func start(_ item: NowPlayingItem, resource: PlaybackResource, resume: Bool = true,
                      startAt explicitStart: TimeInterval? = nil, autoplay: Bool = true) async {
        generation &+= 1
        let mine = generation
        await persistProgress()
        guard generation == mine else { return }
        cancelUpNext()
        isStarting = true
        isClosing = false  // asked to play again: this start is wanted
        defer { if generation == mine { isStarting = false } }
        engine.pause()
        let changedItem = self.item?.key != item.key
        self.item = item
        episodeSubtitlePick = nil
        savedSeriesSubtitles = false
        if changedItem, showTrackChoices != nil {
            rememberedSubtitle = nil
            rememberedAudio = nil
        }
        failedPosition = nil
        pendingStart = nil
        self.resource = resource
        onItemOpening?(item)
        events.reset()
        events.record("Opened", detail: (resource.variant.container ?? resource.url.pathExtension).uppercased(), position: 0, at: now())
        lastSavedPosition = nil
        nearEndNoted = false
        timeline = nil; subtitleText = nil; subtitleClock.reset(); subtitleError = nil; subtitleSelection = .off
        secondaryTimeline = nil; secondarySubtitleID = nil; secondarySubtitleText = nil; pendingSyncPoint = nil
        liveCues = [:]
        subtitleBeforeOff = nil; cueCache = nil; torrentPickPending = false; secondPickPending = false; rulePickPending = false; ruleDecision = nil; lastBurnIn = nil
        subtitlePicks = 0
        // Timing fixes belong to one file: the next episode starts at Settings'
        // default delay, or at the timing saved for its track once one is chosen.
        subtitleOffset = SubtitleOffset(seconds: defaultSubtitleDelay)
        offsetTrack = nil
        loopStart = nil; loopEnd = nil
        isScrubbing = false; resumesAfterScrub = false
        videoFraming = VideoFraming()
        externalByID = Dictionary(resource.externalSubtitles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        externalSubtitles = resource.externalSubtitles.map {
            MediaTrack(id: $0.id, kind: .subtitle, label: $0.label, languageCode: $0.languageCode, isExternal: true,
                       format: $0.format.isEmpty ? nil : $0.format.uppercased())
        }

        if let replacement = engineSwitcher?(resource, engine) { replaceEngine(with: replacement) }
        traceID = DiagnosticTrail.operation()
        stateSince = .now
        DiagnosticTrail.shared.record(.playback, .open, .started, operation: traceID)
        events.record("Engine", detail: engine.diagnostics().engine, position: 0, at: now())

        let saved = resume && explicitStart == nil ? (try? await progress.progress(for: item.key)) ?? nil : nil
        guard generation == mine else { return }
        let startAt = explicitStart.flatMap { $0 > 0 ? $0 : nil } ?? policy.resumePosition(for: saved)
        do {
            try await engine.load(resource, startAt: startAt)
        } catch {
            if generation == mine {
                DiagnosticTrail.shared.record(.playback, .open, Self.diagnosis(error), operation: traceID, since: stateSince)
            }
            // The engine published .failed while `isStarting` hid it from
            // `engineChanged`: recover here, or a fallback that fails to open
            // would end "Try the Next Release" after one go.
            guard generation == mine else { return }
            isStarting = false
            if case .failed(let err) = snapshot.status { recover(from: err, resumeAt: startAt ?? 0) }
            return
        }
        // Closed (or replaced) while it opened: nothing may play now.
        guard generation == mine else {
            if self.resource == nil { engine.stop() }
            return
        }
        lastSavedPosition = startAt ?? 0
        pendingStart = snapshot.position > 0 ? nil : startAt
        pushSubtitleDelay()
        engine.setVolume(volume, muted: isMuted)
        engine.setAudioDelay(audioDelay)
        if let kept = showTrackChoices?(item.key) {
            if let audio = kept.audio { rememberedAudio = audio }
            if let subtitle = kept.subtitle { rememberedSubtitle = subtitle }
            savedSeriesSubtitles = item.key.seriesKey != nil && kept.subtitleDecision == .saved
        }
        applyPreferredSubtitle()
        restoreTracksPending = rememberedAudio != nil || rememberedSubtitle != nil
        restoreRememberedTracks()
        if autoplay { engine.play() }
        // Every item, including Up Next and Next Episode, gets the app's playback defaults.
        await onItemStarted?(item)
    }

    private func replaceEngine(with replacement: any PlaybackEngine) {
        let rate = engine.snapshot.rate
        engine.onChange = nil
        engine.stop()
        engine = replacement
        engine.onChange = { [weak self] s in self?.engineChanged(s) }
        if item != nil, !isStarting { events.record("Switched engine", detail: replacement.diagnostics().engine, position: snapshot.position, at: now()) }
        engine.setRate(rate)
        engine.setVideoAdjustments(videoAdjustments)
        engine.setAudioEffects(audioEffects)
        engine.setEmbeddedSubtitleStyle(subtitleStyle)
        pushSubtitleDelay()
        engine.setVolume(volume, muted: isMuted)
        engine.setAudioDelay(audioDelay)
        lastBurnIn = nil
        engineChanged(engine.snapshot)
    }

    /// Saves progress and releases the engine.
    /// The player is going away: silent at once, and a start still opening
    /// stands down. (`end` does this too; call it first when there's other
    /// work to await before `end`.)
    public func beginClosing() {
        generation &+= 1
        isStarting = false
        isClosing = true
        cancelSwitch()
        // The countdown would start the next episode behind the closing player.
        cancelUpNext()
        engine.pause()
    }

    public func end() async {
        beginClosing()
        scrubHintTask?.cancel(); scrubHintTask = nil
        recoveryTask?.cancel(); recoveryTask = nil
        recoveryID &+= 1; isRecovering = false
        subtitleTask?.cancel()
        secondaryTask?.cancel()
        cueWake?.cancel(); cueWake = nil
        sleepTask?.cancel(); sleepTimer = .off
        await persistProgress()
        engine.stop()
        item = nil
        resource = nil
    }

    // MARK: Transport

    /// Flips at once on screen; the engine catches up (VLC can take a moment).
    public func togglePlayPause() {
        // Closing: a lock-screen or AirPods play mustn't start it again.
        guard !isClosing else { return }
        let play = !appearsPlaying
        onTransport?(play ? .play(at: displayPosition) : .pause(at: displayPosition))
        setOptimistic(play)
        if play { engine.play() } else { engine.pause() }
    }

    private func setOptimistic(_ playing: Bool?) {
        optimisticTask?.cancel()
        optimisticPlaying = playing
        guard playing != nil else { return }
        // Never stuck: after a couple of seconds the engine's word is final.
        optimisticTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.optimisticPlaying = nil
        }
    }

    public func seek(to seconds: TimeInterval) async {
        await seek(to: seconds, announce: true)
    }

    private func seek(to seconds: TimeInterval, announce: Bool) async {
        cancelUpNext()
        let target = max(0, snapshot.duration.map { min(seconds, max($0 - 0.5, 0)) } ?? seconds)
        if announce { onTransport?(.seek(to: target, playing: appearsPlaying)) }
        events.record("Seeked", detail: "\(PlaybackEventLog.clock(displayPosition)) → \(PlaybackEventLog.clock(target))",
                      position: target, at: now())
        seekTarget = target
        pendingStart = nil
        subtitleClock.reset()
        if let url = currentResource?.url, let duration = snapshot.duration, duration > 0 {
            onSeekHint?(url, target / duration, true)
        }
        await engine.seek(to: target)
        if seekTarget == target { seekTarget = nil }
        updateSubtitleText()
        await persistProgress()
    }

    /// The position to show: where a seek is going, or where playback is.
    public var displayPosition: TimeInterval { seekTarget ?? position }

    // Engines can reset their clock to zero while opening a bad file.
    // A second release or Retry still starts where the viewer left off.
    private var failedPosition: TimeInterval?
    // Some engines return from load before applying the initial seek. An
    // explicit seek back to zero must still win over that starting time.
    private var pendingStart: TimeInterval?
    public var releasePosition: TimeInterval { failedPosition ?? pendingStart ?? displayPosition }

    /// True while the user drags the timeline. Playback pauses underneath and
    /// resumes on release if it was playing.
    public private(set) var isScrubbing = false
    /// Whether playback resumes when the current scrub ends.
    public private(set) var resumesAfterScrub = false

    /// What the play/pause button should show: during a scrub, the state the
    /// player returns to, so the glyph doesn't flicker.
    public var appearsPlaying: Bool { isScrubbing ? resumesAfterScrub : (optimisticPlaying ?? slowSnapshot.status.isActive) }

    /// Live preview while dragging the timeline: fast, approximate seeks.
    public func scrub(to seconds: TimeInterval) {
        if !isScrubbing {
            isScrubbing = true
            cancelUpNext()
            resumesAfterScrub = snapshot.status.isActive
            if resumesAfterScrub { engine.pause() }
        }
        engine.scrub(to: seconds)
        scrubHintTask?.cancel()
        if let url = currentResource?.url, let duration = snapshot.duration, duration > 0 {
            let fraction = max(0, min(1, seconds / duration))
            scrubHintTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                self?.onSeekHint?(url, fraction, false)
            }
        }
    }

    /// Ends a scrub with one exact seek, then resumes if it was playing.
    public func endScrub(at seconds: TimeInterval) async {
        scrubHintTask?.cancel(); scrubHintTask = nil
        let resume = isScrubbing ? resumesAfterScrub : snapshot.status.isActive
        isScrubbing = false
        resumesAfterScrub = false
        onTransport?(.seek(to: max(0, seconds), playing: resume))
        await seek(to: seconds, announce: false)
        if resume, !isScrubbing, !isClosing { engine.play() }
    }

    /// Taps in quick succession add up (from where the last one was headed).
    public func skip(by delta: TimeInterval) async {
        await seek(to: displayPosition + delta)
    }

    /// The speed last set in this session: the next episode keeps it.
    public private(set) var chosenRate: Float?
    public func setRate(_ rate: Float) {
        onTransport?(.rate(rate))
        if rate != snapshot.rate { events.record("Speed", detail: Self.rateLabel(rate), position: snapshot.position, at: now()) }
        chosenRate = rate; engine.setRate(rate)
    }

    public func setVolume(_ volume: Float) {
        self.volume = min(max(volume.isFinite ? volume : 1, 0), 1)
        if self.volume > 0 { isMuted = false }
        engine.setVolume(self.volume, muted: isMuted)
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        // Unmuting at zero would stay silent: come back at a usable level.
        if !muted, volume < 0.05 { volume = 0.5 }
        engine.setVolume(volume, muted: isMuted)
    }

    public var supportsAudioDelay: Bool { engine.supportsAudioDelay }

    /// Audio delay in 1 ms resolution, within ±5 s.
    public func setAudioDelay(_ seconds: TimeInterval) {
        audioDelay = min(max(((seconds.isFinite ? seconds : 0) * 1000).rounded() / 1000, -5), 5)
        engine.setAudioDelay(audioDelay)
    }

    /// - Parameter remember: a person chose it: keep the language for the next items.
    public func selectAudio(_ id: String?, remember: Bool = true) {
        if id != snapshot.selectedAudioID {
            events.record("Audio track", detail: snapshot.audioTracks.first { $0.id == id }?.label, position: snapshot.position, at: now())
        }
        engine.selectAudio(id)
        if let id { audioChanged(to: id) }
        if remember, let id, let t = snapshot.audioTracks.first(where: { $0.id == id }) {
            let choice = TrackChoice(t, index: snapshot.audioTracks.firstIndex(of: t))
            rememberedAudio = choice
            restoreTracksPending = false
            if let key = item?.key { onTrackChosen?(key, choice, nil) }
        }
    }

    // MARK: Tools

    public func setAudioEffects(_ e: AudioEffects) {
        audioEffects = e
        engine.setAudioEffects(e)
    }

    /// "1×", "1.25×", for the timeline.
    public nonisolated static func rateLabel(_ rate: Float) -> String {
        let r = (Double(rate) * 100).rounded() / 100
        return r == r.rounded() ? "\(Int(r))×" : "\(r)×"
    }

    /// What's loaded now (for preview thumbnails and Handoff). Not observed.
    public var currentResource: PlaybackResource? { resource }

    public func setVideoAdjustments(_ a: VideoAdjustments) {
        videoAdjustments = a
        engine.setVideoAdjustments(a)
    }

    public func stepFrame(by count: Int) {
        cancelUpNext()
        engine.stepFrame(by: count)
    }

    public func captureFrame() async -> CGImage? { await engine.captureFrame() }

    /// First press sets A, second sets B (after A), third clears.
    public func cycleLoop() {
        let now = snapshot.position
        if loopStart == nil { loopStart = now }
        else if loopEnd == nil, now > (loopStart ?? 0) + 0.5 { loopEnd = now }
        else { loopStart = nil; loopEnd = nil }
    }

    public func clearLoop() { loopStart = nil; loopEnd = nil }

    public var currentChapterIndex: Int? {
        let now = position
        return slowSnapshot.chapters.lastIndex { $0.start <= now + 0.5 }
    }

    public func jumpToChapter(offset: Int) async {
        let chapters = snapshot.chapters
        guard !chapters.isEmpty else { return }
        let current = currentChapterIndex ?? -1
        // "Previous" within the first few seconds of a chapter goes to the one before.
        var target = current + offset
        if offset < 0, let i = currentChapterIndex, snapshot.position - chapters[i].start > 3 { target = i }
        guard chapters.indices.contains(target) else { return }
        await seek(to: chapters[target].start)
    }

    public func setSleepTimer(_ timer: SleepTimer) {
        sleepTask?.cancel(); sleepTask = nil
        sleepTimer = timer
        guard case .at(let date) = timer else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.engine.pause()
            self.sleepTimer = .off
        }
    }

    // MARK: Subtitles

    public var allSubtitleTracks: [MediaTrack] { slowSnapshot.embeddedSubtitles + externalSubtitles }

    /// C: subtitles off, and back on to the track that was on.
    /// Returns the selection now in force.
    @discardableResult
    public func toggleSubtitles() -> SubtitleSelection {
        if subtitleSelection != .off {
            subtitleBeforeOff = subtitleSelection
            selectSubtitle(.off)
        } else {
            let all = allSubtitleTracks
            let back = subtitleBeforeOff.flatMap { s -> SubtitleSelection? in
                switch s {
                case .off: nil
                case .embedded(let id), .external(let id): all.contains { $0.id == id } ? s : nil
                }
            }
            // Never turned on here: the preferred language, else the first track.
            let fallback: SubtitleSelection? = {
                let lang = subtitleStyle.preferredLanguage
                if let lang, let t = TrackChoice(languageCode: lang).best(in: all) { return t.isExternal ? .external(t.id) : .embedded(t.id) }
                return all.first.map { $0.isExternal ? .external($0.id) : .embedded($0.id) }
            }()
            if let next = back ?? fallback { selectSubtitle(next) }
        }
        return subtitleSelection
    }

    /// Every line of the main subtitle track, on the subtitle file's clock
    /// (`subtitleOffset` turns that into the video's), with sound cues left
    /// out when they're hidden. A file's lines are all known; an embedded
    /// track's only as far as the engine has read or shown them.
    public var subtitleCues: [SubtitleCue] {
        let raw: [SubtitleCue]
        switch subtitleSelection {
        case .off: return []
        case .external: raw = timeline?.cues ?? []
        case .embedded: raw = engine.embeddedSubtitleCues()
        }
        let key = CueKey(selection: subtitleSelection, count: raw.count, first: raw.first, last: raw.last, hides: subtitleStyle.hidesSoundCues)
        if let cache = cueCache, cache.key == key { return cache.cues }
        let cues = subtitleStyle.hidesSoundCues ? SoundCues.strip(raw) : raw
        cueCache = (key, cues)
        return cues
    }

    /// True when every line of the main track is known (a file), not just those read so far.
    public var knowsAllSubtitleCues: Bool {
        if case .external = subtitleSelection { return timeline != nil }
        return false
    }

    /// ⇧← and ⇧→: the start of the previous line (replaying the one just
    /// heard), or of the next. Returns false when there's no line to go to.
    @discardableResult
    public func jumpToLine(next: Bool) async -> Bool {
        let cues = subtitleCues
        let now = displayPosition
        guard let target = next ? SubtitleLines.next(cues, at: now, offset: subtitleOffset)
                                : SubtitleLines.previous(cues, at: now, offset: subtitleOffset) else { return false }
        await seek(to: target)
        return true
    }

    /// Plays from a line (the Lines page).
    public func jump(to cue: SubtitleCue) async {
        await seek(to: max(0, subtitleOffset.playerTime(forCueTime: cue.start) - SubtitleLines.lead))
    }

    /// Sets the timing in one go (Sync to the Audio).
    public func applySubtitleOffset(_ offset: SubtitleOffset) {
        pendingSyncPoint = nil
        subtitleOffset = offset
        saveSubtitleTiming()
        pushSubtitleDelay()
        updateSubtitleText()
    }

    /// The name the timing of a track is saved under for this item: a file
    /// by its ID, a track in the video by the video's file too (track 2 of
    /// another release of the same film is another track).
    func timingKey(_ selection: SubtitleSelection) -> String? {
        switch selection {
        case .off: nil
        case .external(let id): "file:\(id)"
        case .embedded(let id): "track:\(resource?.url.lastPathComponent ?? "")#\(id)"
        }
    }

    /// A track chosen: its saved timing, else (when the timing in use is
    /// another track's fix) Settings' default. Before, the last track's
    /// delay carried over to a file timed quite differently.
    private func adoptSubtitleTiming(for selection: SubtitleSelection) {
        guard let track = timingKey(selection), track != offsetTrack else { return }
        let saved = item.flatMap { subtitleTimings?.load($0.key, track) }
        if let saved {
            subtitleOffset = saved
        } else if offsetTrack != nil {
            subtitleOffset = SubtitleOffset(seconds: defaultSubtitleDelay)
        }
        if saved != nil || offsetTrack != nil { pendingSyncPoint = nil; pushSubtitleDelay() }
        offsetTrack = track
    }

    /// Keeps the timing in use for this item and track; the default is kept as nothing.
    private func saveSubtitleTiming() {
        guard let key = item?.key, let track = timingKey(subtitleSelection) else { return }
        offsetTrack = track
        let isDefault = subtitleOffset == SubtitleOffset(seconds: defaultSubtitleDelay)
        subtitleTimings?.save(key, track, isDefault ? nil : subtitleOffset)
    }

    /// - Parameter remember: a person chose it: keep the language (or Off) for the next items.
    public func selectSubtitle(_ selection: SubtitleSelection, remember: Bool = true) {
        if remember {
            var chosen: TrackChoice?
            switch selection {
            case .off: chosen = .off
            case .embedded(let id), .external(let id):
                let all = allSubtitleTracks
                if let t = all.first(where: { $0.id == id }) { chosen = TrackChoice(t, index: all.firstIndex(of: t)) }
            }
            if let chosen { rememberedSubtitle = chosen }
            episodeSubtitlePick = item?.key.seriesKey != nil ? chosen?.seriesRule : nil
            savedSeriesSubtitles = false
            subtitlePicks += 1
            restoreTracksPending = false
            if let key = item?.key, let chosen { onTrackChosen?(key, nil, chosen) }
        }
        subtitleTask?.cancel()
        subtitleError = nil
        if selection != subtitleSelection {
            let label: String? = switch selection {
            case .off: "Off"
            case .embedded(let id), .external(let id): allSubtitleTracks.first { $0.id == id }?.label
            }
            events.record("Subtitles", detail: label, position: snapshot.position, at: now())
        }
        subtitleSelection = selection
        adoptSubtitleTiming(for: selection)
        switch selection {
        case .off:
            engine.selectEmbeddedSubtitle(nil)
            timeline = nil
        case .embedded(let id):
            timeline = nil
            engine.selectEmbeddedSubtitle(id)
        case .external(let id):
            engine.selectEmbeddedSubtitle(nil)
            timeline = nil
            if let live = liveCues[id] { timeline = live; break }
            guard let sub = externalByID[id] else { return }
            let loader = subtitleLoader
            subtitleTask = Task { [weak self] in
                do {
                    let t = try await loader.load(sub.url, format: SubtitleFormat(fileExtension: sub.format))
                    guard !Task.isCancelled, let self, self.subtitleSelection == selection else { return }
                    self.timeline = t
                    self.updateSubtitleText()
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.subtitleError = (error as? LocalizedError)?.errorDescription ?? "Subtitles couldn't be loaded."
                    self.events.record("Subtitles failed", detail: self.subtitleError, kind: .error, position: self.snapshot.position, at: self.now())
                    self.subtitleSelection = .off
                }
            }
        }
        updateSubtitleText()
    }

    /// The last lines Hide Sound Cues cleaned: this runs on every engine tick,
    /// and the line on screen is the same one for seconds at a time.
    @ObservationIgnored private var strippedLines: [(raw: String, clean: String?)] = []

    private func strippingSoundCues(_ text: String) -> String? {
        if let hit = strippedLines.first(where: { $0.raw == text }) { return hit.clean }
        let clean = SoundCues.strip(text)
        // Two are kept: the main line and the second subtitles' line.
        strippedLines = [(text, clean)] + strippedLines.prefix(1)
        return clean
    }

    /// "Movie.2019.en" reads as "English - Movie.2019", so it sorts and groups with English.
    nonisolated static func importLabel(_ name: String) -> String {
        guard let code = languageCode(inFileName: name),
              let language = Locale.current.localizedString(forLanguageCode: code) else { return name }
        return "\(language) - \(name.split(separator: ".").dropLast().joined(separator: "."))"
    }

    /// "Movie.2019.en" → "en": the language tag subtitle files carry before the extension.
    nonisolated static func languageCode(inFileName name: String) -> String? {
        let parts = name.split(separator: ".")
        guard parts.count > 1, let last = parts.last.map(String.init), (2...3).contains(last.count),
              last.allSatisfy(\.isLetter) else { return nil }
        let code = TrackChoice.normalized(last)
        guard code.count == 2, Locale(identifier: "en").localizedString(forLanguageCode: code) != nil else { return nil }
        return code
    }

    /// Adds a user-imported subtitle file and selects it.
    /// - Parameters:
    ///   - kept: the title's kept file being put back (`onSubtitleFileChosen`
    ///     isn't told, and it doesn't count as a pick made now).
    ///   - select: false adds it to the list only.
    public func importSubtitle(_ url: URL, kept: Bool = false, select: Bool = true, picked: TrackChoice? = nil) {
        let ext = url.pathExtension.lowercased()
        // The picker offers every file, so one that isn't subtitles is turned away
        // here, before it joins the track list and switches off what's showing.
        guard SubtitleFormat(fileExtension: ext) != nil else {
            subtitleError = SubtitleError.unsupportedFormat(ext).errorDescription
            events.record("Subtitles failed", detail: subtitleError, kind: .error, position: snapshot.position, at: now())
            return
        }
        // The whole path: two downloads can share a file name in different folders.
        let sub = ExternalSubtitle(id: "import-\(url.standardizedFileURL.path)", url: url,
                                   languageCode: Self.languageCode(inFileName: url.deletingPathExtension().lastPathComponent),
                                   label: Self.importLabel(url.deletingPathExtension().lastPathComponent), format: ext)
        externalByID[sub.id] = sub
        if !externalSubtitles.contains(where: { $0.id == sub.id }) {
            externalSubtitles.append(MediaTrack(id: sub.id, kind: .subtitle, label: sub.label, languageCode: sub.languageCode, isExternal: true,
                                                format: ext.isEmpty ? nil : ext.uppercased()))
        }
        guard select else { return }
        // A file picked now wins over the choice carried from the last episode.
        restoreTracksPending = false
        savedSeriesSubtitles = false
        if !kept {
            subtitlePicks += 1
            episodeSubtitlePick = item?.key.seriesKey != nil ? picked?.seriesRule : nil
            if let key = item?.key { onSubtitleFileChosen?(key, url) }
        }
        // A file for this video only: what's remembered for the next ones stays as it was.
        selectSubtitle(.external(sub.id), remember: false)
    }

    /// Adds a track to the list without turning it on (generated subtitles
    /// saved from an earlier viewing). With `cues`, its lines are held in
    /// memory and can grow (`updateLiveSubtitle`); without, they're read
    /// from `sub.url` when it's chosen, like any file.
    public func addSubtitleTrack(_ sub: ExternalSubtitle, cues: [SubtitleCue]? = nil) {
        externalByID[sub.id] = sub
        if let cues { liveCues[sub.id] = SubtitleTimeline(cues: cues) }
        if !externalSubtitles.contains(where: { $0.id == sub.id }) {
            externalSubtitles.append(MediaTrack(id: sub.id, kind: .subtitle, label: sub.label, languageCode: sub.languageCode, isExternal: true,
                                                format: sub.format.isEmpty ? nil : sub.format.uppercased()))
        }
    }

    /// New lines for a track being written while it plays: shown at once if
    /// it's on, as the main or the second line.
    public func updateLiveSubtitle(id: String, cues: [SubtitleCue]) {
        let live = SubtitleTimeline(cues: cues)
        liveCues[id] = live
        if subtitleSelection == .external(id) {
            timeline = live
            cueCache = nil
            updateSubtitleText()
        }
        if secondarySubtitleID == id {
            secondaryTimeline = live
            updateSubtitleText()
        }
    }

    /// Timing applies to subtitle files (external tracks), and to embedded
    /// tracks where the engine can delay them (VLC's, and AVPlayer's text
    /// tracks, which Bluebox draws and holds back).
    public var canAdjustSubtitleTiming: Bool {
        switch subtitleSelection {
        case .external: true
        // VLC delays the tracks it draws itself (spu-delay) and the text it hands over.
        case .embedded: slowSnapshot.drawsEmbeddedSubtitles || slowSnapshot.delaysEmbeddedSubtitles
        case .off: false
        }
    }

    /// "Sync to a line", drift and frame-rate fixes need the lines themselves:
    /// files, and embedded text tracks Bluebox draws where the engine applies
    /// the speed too (VLC's MKV text tracks). Before, a drift fix on those
    /// moved only the delay.
    public var canRetimeSubtitleLines: Bool {
        switch subtitleSelection {
        case .external: return true
        case .embedded(let id):
            return slowSnapshot.scalesEmbeddedSubtitles && slowSnapshot.embeddedSubtitles.contains { $0.id == id && $0.drawnByBluebox }
        case .off: return false
        }
    }

    /// The timing to the engine, for the embedded tracks: the delay, and the
    /// speed for those Bluebox draws (VLC's MKV text tracks).
    private func pushSubtitleDelay() {
        engine.setEmbeddedSubtitleDelay(subtitleOffset.seconds)
        engine.setEmbeddedSubtitleScale(subtitleOffset.scale)
    }

    /// Shows a second track alongside the main one: a file, or an embedded track the engine hands over (nil turns it off).
    public func selectSecondarySubtitle(_ id: String?) {
        secondPickPending = false
        secondaryTask?.cancel()
        secondaryTimeline = nil; secondarySubtitleText = nil
        secondarySubtitleID = id
        // An embedded text track the engine hands over (VLC with MKV) works as a second line too.
        let embedded = id.flatMap { id in snapshot.embeddedSubtitles.first { $0.id == id && $0.drawnByBluebox } }
        engine.selectSecondaryEmbeddedSubtitle(embedded?.id)
        if embedded != nil { updateSubtitleText(); return }
        if let id, let live = liveCues[id] { secondaryTimeline = live; updateSubtitleText(); return }
        guard let id, let sub = externalByID[id] else { secondarySubtitleID = nil; return }
        let loader = subtitleLoader
        secondaryTask = Task { [weak self] in
            guard let t = try? await loader.load(sub.url, format: SubtitleFormat(fileExtension: sub.format)),
                  !Task.isCancelled, let self, self.secondarySubtitleID == id else { return }
            self.secondaryTimeline = t
            self.updateSubtitleText()
        }
    }

    public func setSubtitleSpeed(_ scale: Double) {
        subtitleOffset.setScale(scale)
        saveSubtitleTiming()
        pushSubtitleDelay()
        updateSubtitleText()
    }

    public func convertSubtitleFrameRate(subtitleFPS: Double, videoFPS: Double) {
        subtitleOffset.convertFrameRate(subtitleFPS: subtitleFPS, videoFPS: videoFPS)
        saveSubtitleTiming()
        pushSubtitleDelay()
        updateSubtitleText()
    }

    /// Lines around now, for "sync this line": a file's, or an embedded track's as far as it's read.
    public var nearbyCues: [SubtitleCue] {
        if let timeline { return timeline.cues(near: position, offset: subtitleOffset) }
        guard case .embedded = subtitleSelection, canRetimeSubtitleLines else { return [] }
        return SubtitleTimeline(cues: subtitleCues).cues(near: position, offset: subtitleOffset)
    }

    /// The user just heard `cue`: shift timing so it starts now. Calling this
    /// a second time, at least 10 s of video later, also fits the speed.
    public func syncCue(_ cue: SubtitleCue) {
        let heard = snapshot.position
        if let first = pendingSyncPoint, subtitleOffset.align(first, (cue: cue.start, heard: heard)) {
            pendingSyncPoint = nil
        } else {
            subtitleOffset.align(cueStart: cue.start, to: heard)
            pendingSyncPoint = (cue: cue.start, heard: heard)
        }
        saveSubtitleTiming()
        pushSubtitleDelay()
        updateSubtitleText()
    }

    public func clearPendingSync() { pendingSyncPoint = nil }

    public func nudgeSubtitles(by delta: TimeInterval) {
        subtitleOffset.nudge(by: delta)
        saveSubtitleTiming()
        pushSubtitleDelay()
        updateSubtitleText()
    }

    public func resetSubtitleOffset() {
        pendingSyncPoint = nil
        subtitleOffset.reset()
        saveSubtitleTiming()
        pushSubtitleDelay()
        updateSubtitleText()
    }

    private func applyPreferredSubtitle() {
        let lang = subtitleStyle.preferredLanguage
        ruleDecision = nil
        if rememberedSubtitle == nil, let lang { applyTurnOnRule(lang) }
        // The second line follows its setting on every item, even after a manual pick of the first.
        if let second = subtitleStyle.secondaryLanguage, second != lang {
            secondPickPending = true
            resolveSecondLine()
        }
    }

    /// The language of the audio track `id` (the playing one when nil), and
    /// whether the video's tracks are known yet.
    private func audioLanguage(_ id: String? = nil) -> (language: String?, known: Bool) {
        let s = snapshot
        let known = !s.audioTracks.isEmpty || !s.embeddedSubtitles.isEmpty || s.status == .playing
        guard let t = s.audioTracks.first(where: { $0.id == (id ?? s.selectedAudioID) }) else { return (nil, known) }
        return (TrackLabel.parse(t.label, languageCode: t.languageCode).languageCode ?? t.languageCode, known)
    }

    /// Turns on the preferred language as Settings › Language › Turn On asks:
    /// always, only with audio in another language (else just a Forced track),
    /// or Forced only. Waits for the video's tracks when the answer depends on them.
    private func applyTurnOnRule(_ lang: String, audioID: String? = nil) {
        let audio = audioLanguage(audioID)
        var decision = SubtitleTurnOnRule.decision(subtitleStyle.turnsOn, preferred: lang, audioLanguage: audio.language, audioKnown: audio.known)
        // A Forced track may be inside the video, which isn't known yet either.
        if decision == .forcedOnly, !audio.known { decision = .waitForAudio }
        ruleDecision = decision
        switch decision {
        case .waitForAudio: rulePickPending = true
        case .forcedOnly: pickForcedSubtitle(lang)
        case .fullTrack: pickPreferredSubtitle(lang)
        }
    }

    /// The Turn On rule waited for the video's tracks: decided once they're known.
    private func resolveRulePick() {
        guard audioLanguage().known else { return }
        rulePickPending = false
        // Someone chose a track meanwhile.
        guard subtitleSelection == .off, rememberedSubtitle == nil, let lang = subtitleStyle.preferredLanguage else { return }
        applyTurnOnRule(lang)
    }

    /// The audio changed (Settings' audio language a moment after the start,
    /// or a pick): with Turn On following the audio, and no subtitle picked by
    /// a person, the subtitles follow it too.
    private func audioChanged(to id: String) {
        guard subtitleStyle.turnsOn == .foreignAudio, rememberedSubtitle == nil, !rulePickPending,
              let lang = subtitleStyle.preferredLanguage, let before = ruleDecision else { return }
        let audio = audioLanguage(id)
        let now = SubtitleTurnOnRule.decision(.foreignAudio, preferred: lang, audioLanguage: audio.language, audioKnown: audio.known)
        guard now != before, now != .waitForAudio else { return }
        torrentPickPending = false
        if subtitleSelection != .off { selectSubtitle(.off, remember: false) }
        applyTurnOnRule(lang, audioID: id)
    }

    /// Only a Forced track in the language: a file that came with the item, the
    /// video's own, then the torrent's.
    private func pickForcedSubtitle(_ lang: String) {
        let choice = TrackChoice(languageCode: lang, details: ["Forced"])
        let files = SubtitleTurnOnRule.forced(externalSubtitles)
        if let t = choice.best(in: files.filter { externalByID[$0.id]?.isFromTorrent != true }) {
            selectSubtitle(.external(t.id), remember: false)
        } else if let t = choice.best(in: SubtitleTurnOnRule.forced(snapshot.embeddedSubtitles)) {
            selectSubtitle(.embedded(t.id), remember: false)
        } else if let t = choice.best(in: files) {
            selectSubtitle(.external(t.id), remember: false)
        }
    }

    /// The full track in the language (`TrackChoice` passes over Forced ones).
    private func pickPreferredSubtitle(_ lang: String) {
        let choice = TrackChoice(languageCode: lang)
        // Files that came with the item (a server's, a folder's) first; the
        // torrent's only when the video has no track in the language.
        let bundled = externalSubtitles.filter { externalByID[$0.id]?.isFromTorrent == true }
        if let t = choice.best(in: externalSubtitles.filter { externalByID[$0.id]?.isFromTorrent != true }) {
            selectSubtitle(.external(t.id), remember: false)
        } else if let t = choice.best(in: snapshot.embeddedSubtitles) {
            selectSubtitle(.embedded(t.id), remember: false)
        } else if let t = choice.best(in: bundled) {
            // The video's tracks may not be known yet: wait for them before deciding.
            if snapshot.embeddedSubtitles.isEmpty, snapshot.audioTracks.isEmpty, snapshot.status != .playing {
                torrentPickPending = true
            } else {
                selectSubtitle(.external(t.id), remember: false)
            }
        }
    }

    /// The second line's language: a file that came with the item, else a text
    /// track inside the video (an MKV's, which the engine hands over) other than
    /// the main one, decided once the video's tracks are known.
    private func resolveSecondLine() {
        guard secondPickPending, let second = subtitleStyle.secondaryLanguage else { secondPickPending = false; return }
        let choice = TrackChoice(languageCode: second)
        let s = snapshot
        let inVideo = s.embeddedSubtitles.filter { $0.drawnByBluebox && subtitleSelection != .embedded($0.id) }
        if let t = choice.best(in: externalSubtitles) ?? choice.best(in: inVideo) {
            selectSecondarySubtitle(t.id)
        } else if !s.embeddedSubtitles.isEmpty || !s.audioTracks.isEmpty || s.status == .playing {
            secondPickPending = false
        }
    }

    /// The torrent's file in the preferred language, once the video's own
    /// tracks are known: picked unless the video has one in that language.
    private func resolveTorrentPick() {
        guard torrentPickPending else { return }
        let s = snapshot
        let known = !s.embeddedSubtitles.isEmpty || !s.audioTracks.isEmpty || s.status == .playing
        guard known else { return }
        torrentPickPending = false
        // Someone chose a track meanwhile.
        guard subtitleSelection == .off, rememberedSubtitle == nil, let lang = subtitleStyle.preferredLanguage else { return }
        let choice = TrackChoice(languageCode: lang)
        if let t = choice.best(in: s.embeddedSubtitles) {
            selectSubtitle(.embedded(t.id), remember: false)
        } else if let t = choice.best(in: externalSubtitles.filter { externalByID[$0.id]?.isFromTorrent == true }) {
            selectSubtitle(.external(t.id), remember: false)
        }
    }

    /// Applies this session's audio and subtitle choices to the item that just
    /// started, once its tracks are known. Called again as tracks arrive.
    private func restoreRememberedTracks() {
        guard restoreTracksPending else { return }
        let s = snapshot
        // Tracks show up once the engine has opened the file.
        let known = !s.audioTracks.isEmpty || !s.embeddedSubtitles.isEmpty
        if let audio = rememberedAudio, !s.audioTracks.isEmpty, let t = audio.best(in: s.audioTracks), t.id != s.selectedAudioID {
            engine.selectAudio(t.id)
        }
        restoreSubtitle()
        if known, s.status == .playing || s.status == .paused { restoreTracksPending = false }
    }

    private func restoreSubtitle() {
        guard let sub = rememberedSubtitle else { return }
        if sub.isOff {
            if subtitleSelection != .off { selectSubtitle(.off, remember: false) }
            return
        }
        let all = snapshot.embeddedSubtitles + externalSubtitles
        // A forced-only or commentary track isn't a substitute for full dialogue.
        let candidates = savedSeriesSubtitles ? all.filter { TrackChoice($0).seriesRule != nil } : all
        guard let t = sub.best(in: candidates) else { return }
        let selection: SubtitleSelection = t.isExternal ? .external(t.id) : .embedded(t.id)
        if selection != subtitleSelection { selectSubtitle(selection, remember: false) }
    }

    /// The second line is an embedded track (its text comes from the engine), not a file.
    private var secondaryIsEmbedded: Bool {
        guard let id = secondarySubtitleID else { return false }
        return externalByID[id] == nil
    }

    private func updateSubtitleText() {
        // Runs on every engine tick: the stored parts, not an assembled `snapshot`.
        let playing = slowSnapshot.status == .playing
        let t = subtitleClock.time(position: position, playing: playing, rate: slowSnapshot.rate)
        var text: String?
        var files: [SubtitleTimeline] = []
        if case .embedded = subtitleSelection { text = embeddedSubtitleText }
        else { text = timeline?.text(at: t, offset: subtitleOffset); files += [timeline].compactMap { $0 } }
        var second = secondaryIsEmbedded ? secondaryEmbeddedSubtitleText
            : secondaryTimeline?.text(at: t, offset: subtitleOffset)
        if !secondaryIsEmbedded, let secondaryTimeline { files.append(secondaryTimeline) }
        scheduleCueWake(files, after: t, playing: playing)
        if subtitleStyle.hidesSoundCues {
            text = text.flatMap(strippingSoundCues)
            second = second.flatMap(strippingSoundCues)
        }
        if text != subtitleText { subtitleText = text }
        if second != secondarySubtitleText { secondarySubtitleText = second }
        pushBurnIn()
    }

    /// The engine reports the position only a few times a second (AVPlayer every
    /// quarter second of the video, so half a second at 2×): without this a line
    /// would come up to that late, and a short one at 4× could be skipped.
    private func scheduleCueWake(_ files: [SubtitleTimeline], after t: TimeInterval, playing: Bool) {
        cueWake?.cancel(); cueWake = nil
        guard playing, let next = files.compactMap({ $0.nextChange(after: t, offset: subtitleOffset) }).min() else { return }
        let wait = (next - t) / Double(max(slowSnapshot.rate, 0.01))
        guard wait < 2 else { return }  // the engine reports again long before
        cueWake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(wait, 0) + 0.002))
            guard !Task.isCancelled else { return }
            self?.updateSubtitleText()
        }
    }

    /// The lines Bluebox draws, handed to the engine to draw into the picture
    /// while Picture in Picture or AirPlay is on. Tracks the engine draws
    /// itself (styled ASS, pictures) are already in the picture.
    private func pushBurnIn() {
        var burnIn: SubtitleBurnIn?
        let s = slowSnapshot
        if drawsSubtitlesInPicture || s.isExternalPlaybackActive {
            var primary = subtitleText
            if case .embedded(let id) = subtitleSelection, s.drawsEmbeddedSubtitles,
               s.embeddedSubtitles.first(where: { $0.id == id })?.drawnByBluebox != true { primary = nil }
            burnIn = SubtitleBurnIn(primary: primary, secondary: secondarySubtitleText, style: subtitleStyle)
        }
        guard burnIn != lastBurnIn else { return }
        lastBurnIn = burnIn
        engine.setSubtitleBurnIn(burnIn)
    }

    // MARK: Up next

    /// Plays the episode the Up Next card shows, with the resource resolved
    /// when the card appeared (the provider isn't asked twice).
    public func playUpNext() async {
        guard let next = upNext?.item else { return }
        let resolved = upNextResource
        cancelUpNext()
        if let resolved, resolved.0 == next {
            await start(resolved.0, resource: resolved.1, resume: true)
            return
        }
        guard let provider = nextProvider, let current = item,
              let (nextItem, res) = await provider(current.key), nextItem == next,
              item == current else { return }  // closed while it was found
        await start(nextItem, resource: res, resume: true)
    }

    /// True while Next Episode is finding the next one. The current episode is
    /// paused meanwhile: resolving can replace the stream it plays from (add-on
    /// torrents run one stream at a time), so it can't keep playing reliably.
    public private(set) var isLoadingNext = false
    /// How long Next Episode (or an episode from the list) may look before the
    /// current one carries on: a source that never answers can't leave the
    /// player paused on "Finding the next episode…".
    @ObservationIgnored public var switchLimit: Duration = .seconds(45)
    /// Bumped whenever a switch gives up without Cancel (nothing found, or too
    /// slow): the player says "Couldn't open that episode".
    public private(set) var switchFailures = 0
    /// The switch under way's answer, taken by whichever comes first: the
    /// episode, Cancel or `switchLimit`.
    @ObservationIgnored private var switchAnswer: CheckedContinuation<(NowPlayingItem, PlaybackResource)?, Never>?
    @ObservationIgnored private var switchWork: Task<Void, Never>?
    @ObservationIgnored private var switchTimer: Task<Void, Never>?
    @ObservationIgnored private var switchCancelled = false
    /// Which switch `switchAnswer` belongs to, so a late answer or limit from
    /// an earlier switch can't settle the one under way.
    @ObservationIgnored private var switchID = 0

    /// Skips straight to the next episode, if one is available. If it can't be
    /// found, the current episode carries on where it was.
    public func playNext() async {
        guard let provider = nextProvider, let current = item else { return }
        await switchItem { await provider(current.key) }
    }

    /// Plays another item (an episode from the list) in this session. The
    /// current one pauses while `resolve` finds it, and carries on if it
    /// can't, if it takes longer than `switchLimit`, or on `cancelSwitch()`.
    public func switchItem(_ resolve: @escaping @MainActor () async -> (NowPlayingItem, PlaybackResource)?) async {
        guard let current = item, !isLoadingNext else { return }
        cancelUpNext()
        let wasPlaying = snapshot.status.isActive
        let position = snapshot.position
        engine.pause()
        isLoadingNext = true
        switchCancelled = false
        switchID &+= 1
        let id = switchID
        defer { isLoadingNext = false }
        let found = await withCheckedContinuation { (answer: CheckedContinuation<(NowPlayingItem, PlaybackResource)?, Never>) in
            switchAnswer = answer
            switchWork = Task { [weak self] in
                let found = await resolve()
                self?.answerSwitch(found, for: id)
            }
            switchTimer = Task { [weak self, limit = switchLimit] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled, let self, self.switchID == id, self.switchAnswer != nil else { return }
                self.switchWork?.cancel()
                self.answerSwitch(nil, for: id)
            }
        }
        switchTimer?.cancel()
        switchTimer = nil
        switchWork = nil
        guard let (next, res) = found, item == current else {
            // Nothing next, too slow or cancelled (or the stream went away while looking): resume in place.
            guard item == current else { return }
            if !switchCancelled { switchFailures &+= 1 }
            if abs(snapshot.position - position) > 1 { await engine.seek(to: position) }
            // Cancelled because the player is closing: it stays paused.
            if wasPlaying, !isClosing { engine.play() }
            return
        }
        await start(next, resource: res, resume: true)
    }

    /// Stops looking for the episode `switchItem` is opening; the current one
    /// carries on where it was.
    public func cancelSwitch() {
        guard isLoadingNext, switchAnswer != nil else { return }
        switchCancelled = true
        switchWork?.cancel()
        answerSwitch(nil, for: switchID)
    }

    /// The first answer wins; a late one (after Cancel or the limit, or from an
    /// earlier switch) is dropped.
    private func answerSwitch(_ found: (NowPlayingItem, PlaybackResource)?, for id: Int) {
        guard id == switchID, let answer = switchAnswer else { return }
        switchAnswer = nil
        answer.resume(returning: found)
    }

    public func cancelUpNext() {
        upNextTask?.cancel()
        upNextTask = nil
        upNext = nil
        upNextResource = nil
    }

    private func beginUpNext() {
        guard autoplayNext, upNext == nil, upNextTask == nil, let provider = nextProvider, let current = item else { return }
        upNextTask = Task { [weak self] in
            guard let resolved = await provider(current.key), !Task.isCancelled, let self else { return }
            self.upNextResource = resolved
            self.upNext = UpNext(item: resolved.0, secondsRemaining: self.upNextCountdown)
            while let remaining = self.upNext?.secondsRemaining, remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                self.upNext?.secondsRemaining -= 1
            }
            if Task.isCancelled { return }
            self.upNextTask = nil
            await self.playUpNext()
        }
    }

    // MARK: Engine events

    private func engineChanged(_ s: PlaybackSnapshot) {
        let old = snapshot
        store(s)
        // Only on a change: calling into `events` counts as changing it, every tick.
        if item != nil, old.status != s.status {
            events.statusChanged(from: old.status, to: s.status, position: s.position, at: now())
            let step: DiagnosticTrail.Step? = switch s.status {
            case .playing: .playing
            case .paused: .paused
            case .buffering: .waiting
            case .ended: .ended
            default: nil
            }
            if let step {
                DiagnosticTrail.shared.record(.playback, step, step == .waiting ? .started : .ok,
                                              operation: traceID, since: stateSince, count: events.stalls)
                stateSince = .now
            } else if case .failed(let error) = s.status {
                DiagnosticTrail.shared.record(.playback, .playing, Self.diagnosis(error), operation: traceID, since: stateSince)
            }
        }
        if let o = optimisticPlaying, s.status.isActive == o || s.status == .ended || s.status.isFailure
            || (!o && s.status == .paused) { setOptimistic(nil) }
        updateSubtitleText()
        if torrentPickPending, !isStarting { resolveTorrentPick() }
        if secondPickPending, !isStarting { resolveSecondLine() }
        if rulePickPending, !isStarting { resolveRulePick() }
        if restoreTracksPending, !isStarting, s.audioTracks != old.audioTracks || s.embeddedSubtitles != old.embeddedSubtitles
            || s.status != old.status {
            restoreRememberedTracks()
        } else if savedSeriesSubtitles, !isStarting, s.embeddedSubtitles != old.embeddedSubtitles {
            // Some players report SDH only after the first ordinary track.
            restoreSubtitle()
        }
        guard item != nil, !isStarting else { return }

        if pendingStart != nil, s.position > 0 { pendingStart = nil }
        let statusChanged = old.status != s.status
        if statusChanged, s.status == .paused || s.status == .ended {
            scheduleSave()
        } else if s.status == .playing, abs(s.position - (lastSavedPosition ?? 0)) >= saveInterval {
            scheduleSave()
        }
        if !nearEndNoted, let duration = s.duration, duration > 0, s.position >= duration * Self.nearEndFraction,
           let key = item?.key {
            nearEndNoted = true
            onNearEnd?(key)
        }
        if statusChanged, s.status == .ended {
            if sleepTimer == .endOfItem { sleepTimer = .off; return }  // stop here instead of autoplaying
            beginUpNext()
        }
        if statusChanged, s.status == .playing {
            // Once playback is healthy again, allow future mid-stream recoveries.
            failedPosition = nil
            recoveryAttempts = 0
        }
        if statusChanged, case .failed(let err) = s.status {
            let point = seekTarget ?? pendingStart ?? (old.position > 0 ? old.position : position)
            recover(from: err, resumeAt: max(0, point))
        }
        if let a = loopStart, let b = loopEnd, s.position >= b, !looping, !isScrubbing {
            looping = true
            Task { [weak self] in await self?.engine.seek(to: a); self?.looping = false }
        }
    }

    /// Asks the app for a fresh link or the next release after `err`, and
    /// reopens at `resumeAt` with what it finds, up to `maxRecoveries` in a
    /// row. Used for failures mid-stream (`engineChanged`) and while opening
    /// (`start`), so a fallback that fails to open goes on to the next one.
    private static func diagnosis(_ error: Error) -> DiagnosticTrail.Result {
        switch error {
        case PlaybackError.decodeFailed: .decode
        case PlaybackError.unsupportedFormat: .unsupported
        case PlaybackError.unreachable: .unavailable
        case PlaybackError.source(let cause): .classify(cause)
        default: .classify(error)
        }
    }

    private func recover(from err: PlaybackError, resumeAt: TimeInterval) {
        failedPosition = resumeAt
        guard let item, let failed = resource, let recover = onRecoverStream,
              recoveryAttempts < maxRecoveries, recoveryTask == nil else { return }
        recoveryAttempts += 1
        let started = ContinuousClock.now
        DiagnosticTrail.shared.record(.playback, .recover, .started, operation: traceID, count: recoveryAttempts)
        isRecovering = true
        recoveryID &+= 1
        let id = recoveryID, gen = generation
        recoveryTask = Task { [weak self] in
            let fresh = await recover(item, failed, err)
            guard let self, self.recoveryID == id else { return }
            DiagnosticTrail.shared.record(.playback, .recover, fresh == nil ? .unavailable : .ok,
                                          operation: self.traceID, since: started, count: self.recoveryAttempts)
            // Cleared before the reopen, so a failure while it opens can recover again.
            self.recoveryTask = nil
            if let fresh, self.generation == gen {
                self.events.record("Recovered", detail: "Switched stream at \(PlaybackEventLog.clock(resumeAt))",
                                   position: resumeAt, at: self.now())
                await self.start(item, resource: fresh, resume: false, startAt: resumeAt)
            }
            // Unless that reopen failed and began the next recovery, it's over.
            if self.recoveryTask == nil { self.isRecovering = false }
        }
    }

    /// Splits what the engine reported into the parts views follow separately,
    /// setting each only when it changed: an assignment tells every view that
    /// reads it, even with the same value.
    private func store(_ s: PlaybackSnapshot) {
        var slow = s
        slow.position = 0
        slow.bufferedUntil = 0
        slow.embeddedSubtitleText = nil
        slow.secondaryEmbeddedSubtitleText = nil
        if slow != slowSnapshot { slowSnapshot = slow }
        if s.position != position { position = s.position }
        if s.bufferedUntil != bufferedUntil { bufferedUntil = s.bufferedUntil }
        if s.embeddedSubtitleText != embeddedSubtitleText { embeddedSubtitleText = s.embeddedSubtitleText }
        if s.secondaryEmbeddedSubtitleText != secondaryEmbeddedSubtitleText { secondaryEmbeddedSubtitleText = s.secondaryEmbeddedSubtitleText }
    }

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            await self?.writeProgress()
            self?.saveTask = nil
        }
    }

    /// Writes the current position now (awaiting any in-flight save first).
    public func persistProgress() async {
        await saveTask?.value
        await writeProgress()
    }

    private func writeProgress() async {
        guard let item, !item.isLive, !isStarting, snapshot.status != .loading, snapshot.status != .idle else { return }
        if case .failed = snapshot.status { return }
        let position = snapshot.position
        // Don't record "watched 0s" for something the user opened and closed.
        if (lastSavedPosition ?? 0) == 0, position < 1 { return }
        let record = policy.record(key: item.key, position: position, duration: snapshot.duration, at: now(), deviceID: deviceID)
        lastSavedPosition = position
        do {
            try await progress.save(record)
            onProgressSaved?(snapshot.status == .playing)
        } catch { DiagnosticTrail.shared.record(.playback, .save, .storage, operation: traceID) }
    }
}
