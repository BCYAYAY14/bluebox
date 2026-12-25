#if !os(tvOS)
import DesignSystem
import Domain
import Downloads
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let blueboxDownload = UTType(exportedAs: "app.bluebox.download", conformingTo: .data)
}

extension DownloadActions {
    @BlueboxMenuBuilder
    static func transfer(_ record: DownloadRecord, app: AppModel) -> [BlueboxMenuEntry] {
        BlueboxMenuButton("Share Bluebox File…", systemImage: "square.and.arrow.up") {
            Task { await app.shareDownload(record) }
        }
        #if os(iOS)
        BlueboxMenuButton("Save to Files…", systemImage: "folder") {
            guard let url = app.checkedDownloadURL(record) else { return }
            ShareSheet.saveVideo(url)
        }
        #endif
    }
}

struct PendingDownloadImport {
    let url: URL
    let info: DownloadTransfer
}

struct DownloadImportPrompt: ViewModifier {
    let active: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        let pending = app.pendingDownloadImport
        content.alert("Add to Downloads?", isPresented: Binding(
            get: { active && app.pendingDownloadImport != nil },
            set: { if !$0 { app.pendingDownloadImport = nil } }
        ), presenting: pending) { item in
            Button("Add to Downloads") { app.importDownload(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            let size = ByteCountFormatter.string(fromByteCount: item.info.videoBytes, countStyle: .file)
            Text(verbatim: [item.info.title, item.info.subtitle, size, app.currentProfile.name]
                .compactMap { $0 }.joined(separator: "\n"))
        }
    }
}

extension AppModel {
    private func beginTransfer() -> Bool {
        guard !transferringDownload, pendingDownloadImport == nil else {
            showToast(AppToast("Transfer in progress", style: .info))
            return false
        }
        transferringDownload = true
        return true
    }

    func previewDownload(_ url: URL) {
        guard beginTransfer() else { return }
        Task {
            defer { transferringDownload = false }
            do {
                let info = try await Task.detached(priority: .userInitiated) {
                    let scope = url.startAccessingSecurityScopedResource()
                    defer { if scope { url.stopAccessingSecurityScopedResource() } }
                    return try DownloadTransfer.preview(url)
                }.value
                pendingDownloadImport = PendingDownloadImport(url: url, info: info)
            } catch {
                showToast(AppToast("Couldn’t open Bluebox file", style: .error))
            }
        }
    }

    func importDownload(_ item: PendingDownloadImport) {
        pendingDownloadImport = nil
        guard beginTransfer() else { return }
        let profile = currentProfileID
        showToast(AppToast("Importing…", verbatimMessage: item.info.title, style: .info))
        Task {
            defer { transferringDownload = false }
            do {
                let added = try await Task.detached(priority: .userInitiated) { [downloads] in
                    let scope = item.url.startAccessingSecurityScopedResource()
                    defer { if scope { item.url.stopAccessingSecurityScopedResource() } }
                    return try item.info.install(from: item.url, into: downloads, profile: profile)
                }.value
                showToast(AppToast(added ? "Downloaded" : "Already downloaded",
                                   verbatimMessage: item.info.title, style: .success))
            } catch DownloadTransfer.Failure.noSpace {
                showToast(AppToast("Import failed", message: "Your device is out of space. Delete some downloads, or lower the stream cache in Settings › Storage.", style: .error))
            } catch {
                showToast(AppToast("Import failed", verbatimMessage: item.info.title, style: .error))
            }
        }
    }

    func shareDownload(_ record: DownloadRecord) async {
        guard checkedDownloadURL(record) != nil, beginTransfer() else { return }
        defer { transferringDownload = false }
        let title = [record.title, record.subtitle].compactMap { $0 }.joined(separator: " - ")
        let name = String(title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .prefix(48)) + "." + DownloadTransfer.fileExtension
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.blueboxDownload]
        panel.nameFieldStringValue = name
        guard await panel.begin() == .OK, let destination = panel.url else { return }
        #endif
        showToast(AppToast("Preparing file…", verbatimMessage: record.title, style: .info))
        do {
            let file = try await Task.detached(priority: .userInitiated) { [downloads] in
                let fm = FileManager.default
                #if os(macOS)
                let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: destination, create: true)
                defer { try? fm.removeItem(at: folder) }
                #else
                let folder = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                #endif
                let url = folder.appending(path: name)
                try DownloadTransfer.write(record, from: downloads, to: url)
                #if os(macOS)
                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: url)
                } else {
                    try fm.moveItem(at: url, to: destination)
                }
                return destination
                #else
                return url
                #endif
            }.value
            #if os(macOS)
            ShareSheet.present(file)
            showToast(AppToast("Saved", verbatimMessage: file.lastPathComponent, style: .success,
                               actionTitle: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) })
            #else
            ShareSheet.present(file, removeAfterSharing: true)
            #endif
        } catch {
            showToast(AppToast("Couldn’t save file", verbatimMessage: error.localizedDescription, style: .error))
        }
    }
}
#endif
