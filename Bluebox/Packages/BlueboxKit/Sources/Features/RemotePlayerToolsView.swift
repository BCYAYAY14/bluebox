#if os(iOS)
import DesignSystem
import Subtitles
import SwiftUI
import Sync

/// Lives in the same sheet as the existing audio, subtitle and chapter picks.
struct RemotePlayerToolSections: View {
    let tools: RemotePlayerTools
    @Environment(AppModel.self) private var app

    var body: some View {
        if tools.canSearch || tools.canCompare {
            Section {
                if tools.canSearch {
                    NavigationLink {
                        RemoteChoicesPage(session: tools.session, page: .subtitles)
                    } label: {
                        Label("Search Online", systemImage: "captions.bubble")
                    }
                }
                if tools.canCompare {
                    NavigationLink {
                        RemoteChoicesPage(session: tools.session, page: .releases)
                    } label: {
                        Label("Switch Release", systemImage: "rectangle.on.rectangle")
                    }
                }
            }
            .listRowBackground(Palette.elevated)
        }

        if let offset = tools.offset {
            Section("Subtitle delay") {
                HStack {
                    Button("Earlier") { send(.timing(.earlier)) }
                        .frame(minHeight: 44)
                    Spacer()
                    Text(verbatim: SubtitleOffset(seconds: offset).label)
                        .font(.body.monospacedDigit())
                    Spacer()
                    Button("Later") { send(.timing(.later)) }
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                Button("Reset Delay") { send(.timing(.reset)) }
                    .disabled(offset == 0)
            }
            .listRowBackground(Palette.elevated)
        }

        if tools.canShowPanels {
            Section("Show on player") {
                Button { send(.panel(.tracks)) } label: { Label("Audio & Subtitles", systemImage: "captions.bubble") }
                Button { send(.panel(.speed)) } label: { Label("Playback Speed", systemImage: "speedometer") }
                Button { send(.panel(.tools)) } label: { Label("Tools", systemImage: "wrench.and.screwdriver") }
                Button { send(.panel(.close)) } label: { Label("Close Panel", systemImage: "xmark") }
            }
            .listRowBackground(Palette.elevated)
        }
    }

    private func send(_ action: RemotePlayerCommand.Action) {
        app.remote.send(.playerTool(.init(session: tools.session, action: action)))
    }
}

private struct RemoteChoicesPage: View {
    let session: UUID
    let page: RemotePlayerTools.Page
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var switching: RemotePlayerTools.Choice?
    @State private var timedOut = false
    @State private var attempt = 0
    @State private var filter = ""

    private var results: RemotePlayerTools.Results? {
        guard let tools = app.remote.nowPlaying?.tools, session == tools.session, tools.results?.page == page else { return nil }
        return tools.results
    }

    var body: some View {
        ScrollViewReader { list in
            bodyList.onChange(of: results?.preview?.id) { _, id in
                if let id { list.scrollTo(id, anchor: .top) }
            }
        }
    }

    private var bodyList: some View {
        List {
            if let results {
                if results.status == .loading || results.status == .switching {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    status(results)
                    rows(results)
                }
            } else if timedOut {
                Text("Unavailable")
                Button("Retry") { reload() }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.surface)
        .navigationTitle(page == .releases ? Text("Releases") : Text("Search Online"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { reload() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .disabled(results?.status == .loading || results?.status == .switching)
        }
        .task { reload() }
        .task(id: attempt) {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled, results == nil { timedOut = true }
        }
        .onChange(of: app.remote.nowPlaying?.tools?.session) { _, active in
            if active != session { dismiss() }
        }
        .onDisappear { if let id = results?.id { send(.clear(id)) } }
        .confirmationDialog("Switch Release", isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } }),
                            titleVisibility: .visible, presenting: switching) { row in
            Button("Switch Release") { send(.switchRelease(row.id)) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text(verbatim: [row.label, row.detail].joined(separator: "\n"))
        }
    }

    @ViewBuilder private func status(_ results: RemotePlayerTools.Results) -> some View {
        if results.status == .failed {
            if page == .releases { Text("Couldn't find releases") }
            else { Text("Subtitle search or download failed") }
            Button("Retry") { reload() }
        }
        if !results.failedSites.isEmpty {
            Label { Text(verbatim: results.failedSites.joined(separator: ", ")) } icon: {
                Image(systemName: "exclamationmark.circle")
            }
            .foregroundStyle(Palette.warning)
        }
        if page == .releases, let playing = app.remote.nowPlaying {
            Section("Playing") {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(verbatim: playing.title).font(.headline)
                    if let current = results.current, !current.isEmpty { Text(verbatim: current) }
                    Text(verbatim: Formatters.duration(playing.position)).monospacedDigit()
                }
            }
        }
        if results.status == .previewing { ProgressView().frame(maxWidth: .infinity) }
        if results.status == .previewFailed { Text("Couldn’t preview this file. Try another.") }
        if let line = results.preview {
            Section {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    if let file = results.current { Text(verbatim: file).font(.caption).foregroundStyle(Palette.textSecondary) }
                    Text(verbatim: line.label).font(.headline)
                    Text(verbatim: line.detail).font(.caption.monospacedDigit())
                }
                Button("Use Subtitles") { send(.apply(line.id)) }
            }
            .id(line.id)
        }
    }

    @ViewBuilder private func rows(_ results: RemotePlayerTools.Results) -> some View {
        if results.status != .failed, results.choices.isEmpty {
            if page == .subtitles { Text("No subtitles found") }
            else { Text("No other releases") }
        }
        if !results.choices.isEmpty {
            if page == .subtitles {
                Text("Trying a file may count toward your download limit. A matching filename doesn’t guarantee timing.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            TextField("Filter by release name…", text: $filter).autocorrectionDisabled()
            let matches = results.choices.filter {
                filter.isEmpty || $0.label.localizedCaseInsensitiveContains(filter) || $0.detail.localizedCaseInsensitiveContains(filter)
            }
            if matches.isEmpty { Button("Clear Filters") { filter = "" } }
            ForEach(matches) { row in
                Button {
                    if page == .subtitles { send(.preview(row.id)) }
                    else { switching = row }
                } label: {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        if page == .releases, results.choices.first?.id == row.id {
                            Text("Best for you").font(.caption.weight(.bold)).foregroundStyle(Palette.brandBright)
                            if let reason = results.recommendation {
                                Text(ui: reason).font(.caption).foregroundStyle(Palette.textSecondary)
                            }
                        }
                        Text(verbatim: row.label).foregroundStyle(Palette.textPrimary).font(.body.weight(.medium))
                        Text(verbatim: row.detail).font(.subheadline).foregroundStyle(Palette.textSecondary)
                        if page == .subtitles { Text("Try").font(.callout.weight(.medium)) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .disabled(results.status == .previewing)
                .listRowBackground(Palette.elevated)
            }
        }
    }

    private func reload() {
        attempt += 1
        timedOut = false
        filter = ""
        send(page == .subtitles ? .search : .releases)
    }

    private func send(_ action: RemotePlayerCommand.Action) {
        app.remote.send(.playerTool(.init(session: session, action: action)))
    }
}
#endif
