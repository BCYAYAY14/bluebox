import DesignSystem
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The "custom colour" swatch. On macOS the system colour well rings itself in
/// the system accent; this is a plain swatch that opens the colour panel.
struct BrandColorWell: View {
    let title: String
    @Binding var color: Color
    var supportsOpacity = true

    var body: some View {
        #if os(macOS)
        MacColorWell(title: title, color: $color, supportsOpacity: supportsOpacity)
        #elseif os(tvOS)
        EmptyView()  // no colour picker on tvOS
        #else
        ColorPicker(title, selection: $color, supportsOpacity: supportsOpacity).labelsHidden()
        #endif
    }
}

#if os(macOS)
private struct MacColorWell: View {
    let title: String
    @Binding var color: Color
    let supportsOpacity: Bool
    @State private var panel = ColorPanelLink()
    @State private var hovering = false

    var body: some View {
        Button {
            panel.open(color: color, supportsOpacity: supportsOpacity) { color = $0 }
        } label: {
            ZStack {
                // Checks under the colour show its opacity.
                Image(systemName: "checkerboard.rectangle").resizable().foregroundStyle(.white.opacity(0.25))
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color)
            }
            .frame(width: 24, height: 24)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(panel.isOpen ? Palette.brand : (hovering ? Palette.textSecondary : Palette.edge),
                              lineWidth: panel.isOpen ? 2 : 1))
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .onDisappear { panel.detach() }
        .help("Choose a colour")
        .accessibilityLabel("\(title), custom colour")
    }
}

/// Points the shared colour panel at one swatch while it's open.
@Observable
@MainActor
private final class ColorPanelLink: NSObject {
    private(set) var isOpen = false
    @ObservationIgnored private var onChange: ((Color) -> Void)?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?

    func open(color: Color, supportsOpacity: Bool, onChange: @escaping (Color) -> Void) {
        let panel = NSColorPanel.shared
        if let previous = Self.owner, previous !== self { previous.isOpen = false; previous.onChange = nil }
        Self.owner = self
        self.onChange = nil  // setting the colour below shouldn't echo back
        panel.showsAlpha = supportsOpacity
        panel.color = NSColor(color)
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        self.onChange = onChange
        isOpen = true
        panel.orderFront(nil)
        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel,
                                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.detach() }
            }
        }
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        onChange?(Color(nsColor: sender.color))
    }

    func detach() {
        isOpen = false
        onChange = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        if Self.owner === self {
            Self.owner = nil
            NSColorPanel.shared.setTarget(nil)
            NSColorPanel.shared.setAction(nil)
        }
    }

    /// The swatch the shared panel reports to (one at a time).
    private static weak var owner: ColorPanelLink?
}
#endif
