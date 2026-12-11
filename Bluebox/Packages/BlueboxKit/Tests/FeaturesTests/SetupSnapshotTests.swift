#if os(macOS)
import AppKit
@testable import Features
import Foundation
@testable import Metadata
import SwiftUI
import Testing

/// Renders the welcome flow's steps and Finish Setting Up in an offscreen
/// window, for design review. Runs only when /tmp/bluebox-setup-shots exists;
/// the taste step needs the network for posters (the showcase catalogue).
@MainActor
@Suite(.serialized) struct SetupSnapshotTests {
    nonisolated static let folder = "/tmp/bluebox-setup-shots"

    @Test(.enabled(if: FileManager.default.fileExists(atPath: SetupSnapshotTests.folder)))
    func snapshotSetup() async throws {
        SampleMetadataProvider.showcase = true
        defer { SampleMetadataProvider.showcase = false }
        let app = AppModel.demo(seed: false)
        await app.bootstrap()
        let steps: [(String, SetupFlow.Step)] = [("1-welcome", .welcome), ("2-returning", .returning), ("3-profile", .profile),
                                                ("4-sources", .sources), ("5-taste", .taste), ("6-notifications", .notifications),
                                                ("7-done", .done)]
        for (name, step) in steps {
            try await snapshot(WelcomeFlowView(start: step) {}.environment(app), size: CGSize(width: 1200, height: 760),
                               name: name, wait: step == .taste ? 5 : 1.5)
        }
        await SetupStatus.shared.refresh(app)
        let card = SetupChecklistCard {}.environment(app).padding(24).frame(width: 760, alignment: .top)
            .background(Color.black)
        try await snapshot(card, size: CGSize(width: 760, height: 330), name: "8-checklist-card", wait: 1)
        try await snapshot(SetupChecklistSheet().environment(app), size: CGSize(width: 480, height: 340), name: "9-checklist-sheet", wait: 1)
    }

    private func snapshot(_ view: some View, size: CGSize, name: String, wait seconds: Double) async throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.setContentSize(size)
        window.orderBack(nil)
        try await Task.sleep(for: .seconds(seconds))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(Self.folder)/\(name).png"))
        window.orderOut(nil)
    }
}
#endif
