import Addons
import DesignSystem
import Domain
import Foundation
import Metadata
import Playback
import Subtitles
import Sync

/// Imported subtitle track IDs include local paths. Keep simple track IDs for
/// earlier remotes, and map anything else to an opaque ID for this stream.
struct RemoteTrackAliases {
    private var names: [String: String] = [:]

    mutating func retain(_ live: Set<String>) {
        names = names.filter { live.contains($0.key) }
    }

    mutating func alias(_ id: String) -> String {
        if let alias = names[id] { return alias }
        if !id.hasPrefix("track:"), RemotePlayerBridge.safeLabel(id) == id { return id }
        let name = "track:" + UUID().uuidString
        names[id] = name
        return name
    }

    func original(_ id: String) -> String? {
        if id.hasPrefix("track:") { return names.first { $0.value == id }?.key }
        return RemotePlayerBridge.safeLabel(id) == id ? id : nil
    }

    mutating func track(_ id: String, label: String) -> RemoteTrack {
        RemoteTrack(id: alias(id), label: RemotePlayerBridge.safeLabel(label) ?? String(localized: "Track"))
    }
}

/// The phone can choose from the host's recent results. Only this bridge
/// holds the URL, request headers and release needed to perform that choice.
@MainActor
final class RemotePlayerBridge {
    private struct Context: Equatable {
        let player: ObjectIdentifier
        let profile: String
        let key: MediaKey
        let variant: MediaVariant?
        let url: URL?
        let selection: SubtitleSelection
        let sources: Int
        let permissions: Int
        let providers: [SubtitleProvider]
    }

    private var context: Context?
    private var tools = RemotePlayerTools()
    private var owner: String?
    private var expiry: Date?
    private var operation: Task<Void, Never>?
    private var subtitles: [UUID: OnlineSubtitle] = [:]
    private var releases: [UUID: AddonRelease] = [:]
    private var previewURL: URL?
    private weak var panelSession: PlayerSession?
    private var showPanel: ((RemotePlayerPanel) -> Void)?

    func attachPanel(_ session: PlayerSession, handler: @escaping (RemotePlayerPanel) -> Void) {
        panelSession = session
        showPanel = handler
    }

    func detachPanel(_ session: PlayerSession) {
        guard panelSession === session else { return }
        panelSession = nil
        showPanel = nil
    }

    func invalidate() {
        clear()
        context = nil
        tools = RemotePlayerTools()
    }

    private func clear() {
        operation?.cancel()
        operation = nil
        owner = nil
        expiry = nil
        previewURL = nil
        subtitles.removeAll()
        releases.removeAll()
        tools.results = nil
    }

    func state(app: AppModel, player: PlayerSession) -> RemotePlayerTools? {
        guard app.activePlayer === player, let key = player.item?.key, !app.isClosingPlayer,
              !player.isRecovering, !player.isLoadingNext else { invalidate(); return nil }
        let resource = player.currentResource
        let latest = Context(player: ObjectIdentifier(player), profile: app.currentProfileID, key: key,
                             variant: resource?.variant, url: resource?.url, selection: player.subtitleSelection,
                             sources: app.sourcesRevision, permissions: app.subtitleAddonRevision,
                             providers: app.subtitleProviders(for: key))
        if latest != context {
            invalidate()
            context = latest
        }
        if let owner, !app.remote.acceptsPlayerTools(from: owner) || (expiry ?? .distantPast) < Date() { clear() }
        let allowed = !app.currentProfile.isRestricted
        tools.canSearch = allowed && !latest.providers.isEmpty
        tools.canCompare = allowed && app.addonSettings.isEnabled && (key.tmdbID != nil || key.imdbID != nil)
        tools.canShowPanels = panelSession === player && showPanel != nil
        tools.offset = player.canAdjustSubtitleTiming ? player.subtitleOffset.seconds : nil
        return tools
    }

    func apply(_ command: RemotePlayerCommand, from sender: String, app: AppModel, player: PlayerSession) {
        guard app.remote.acceptsPlayerTools(from: sender), let state = state(app: app, player: player),
              state.session == command.session, let item = player.item, state.results?.status != .switching else { return }
        switch command.action {
        case .panel(let panel):
            if state.canShowPanels { showPanel?(panel) }
        case .timing(let change):
            guard state.offset != nil else { return }
            switch change {
            case .earlier: player.nudgeSubtitles(by: -SubtitleOffset.step)
            case .later: player.nudgeSubtitles(by: SubtitleOffset.step)
            case .reset:
                player.clearPendingSync()
                player.nudgeSubtitles(by: -player.subtitleOffset.seconds)
            }
        case .search:
            guard state.canSearch, state.results?.status != .loading else { return }
            let ticket = begin(.subtitles, sender: sender)
            operation = Task {
                guard valid(ticket, sender, app, player) else { return }
                let found = await app.searchAllSubtitles(for: item.key, release: player.currentResource?.variant.displayName,
                                                         title: item.title, preferred: player.rememberedSubtitle?.languageCode)
                guard valid(ticket, sender, app, player) else { return }
                for file in found.results.prefix(30) {
                    let language = file.language.map(SettingsLanguages.name) ?? String(localized: "Unknown")
                    let detail = [language, file.providerName, file.hearingImpaired ? "SDH" : ""]
                        .compactMap { Self.safeLabel($0) }.joined(separator: " · ")
                    let row = RemotePlayerTools.Choice(label: Self.safeLabel(file.release) ?? String(localized: "Subtitles"),
                                                       detail: detail)
                    subtitles[row.id] = file
                    tools.results?.choices.append(row)
                }
                tools.results?.failedSites = found.failures.prefix(6).compactMap { Self.safeLabel($0) }
                tools.results?.status = found.results.isEmpty && !found.failures.isEmpty ? .failed : .ready
                app.remote.playerToolsChanged()
            }
        case .preview(let id):
            guard state.canSearch, owner == sender, let file = subtitles[id], let ticket = state.results?.id,
                  state.results?.status != .previewing else { return }
            tools.results?.status = .previewing
            tools.results?.preview = nil
            previewURL = nil
            operation = Task {
                guard valid(ticket, sender, app, player) else { return }
                do {
                    let url = try await app.downloadSubtitle(file)
                    let preview = try await SubtitlePreview.read(file, url: url)
                    guard valid(ticket, sender, app, player) else { return }
                    guard let cue = preview.cue(at: player.displayPosition) else { throw SubtitleError.empty }
                    let line = Self.safeLabel(cue.text, limit: 220) ?? String(localized: "Subtitles")
                    // A new ticket for Apply, distinct from the one that asked for a preview.
                    tools.results?.preview = .init(label: line, detail: Formatters.duration(cue.start))
                    tools.results?.current = Self.safeLabel(file.release)
                    previewURL = url
                    tools.results?.status = .ready
                } catch {
                    guard valid(ticket, sender, app, player) else { return }
                    tools.results?.status = .previewFailed
                }
                app.remote.playerToolsChanged()
            }
        case .apply(let id):
            guard state.canSearch, owner == sender, state.results?.preview?.id == id, let url = previewURL else { return }
            clear()
            player.importSubtitle(url)
        case .releases:
            guard state.canCompare, state.results?.status != .loading else { return }
            let ticket = begin(.releases, sender: sender)
            let current = player.currentResource?.variant
            operation = Task {
                guard valid(ticket, sender, app, player) else { return }
                do {
                    let found = try await app.releases(for: item.key)
                    guard valid(ticket, sender, app, player) else { return }
                    let playingID = current?.sourceID == app.addons.id ? current?.id : nil
                    if let current {
                        let provider = found.first { $0.id == playingID }?.addonName
                            ?? app.sourceConfigurations.first { $0.id == current.sourceID }?.name
                        tools.results?.current = [provider, ReleaseFacts.streamLabel(current)].compactMap {
                            $0.flatMap { Self.safeLabel($0) }
                        }.joined(separator: " · ")
                    }
                    let others = found.filter { $0.id != playingID }.prefix(24)
                    if let first = others.first {
                        tools.results?.recommendation = ReleaseFacts.reason(first, marks: ReleaseMarks())
                    }
                    for release in others {
                        let row = Self.releaseChoice(release)
                        releases[row.id] = release
                        tools.results?.choices.append(row)
                    }
                    tools.results?.status = .ready
                } catch {
                    guard valid(ticket, sender, app, player) else { return }
                    tools.results?.status = .failed
                }
                app.remote.playerToolsChanged()
            }
        case .switchRelease(let id):
            guard state.canCompare, owner == sender, let release = releases[id], let ticket = state.results?.id else { return }
            tools.results?.status = .switching
            // The host owns the handoff after it starts, including recovery
            // if the new stream fails. Closing the player tears down this bridge.
            Task {
                guard valid(ticket, sender, app, player) else { return }
                await app.switchRelease(release, item: item, session: player)
            }
        case .clear(let id):
            guard owner == sender, state.results?.id == id else { return }
            clear()
        }
    }

    private func begin(_ page: RemotePlayerTools.Page, sender: String) -> UUID {
        clear()
        owner = sender
        expiry = Date().addingTimeInterval(120)
        let result = RemotePlayerTools.Results(page: page)
        tools.results = result
        return result.id
    }

    private func valid(_ id: UUID, _ sender: String, _ app: AppModel, _ player: PlayerSession) -> Bool {
        !Task.isCancelled && owner == sender && app.remote.acceptsPlayerTools(from: sender)
            && state(app: app, player: player)?.results?.id == id
    }

    nonisolated static func releaseChoice(_ release: AddonRelease) -> RemotePlayerTools.Choice {
        let facts = [release.addonName, release.info.source?.title, release.group, release.info.tags.prefix(3).joined(separator: " · ")]
            .compactMap { $0.flatMap { safeLabel($0) } }.joined(separator: " · ")
        return .init(label: safeLabel(ReleaseFacts.numbers(release)) ?? String(localized: "Release"),
                     detail: facts)
    }

    /// A provider can return a signed link in place of a name. Omit that
    /// entire label, including file paths, query strings and opaque tokens.
    nonisolated static func safeLabel(_ raw: String, limit: Int = 96) -> String? {
        guard raw.utf8.count < 1024, !raw.isEmpty,
              raw.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\?&=%@#")) == nil,
              raw.range(of: #"(?i)(?:https?:|magnet:|file:|www\.|bearer\s|[a-z0-9_-]{32,})"#, options: .regularExpression) == nil else { return nil }
        let clean = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return clean.isEmpty ? nil : String(clean.prefix(limit))
    }
}
