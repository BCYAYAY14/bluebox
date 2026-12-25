import AVFoundation
import DesignSystem
import Downloads
import Metadata
import SwiftUI

/// A new download of the same release mustn't inherit an old search.
struct OfflineCaptionCheck: Hashable, Sendable {
    let id: String
    let created: Date
    let profile: String
    let language: String

    enum Status: Equatable {
        case saved, unknown, missing, missingFile, unavailable, notFound
        case failed([String])
        case review([OnlineSubtitle], unchecked: Bool)

        var retryable: Bool {
            switch self {
            case .missing, .failed, .notFound: true
            default: false
            }
        }
    }

    func matches(_ file: OnlineSubtitle, release: String?) -> Bool {
        guard !file.machineTranslated else { return false }
        if file.site == .jellyfin { return true }
        guard let release else { return false }
        return SubtitleSearchMerge.matchScore(file.release, release) >= SubtitleSearchMerge.exactThreshold
    }

    static func coverage(_ languages: [String?]?, language: String) -> Status {
        guard let languages else { return .unknown }
        if languages.contains(where: { $0.map { AppModel.sameLanguage($0, language) } == true }) { return .saved }
        return languages.contains { $0 == nil || $0 == "und" || $0 == "" } ? .unknown : .missing
    }

    /// AVFoundation can't inspect every file VLC plays. Treat that as unknown.
    static func inspect(_ record: DownloadRecord, url: URL, language: String, downloads: DownloadManager) async -> Status {
        var external: [String?] = []
        for file in record.subtitleFiles {
            if await SubtitlePayload.isPlayable(downloads.subtitleURL(file)) { external.append(file.languageCode) }
        }
        if coverage(external, language: language) == .saved { return .saved }
        do {
            let asset = AVURLAsset(url: url)
            guard try await asset.load(.isPlayable) else { return .unknown }
            let group = try await asset.loadMediaSelectionGroup(for: .legible)
            let embedded = group?.options.map { $0.extendedLanguageTag ?? $0.locale?.language.languageCode?.identifier } ?? []
            return coverage(external + embedded, language: language)
        } catch { return .unknown }
    }
}

@MainActor @Observable final class OfflineCaptionChecks {
    var results: [OfflineCaptionCheck: OfflineCaptionCheck.Status] = [:]
    var busy: Set<OfflineCaptionCheck> = []
}

struct MissingCaptionsView: View {
    @Environment(\.usesTopNav) private var usesTopNav
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var retry: [OfflineCaptionCheck] = []
    @State private var selected: OnlineSubtitle?
    @State private var filter = Filter.all

    private enum Filter: String, CaseIterable { case all = "All", missing = "Missing", review = "Review", unknown = "Unchecked" }

    private struct Inspection: Equatable {
        let keys: [OfflineCaptionCheck]
        let sites: [SubtitleSite]
        let sourceRevision: Int
        let approvalRevision: Int
    }

    private var records: [DownloadRecord] {
        _ = app.downloadsMembershipRevision
        return app.shownDownloads().filter { $0.state == .completed && $0.isOwned(by: app.currentProfileID) }
    }

    var body: some View {
        let checks = app.offlineCaptions
        let items = records.compactMap { r in app.captionCheck(r).map { ($0, r) } }
        let keys = items.map(\.0)
        let eligible = keys.filter { checks.results[$0]?.retryable == true && !checks.busy.contains($0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.m) {
                if usesTopNav {
                    Text("Missing Subtitles").font(Typography.pageTitle).accessibilityAddTraits(.isHeader)
                }
                if let first = keys.first {
                    Text(verbatim: app.currentProfile.name + " · " + (Locale.current.localizedString(forLanguageCode: first.language) ?? first.language))
                        .foregroundStyle(Palette.textSecondary)
                    ScrollView(.horizontal) {
                        HStack(spacing: Spacing.chipGap) {
                            ForEach(Filter.allCases, id: \.self) { f in
                                CategoryChip(f.rawValue, selected: filter == f) {
                                    withAnimation(Motion.snappy(reduceMotion)) { filter = f }
                                }
                            }
                        }
                    }
                    if eligible.count > 1 {
                        Button("Retry Missing Subtitles") { retry = eligible }
                            .buttonStyle(SecondaryButtonStyle()).disabled(!retry.isEmpty)
                    }
                    let visible = items.filter { includes(checks.results[$0.0]) }
                    if visible.isEmpty { Text("No missing subtitles in this view.") }
                    ForEach(visible, id: \.0) { check, record in
                        VStack(alignment: .leading, spacing: Spacing.s) {
                            Text(verbatim: [record.title, record.subtitle].compactMap { $0 }.joined(separator: " · "))
                                .font(Typography.cardTitle)
                            if let status = checks.results[check], !checks.busy.contains(check) {
                                actions(for: status, check: check)
                            } else {
                                ProgressView("Checking subtitles…")
                            }
                        }
                        .padding().frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card))
                    }
                } else if app.subtitleStyle.preferredLanguage == nil {
                    Text("Choose a subtitle language in Settings to check downloads.")
                } else {
                    Text("No finished downloads for this profile.")
                }
            }
            .frame(maxWidth: DownloadsLayout.column, alignment: .leading)
            .padding()
        }
        .navigationTitle("Missing Subtitles")
        .task(id: Inspection(keys: keys, sites: app.enabledSubtitleSites.filter { app.canAsk($0) },
                             sourceRevision: app.sourcesRevision,
                             approvalRevision: app.subtitleAddonRevision)) {
            // Files may have been deleted or replaced since the last visit.
            for key in keys where !Task.isCancelled {
                await app.checkCaptions(key, search: false)
            }
        }
        .task(id: retry) {
            guard !retry.isEmpty else { return }
            let choice = selected
            for key in retry where !Task.isCancelled {
                await app.checkCaptions(key, search: true, selection: choice)
            }
            selected = nil
            retry = []
        }
    }

    private func includes(_ status: OfflineCaptionCheck.Status?) -> Bool {
        switch filter {
        case .all: return status != .saved
        case .missing: return status?.retryable == true || status == .unavailable || status == .missingFile
        case .review: if case .review = status { return true }; return false
        case .unknown: return status == .unknown || status == nil
        }
    }

    @ViewBuilder private func actions(for status: OfflineCaptionCheck.Status, check: OfflineCaptionCheck) -> some View {
        Group {
            switch status {
            case .unknown: Text("Embedded tracks could not be verified.")
            case .missing: Text("Preferred language missing")
            case .missingFile: Text("The downloaded file is missing")
            case .notFound: Text("No subtitles found")
            case .unavailable: Text("Check the title match and subtitle sites.")
            case .failed(let names):
                Text("Subtitle search or download failed")
                Text(verbatim: names.joined(separator: ", "))
            case .review(let files, let unchecked):
                if unchecked { Text("Embedded tracks could not be verified.") }
                Text("Check the release before saving.")
                ForEach(files) { file in
                    Button {
                        selected = file
                        retry = [check]
                    } label: {
                        VStack(alignment: .leading) {
                            Text(verbatim: file.release)
                            Text(verbatim: file.providerName).font(.caption)
                            if file.machineTranslated { Text("Machine translated") }
                            if file.hearingImpaired { Text(verbatim: "SDH") }
                            Label("Save Subtitle", systemImage: "arrow.down.circle")
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .disabled(!retry.isEmpty)
                }
            case .saved: EmptyView()
            }
        }
        .font(.subheadline)
        if status != .saved && status != .missingFile {
            Button("Search Online…") { retry = [check] }
                .disabled(!retry.isEmpty)
        }
    }
}
