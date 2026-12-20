import DesignSystem
import Domain
import Metadata
import Playback
import Subtitles
import SwiftUI

/// The preview lives beside the playing picture. It never enters the track
/// list, track memory or the kept-file store until Use Subtitles is pressed.
struct SubtitleSearchSheet: View {
    @Environment(\.subtitleHDRActive) private var hdr
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: PlayerSession
    let key: MediaKey
    let release: String?
    let title: String?
    let close: () -> Void

    @State private var progress = SubtitleSearchProgress()
    @State private var filter = ""
    @State private var language: String?
    @State private var sdh = false
    @State private var editing = false
    @State private var draftLanguage: String?
    @State private var draftTitle = ""
    @State private var request = Request()
    @State private var pendingPreview: OnlineSubtitle?
    @State private var preview: SubtitlePreview?
    @State private var downloadError: String?
    @State private var failedFile: OnlineSubtitle?
    @State private var retries: [String: Task<Void, Never>] = [:]
    @FocusState private var focus: Target?

    private enum Target: Hashable {
        case file(String), apply, change, site(String)
    }

    private struct Request: Equatable {
        var language: String?
        var title: String?
    }

    var body: some View {
        GeometryReader { geo in
            let stacked = geo.size.height > geo.size.width
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                picture
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                panel
                    .frame(width: stacked ? nil : panelWidth(geo.size.width),
                           height: stacked ? geo.size.height * 0.65 : nil)
            }
            #if os(tvOS)
            .padding(.trailing, 60)
            .padding(.vertical, 48)
            .padding(.leading, 32)
            #else
            .padding(Spacing.m)
            #endif
            .background(Color.black.opacity(0.22).ignoresSafeArea())
        }
        .task(id: request) { await search(request) }
        .task(id: pendingPreview?.id) {
            if let file = pendingPreview { await tryFile(file) }
        }
        .onDisappear { cancelRetries() }
        .onChange(of: language) { _, _ in clearCandidate() }
        .onChange(of: sdh) { _, _ in clearCandidate() }
        .onChange(of: filter) { _, _ in clearCandidate() }
        .onChange(of: app.currentProfileID) { _, _ in close() }
        .onChange(of: app.subtitleAddonRevision) { _, _ in close() }
        .onChange(of: session.slowSnapshot.status == .ended) { _, ended in if ended { close() } }
        .onChange(of: session.error != nil) { _, failed in if failed { close() } }
        .accessibilityAddTraits(.isModal)
        #if os(tvOS)
        .onExitCommand { back() }
        .onPlayPauseCommand { session.togglePlayPause() }
        #else
        .onKeyPress(.escape) { back(); return .handled }
        #endif
    }

    private func panelWidth(_ width: CGFloat) -> CGFloat {
        #if os(tvOS)
        return min(900, width * 0.48)
        #else
        return min(450, width * 0.56)
        #endif
    }

    @ViewBuilder private var picture: some View {
        VStack(spacing: Spacing.s) {
            Spacer()
            if let preview {
                PlayheadReader(session: session) { position in
                    if let cue = preview.cue(at: position) {
                        VStack(spacing: Spacing.xs) {
                            Text(verbatim: cue.text)
                                .foregroundStyle(Color(white: hdr ? 0.82 : 1))
                                .font(.title3.weight(.semibold))
                                .multilineTextAlignment(.center)
                                .lineLimit(4)
                            Text(verbatim: Formatters.duration(cue.start))
                                .font(.caption.monospacedDigit())
                        }
                        .padding(Spacing.m)
                        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: Radius.control))
                    }
                }
            }
            #if !os(tvOS)
            Button { session.togglePlayPause() } label: {
                let playing = session.slowSnapshot.status == .playing
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.6), in: Circle())
                    .accessibilityLabel(playing ? Text("Pause") : Text("Play"))
            }
            .buttonStyle(PanelPressStyle())
            #endif
        }
        .padding(Spacing.s)
        .animation(Motion.appear, value: preview?.file.id)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                Label("Search Online", systemImage: "captions.bubble").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Cancel") { close() }.buttonStyle(PlayerQuietButtonStyle())
            }
            if let title, preview == nil {
                Text(verbatim: title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let release, !release.isEmpty, !release.contains("://"), !release.contains("?") {
                    Text(verbatim: ReleaseFacts.breakable(release))
                        .font(.caption).lineLimit(2).truncationMode(.middle).foregroundStyle(Palette.textSecondary)
                        .accessibilityLabel(release)
                }
            }
            Divider()
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Spacing.m) {
                        if let preview {
                            Text(verbatim: ReleaseFacts.breakable(displayName(preview.file)))
                                .font(.headline).fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(displayName(preview.file))
                            Text(verbatim: description(preview.file)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                            PlayheadReader(session: session) { position in
                                HStack {
                                    Text("Playback position")
                                    Spacer(minLength: 0)
                                    Text(Formatters.duration(position)).monospacedDigit()
                                }
                                .font(.footnote).foregroundStyle(Palette.textSecondary)
                            }
                            .padding(Spacing.m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.control))
                        } else if editing {
                            corrections
                        } else {
                            siteStatus
                            controls
                            results
                        }
                    }
                    .padding(Spacing.s)
                }
                .onChange(of: preview?.file.id) { previous, next in
                    if next != nil {
                        focus = .apply
                    } else if let previous {
                        list.scrollTo(previous, anchor: .center)
                        Task { @MainActor in
                            await Task.yield()
                            guard preview == nil, !editing, progress.results.contains(where: { $0.id == previous }) else { return }
                            focus = .file(previous)
                        }
                    }
                }
            }
            if let downloadError {
                HStack(spacing: Spacing.m) {
                    Label(downloadError, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Palette.warning).lineLimit(3)
                    Spacer(minLength: 0)
                    if let failedFile {
                        Button("Retry") { tryCandidate(failedFile) }
                            .buttonStyle(PlayerQuietButtonStyle())
                    }
                }
                .padding(Spacing.s)
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.control))
            }
            if let preview {
                HStack {
                    Button("Use Subtitles") {
                        guard key == session.item?.key else { close(); return }
                        session.importSubtitle(preview.url, picked: TrackChoice(languageCode: preview.file.language,
                            details: preview.file.hearingImpaired ? ["SDH"] : []))
                        close()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .focused($focus, equals: .apply)
                    Button("Back") { back() }.buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        #if os(tvOS)
        .padding(Spacing.xxl)
        .focusSection()
        #else
        .padding(Spacing.l)
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
        .animation(Motion.standard(reduceMotion), value: editing)
        .animation(Motion.appear, value: preview?.file.id)
    }

    @ViewBuilder private var controls: some View {
        Button {
            clearCandidate()
            draftLanguage = request.language
            draftTitle = request.title ?? ""
            editing = true
        } label: {
            Label("Change search", systemImage: "slider.horizontal.3")
                .foregroundStyle(Palette.brandBright)
        }
        .buttonStyle(PlayerQuietButtonStyle())
        .focused($focus, equals: .change)
        if let corrected = request.title { Text(verbatim: corrected).font(.subheadline) }
        if let lang = request.language { Text(verbatim: SettingsLanguages.name(lang)).font(.subheadline) }
        if !progress.results.isEmpty {
            TextField("Filter by release name…", text: $filter)
                .textFieldStyle(.plain)
                .padding(Spacing.s)
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.control))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.s) {
                    CategoryChip("All", selected: language == nil && !sdh) { language = nil; sdh = false }
                    ForEach(progress.languages, id: \.self) { code in
                        CategoryChip(SettingsLanguages.name(code), selected: language == code) {
                            language = language == code ? nil : code
                        }
                    }
                    if progress.results.contains(where: \.hearingImpaired) {
                        CategoryChip("SDH", selected: sdh) { sdh.toggle() }
                    }
                }
                .padding(Spacing.xs)
            }
            Text("Trying a file may count toward your download limit. A matching filename doesn’t guarantee timing.")
                .font(.caption).foregroundStyle(Palette.textSecondary)
        }
    }

    @ViewBuilder private var corrections: some View {
        Text("Only for this search").font(.headline)
        BlueboxPicker("Language", selection: $draftLanguage,
                      groups: [[.init(String(localized: "Preferred languages"), value: nil)], SettingsLanguages.options])
        if app.canAsk(.podnapisi) {
            TextField("Title for Podnapisi", text: $draftTitle)
                .textFieldStyle(.plain)
                .padding(Spacing.s)
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: Radius.control))
            Text("A title correction only searches Podnapisi. Clear it to search all sites.")
                .font(.caption).foregroundStyle(Palette.textSecondary)
        }
        HStack {
            Button("Search") {
                let name = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                request = Request(language: draftLanguage, title: !app.canAsk(.podnapisi) || name.isEmpty ? nil : name)
                editing = false
                focus = .change
            }
            .buttonStyle(PrimaryButtonStyle())
            Button("Back") { back() }.buttonStyle(SecondaryButtonStyle())
        }
    }

    @ViewBuilder private var results: some View {
        let shown = progress.filtered(language: language, filter: filter, sdh: sdh)
        if shown.isEmpty {
            if !progress.results.isEmpty {
                Text("No matching subtitles")
                Button("Clear Filters") { language = nil; filter = ""; sdh = false }
                    .buttonStyle(SecondaryButtonStyle())
            } else if progress.pending.isEmpty {
                if progress.failures.isEmpty { Text("No subtitles found") }
                else { Text("No results from available sites") }
            }
        }
        ForEach(shown) { file in
            candidate(file).id(file.id)
        }
    }

    private func displayName(_ file: OnlineSubtitle) -> String {
        let name = file.release
        return name.isEmpty || name.contains("://") || name.contains("?") ? file.providerName : name
    }

    private func candidate(_ file: OnlineSubtitle) -> some View {
        let active = focus == .file(file.id)
        let busy = pendingPreview?.id == file.id
        let name = displayName(file)
        let facts = description(file)
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        return Button { tryCandidate(file) } label: {
            HStack(spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text(verbatim: facts)
                        .font(.caption.weight(.semibold)).foregroundStyle(Palette.brandBright).lineLimit(2)
                    Text(verbatim: ReleaseFacts.breakable(name))
                        .font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                ZStack {
                    Text("Try").font(.callout.weight(.medium)).opacity(busy ? 0 : 1)
                    if busy { ProgressView().controlSize(.small) }
                }
                .fixedSize()
            }
            .padding(Spacing.l)
            .background(active ? Palette.wash : Palette.elevated, in: shape)
            .overlay(shape.strokeBorder(active ? .white : Palette.edge, lineWidth: active ? 3 : 1))
            .contentShape(shape)
        }
        .buttonStyle(PanelPressStyle())
        .focused($focus, equals: .file(file.id))
        .animation(Motion.focus(reduceMotion), value: active)
        .accessibilityLabel(facts + ", " + name)
        .accessibilityHint("Try")
    }

    private func tryCandidate(_ file: OnlineSubtitle) {
        guard pendingPreview?.id != file.id else { return }
        clearCandidate()
        pendingPreview = file
    }

    private func clearCandidate() {
        pendingPreview = nil
        failedFile = nil
        downloadError = nil
    }

    /// Keep a place for each site above the list so an error or retry never
    /// moves the file the viewer is about to select.
    private var siteStatus: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            ForEach(progress.providers) { provider in
                HStack(spacing: Spacing.s) {
                    let failure = progress.failures[provider.id]
                    if let failure {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.warning)
                        Text(verbatim: provider.name)
                        Text(ui: failure.message).foregroundStyle(Palette.textSecondary)
                        Spacer()
                        if failure != .limit {
                            Button("Retry") { retry(provider) }.buttonStyle(PlayerQuietButtonStyle())
                                .focused($focus, equals: .site(provider.id))
                        }
                    } else {
                        if progress.pending.contains(provider) {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.circle").foregroundStyle(Palette.brandBright)
                        }
                        Text(verbatim: provider.name)
                    }
                }
                .font(.footnote)
                .lineLimit(1)
                .frame(minHeight: PanelMetrics.control)
            }
        }
    }

    private func description(_ file: OnlineSubtitle) -> String {
        var details = [file.language.map(SettingsLanguages.name) ?? String(localized: "Unknown")]
        if file.site == .addon { details.append(String(localized: "Add-on")) }
        details.append(file.providerName)
        if let release, SubtitleSearchMerge.matchScore(file.release, release) >= SubtitleSearchMerge.exactThreshold {
            details.append(String(localized: "Similar filename"))
        }
        if file.hearingImpaired { details.append("SDH") }
        if file.machineTranslated { details.append(String(localized: "Machine translated")) }
        return details.joined(separator: " · ")
    }

    private func back() {
        if editing { editing = false; focus = .change }
        else if preview != nil || pendingPreview != nil { preview = nil; pendingPreview = nil }
        else { close() }
    }

    private func search(_ query: Request) async {
        cancelRetries()
        preview = nil
        clearCandidate()
        filter = ""
        language = nil
        sdh = false
        let providers = app.subtitleProviders(for: key).filter { query.title == nil || $0.site == .podnapisi }
        progress = SubtitleSearchProgress(providers)
        await run(providers, query: query)
    }

    private func retry(_ provider: SubtitleProvider) {
        if focus == .site(provider.id) { focus = .change }
        progress.retry(provider)
        retries[provider.id] = Task { await run([provider], query: request) }
    }

    private func cancelRetries() {
        for task in retries.values { task.cancel() }
        retries.removeAll()
    }

    private func run(_ providers: [SubtitleProvider], query: Request) async {
        var languages = query.language.map { [$0] } ?? app.subtitleSearchLanguages
        if query.language == nil, let saved = session.rememberedSubtitle?.languageCode {
            languages.removeAll { AppModel.sameLanguage($0, saved) }
            languages.insert(saved, at: 0)
        }
        await app.searchSubtitles(for: key, title: title, languages: languages, providers: providers,
                                  correctedTitle: query.title) { reply in
            guard !Task.isCancelled, request == query else { return }
            var answer = reply
            if let language = query.language {
                answer = SubtitleReply(provider: reply.provider,
                                       results: reply.results.filter { $0.language.map { AppModel.sameLanguage($0, language) } == true },
                                       failure: reply.failure)
            }
            progress.receive(answer, release: release, languages: languages)
        }
    }

    private func tryFile(_ file: OnlineSubtitle) async {
        do {
            let url = try await app.downloadSubtitle(file)
            try Task.checkCancellation()
            let loaded = try await SubtitlePreview.read(file, url: url)
            guard !Task.isCancelled, pendingPreview?.id == file.id else { return }
            preview = loaded
        } catch {
            guard !Task.isCancelled, pendingPreview?.id == file.id else { return }
            switch SubtitleLookupError(error) {
            case .limit, .account: failedFile = nil
            default: failedFile = file
            }
            if file.site == .openSubtitles, let message = (error as? LocalizedError)?.errorDescription {
                downloadError = message
            } else {
                downloadError = file.providerName + " · " + String(localized: "Couldn’t preview this file. Try another.")
            }
        }
        pendingPreview = nil
    }
}
