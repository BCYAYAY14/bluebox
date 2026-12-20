import Domain
import Downloads
import Foundation
import Metadata

// Automatic downloads and manual retries share the same missing-language check.

enum DownloadSubtitles {
    /// The language to fetch for `record`, or nil when it already has one in
    /// it (a debrid or Jellyfin download can bring its own).
    static func languageToFetch(preferred: String?, record: DownloadRecord) -> String? {
        guard let preferred, !preferred.isEmpty else { return nil }
        let has = record.subtitleFiles.contains { $0.languageCode.map { AppModel.sameLanguage($0, preferred) } ?? false }
        return has ? nil : preferred
    }

    /// Human-made before machine-translated, then the most downloaded (the search's order).
    static func best(_ results: [SubtitleSearchResult], language: String) -> SubtitleSearchResult? {
        results.filter { $0.language.map { AppModel.sameLanguage($0, language) } ?? false }
            .min { ($0.machineTranslated ? 1 : 0, -$0.downloadCount) < ($1.machineTranslated ? 1 : 0, -$1.downloadCount) }
    }
}

extension AppModel {
    func fetchSubtitles(for record: DownloadRecord) async {
        guard downloadSettings.fetchSubtitles, let check = captionCheck(record) else { return }
        await checkCaptions(check, search: true)
    }

    func captionCheck(_ record: DownloadRecord) -> OfflineCaptionCheck? {
        guard record.state == .completed, record.isOwned(by: currentProfileID),
              let language = subtitleStyle.preferredLanguage, !language.isEmpty else { return nil }
        return OfflineCaptionCheck(id: record.id, created: record.createdAt, profile: currentProfileID, language: language)
    }

    func checkCaptions(_ check: OfflineCaptionCheck, search: Bool, selection: OnlineSubtitle? = nil) async {
        let checks = offlineCaptions
        guard let record = downloads.record(id: check.id), captionCheck(record) == check,
              checks.busy.insert(check).inserted else { return }
        defer { checks.busy.remove(check) }
        guard let url = downloads.fileURL(record), FileManager.default.fileExists(atPath: url.path) else {
            checks.results[check] = .missingFile
            return
        }
        let lang = check.language
        let status = await OfflineCaptionCheck.inspect(record, url: url, language: lang, downloads: downloads)
        guard !Task.isCancelled, captionCheck(record) == check else { return }
        if status == .saved {
            checks.results[check] = status
            return
        }
        if !search {
            if case .review(let files, _) = checks.results[check] {
                let allowed = files.filter { canUseSubtitle($0) }
                if !allowed.isEmpty {
                    checks.results[check] = .review(allowed, unchecked: status == .unknown)
                    return
                }
            } else if case .failed = checks.results[check] { return }
            else if checks.results[check] == .notFound { return }
            checks.results[check] = status
            return
        }
        guard let key = record.mediaKey, canSearchSubtitlesOnline(for: key) else {
            checks.results[check] = .unavailable
            return
        }
        let best: OnlineSubtitle
        if let selection {
            guard canUseSubtitle(selection), selection.language.map({ Self.sameLanguage($0, lang) }) == true else {
                checks.results[check] = .unavailable
                return
            }
            best = selection
        } else {
            let found = await searchAllSubtitles(for: key, release: record.releaseName, title: record.title)
            guard !Task.isCancelled, captionCheck(record) == check else { return }
            let matches = found.results.filter { $0.language.map { Self.sameLanguage($0, lang) } ?? false }
            guard let first = matches.first else {
                checks.results[check] = found.failures.isEmpty ? .notFound : .failed(found.failures)
                return
            }
            // Don't commit to a different cut, or a second copy of an unknown track.
            guard status == .missing, check.matches(first, release: record.releaseName) else {
                checks.results[check] = .review(matches, unchecked: status == .unknown)
                return
            }
            best = first
        }
        do {
            let fileURL = try await downloadSubtitle(best)
            guard !Task.isCancelled, let current = downloads.record(id: check.id), captionCheck(current) == check else { return }
            for file in current.subtitleFiles where file.languageCode.map({ Self.sameLanguage($0, lang) }) == true {
                if await SubtitlePayload.isPlayable(downloads.subtitleURL(file)) {
                    checks.results[check] = .saved
                    return
                }
            }
            guard !Task.isCancelled, canUseSubtitle(best),
                  let latest = downloads.record(id: check.id), captionCheck(latest) == check else { return }
            let data = try Data(contentsOf: fileURL)
            let ext = fileURL.pathExtension.isEmpty ? "srt" : fileURL.pathExtension.lowercased()
            let name = Locale.current.localizedString(forLanguageCode: lang) ?? lang
            try downloads.addSubtitle(data, languageCode: lang, label: "\(name) (\(best.providerName))", format: ext, to: record.id)
            checks.results[check] = .saved
        } catch {
            checks.results[check] = .failed([best.providerName])
        }
    }
}
