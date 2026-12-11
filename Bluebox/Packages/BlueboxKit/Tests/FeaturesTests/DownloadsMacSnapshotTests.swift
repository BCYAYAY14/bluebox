#if os(macOS)
import AppKit
@testable import Features
import Domain
import Foundation
import SwiftUI
import Testing

/// Renders the Downloads screens in an offscreen Mac window with the review
/// library (some finished, some downloading, one waiting for Wi-Fi) and saves
/// a PNG of each, for design review without opening a second Bluebox. Runs
/// only when /tmp/bluebox-downloads-shots/mac exists.
@MainActor
@Suite struct DownloadsMacSnapshotTests {
    nonisolated static let folder = "/tmp/bluebox-downloads-shots/mac"

    @Test(.enabled(if: FileManager.default.fileExists(atPath: DownloadsMacSnapshotTests.folder)))
    func snapshotDownloads() async throws {
        let app = AppModel.demo()
        await app.bootstrap()
        await app.seedScreensForReview()
        let harbor = MediaKey.series(tmdbID: 9_100_001), orbit = MediaKey.series(tmdbID: 9_100_002)
        try await shoot("01-downloads", width: 1200, height: 900, app) { DownloadsView() }
        try await shoot("02-downloads-narrow", width: 760, height: 900, app) { DownloadsView() }
        try await shoot("03-queue", width: 1200, height: 800, app) { DownloadQueueView() }
        try await shoot("04-show-harbor", width: 1200, height: 900, app) {
            DownloadedShowView(seriesKey: harbor, title: "Harbor Lights", artworkURL: nil)
        }
        try await shoot("05-show-orbit", width: 1200, height: 900, app) {
            DownloadedShowView(seriesKey: orbit, title: "The Long Orbit", artworkURL: nil)
        }
        try await shoot("07-rules-sheet", width: 520, height: 760, app) {
            ShowDownloadRulesSheet(series: harbor, showName: "Harbor Lights")
        }
        try await shoot("08-show-narrow", width: 700, height: 900, app) {
            DownloadedShowView(seriesKey: harbor, title: "Harbor Lights", artworkURL: nil)
        }
        let empty = AppModel.demo(seed: false)
        await empty.bootstrap()
        try await shoot("06-downloads-empty", width: 1200, height: 700, empty) { DownloadsView() }
    }

    private func shoot<V: View>(_ name: String, width: CGFloat, height: CGFloat, _ app: AppModel,
                                @ViewBuilder _ page: () -> V) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let root = NavigationStack { page() }
            .environment(\.usesTopNav, true)
            .environment(app)
            .blueboxMenuHost()
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(2500))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(Self.folder)/\(name).png"))
        }
        window.orderOut(nil)
    }
}
#endif
