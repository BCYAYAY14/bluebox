import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The system share sheet, for a share action inside a Bluebox menu (where a
/// `ShareLink` can't go).
@MainActor
enum ShareSheet {
    #if os(iOS)
    private static var presenter: UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              var top = scene.keyWindow?.rootViewController else { return nil }
        while let presented = top.presentedViewController { top = presented }
        return top
    }

    static func saveVideo(_ url: URL) {
        presenter?.present(UIDocumentPickerViewController(forExporting: [url], asCopy: true), animated: true)
    }
    #endif

    static func present(_ url: URL, removeAfterSharing: Bool = false) {
        #if os(iOS)
        guard let top = presenter else {
            if removeAfterSharing { try? FileManager.default.removeItem(at: url) }
            return
        }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if removeAfterSharing {
            sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
        }
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        top.present(sheet, animated: true)
        #elseif os(macOS)
        guard let view = NSApp.keyWindow?.contentView else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: .zero, of: view, preferredEdge: .minY)
        #endif
    }
}
