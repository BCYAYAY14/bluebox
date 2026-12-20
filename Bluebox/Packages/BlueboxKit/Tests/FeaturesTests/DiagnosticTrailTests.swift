import Domain
@testable import Features
import Foundation
import Testing

@Suite struct DiagnosticTrailTests {
    @Test func boundedHistorySurvivesRelaunch() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let trail = DiagnosticTrail()
        trail.start(at: file)
        for i in 0..<300 { trail.record(.network, .request, .failed, code: i) }
        trail.flush()
        let next = DiagnosticTrail()
        next.start(at: file)
        let entries = next.snapshot()
        #expect(entries.count == 240)
        #expect(entries.first?.message == "request failed code=61")
        #expect(entries.last?.message == "launch started")
        next.clear()
        #expect(next.snapshot().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func exportOmitsErrorPayloadsAndUnknownMetrics() throws {
        let trail = DiagnosticTrail()
        let error = SourceError.unreachable("https://private.example/path?token=fake-secret")
        trail.record(.sources, .resolve, .classify(error), operation: 42, since: .now, source: .plex)
        trail.record(.subtitles, .search, .ok, count: 5, site: .openSubtitles)
        let line = try #require(DiagnosticsLine(raw: #"{"peers":3,"name":"private-title","url":"fake-secret"}"#, fileDate: .now))
        let report = AppLog.report(trail.snapshot(), metrics: [line])
        #expect(report.contains("Last error [sources] resolve unavailable #2a plex"))
        #expect(report.contains("openSubtitles count=5"))
        #expect(report.contains("peers=3"))
        #expect(!report.contains("private"))
        #expect(!report.contains("fake-secret"))
    }

    @Test func diagnosticFailuresAreActionable() {
        #expect(DiagnosticTrail.Result.classify(URLError(.timedOut)) == .timeout)
        #expect(DiagnosticTrail.Result.classify(URLError(.dnsLookupFailed)) == .dns)
        #expect(DiagnosticTrail.Result.classify(SourceError.expired) == .expired)
        #expect(!DiagnosticTrail.Result.classify(CancellationError()).isError)
        #expect(SubtitleLookupError.diagnosis(SubtitleLookupError.limit) == .quota)
    }
}
