import SwiftUI

#if os(tvOS)
// SwiftUI modifiers that tvOS doesn't have, as no-ops, so the shared screens
// compile for the Apple TV unchanged. tvOS has no pointer and no keyboard
// shortcuts; its screens use focus instead.
public extension View {
    /// There's no pointer on tvOS, so nothing is ever hovered.
    func onHover(perform action: @escaping (Bool) -> Void) -> some View { self }
    func onContinuousHover(perform action: @escaping (TVHoverPhase) -> Void) -> some View { self }

    /// tvOS has no popovers: what would point at a button opens as a sheet.
    func popover<Content: View>(isPresented: Binding<Bool>, arrowEdge: Edge? = nil,
                                @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented, content: content)
    }

    /// The Siri Remote has no keyboard to press shortcuts on.
    func keyboardShortcut(_ key: KeyEquivalent, modifiers: EventModifiers = .command) -> some View { self }
    func keyboardShortcut(_ shortcut: TVKeyboardShortcut?) -> some View { self }

    /// Nothing can select text on a TV.
    func textSelection(_ selectability: TVTextSelectability) -> some View { self }

    /// tvOS lists have no separators or background to hide.
    func listRowSeparator(_ visibility: Visibility, edges: VerticalEdge.Set = .all) -> some View { self }
    func scrollContentBackground(_ visibility: Visibility) -> some View { self }
    func listRowSeparatorTint(_ color: Color?, edges: VerticalEdge.Set = .all) -> some View { self }

    /// Nothing swipes on a TV; a row's actions need another way in (a long press).
    func swipeActions<T: View>(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true,
                               @ViewBuilder content: () -> T) -> some View { self }
}

public extension ToolbarContent {
    /// tvOS toolbars have no glass to hide.
    func sharedBackgroundVisibility(_ visibility: Visibility) -> some ToolbarContent { self }
}

/// Stands in for `HoverPhase`, which tvOS lacks, so `onContinuousHover`'s closures compile.
public enum TVHoverPhase { case active(CGPoint), ended }

/// Stands in for `TextSelectability`, which tvOS lacks, so `.textSelection(.enabled)` compiles.
public enum TVTextSelectability { case enabled, disabled }

/// Stands in for `KeyboardShortcut`, which tvOS lacks, so `.keyboardShortcut(.cancelAction)` compiles.
public enum TVKeyboardShortcut { case defaultAction, cancelAction }
#endif

/// A section that opens and closes under its label: the system disclosure
/// group, or on tvOS (which has none) a focusable label that toggles it.
public struct ExpandableSection<Label: View, Content: View>: View {
    @Binding var isExpanded: Bool
    let content: Content
    let label: Label

    public init(isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        _isExpanded = isExpanded; self.content = content(); self.label = label()
    }

    public var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 0) {
            Button { isExpanded.toggle() } label: {
                HStack {
                    label
                    Spacer(minLength: 0)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                }
            }
            if isExpanded { content }
        }
        #else
        DisclosureGroup(isExpanded: $isExpanded) { content } label: { label }
        #endif
    }
}

/// How a focused control looks on Apple TV (the Apple TV page, question 3).
public enum TVFocusLook {
    /// Posters, cards and buttons: lifted, with a deeper shadow and a sheen.
    case lift
    /// Full-width rows (Settings, menus, episodes): a light fill behind, barely scaled.
    case row
}

public extension View {
    /// Shows Apple TV focus on a custom button style, which turns the
    /// system's own focus effect off. Put it in the style's body, where
    /// `isFocused` is the button's. Does nothing on iOS and the Mac.
    func tvFocus(_ look: TVFocusLook = .lift) -> some View {
        #if os(tvOS)
        modifier(TVFocusEffect(look: look))
        #else
        self
        #endif
    }
}

#if os(tvOS)
private struct TVFocusEffect: ViewModifier {
    let look: TVFocusLook
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        switch look {
        case .lift:
            content
                .overlay {
                    LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0)], startPoint: .topLeading, endPoint: .center)
                        .mask(content)
                        .opacity(focused ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .scaleEffect(focused && !reduceMotion ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.6 : 0), radius: focused ? 24 : 0, y: focused ? 16 : 0)
                // Reduce Motion: no lift, so a ring shows where focus is instead.
                .overlay {
                    if reduceMotion && focused {
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(.white, lineWidth: 4)
                    }
                }
                .animation(Motion.focus(reduceMotion), value: focused)
        case .row:
            content
                .background {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(.white.opacity(focused ? 0.2 : 0))
                        .overlay {
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .strokeBorder(.white.opacity(focused ? 0.75 : 0), lineWidth: 2)
                        }
                        .padding(-Spacing.s)
                }
                .scaleEffect(focused && !reduceMotion ? 1.02 : 1)
                .animation(Motion.focus(reduceMotion), value: focused)
        }
    }
}
#endif

/// What this kind of device can do, for features that exist everywhere else.
public enum DeviceAbilities {
    /// An Apple TV keeps nothing for long (its storage is a cache the system
    /// may clear), so it offers no downloads: no buttons, no tab, no Settings page.
    public static var downloads: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }
}

#if os(tvOS) && DEBUG
import UIKit

/// Debug only, with -log-focus: each focus move written to /tmp/bluebox-tv-focus.log,
/// for UI tests, which can't see focus inside every SwiftUI layer.
public enum TVFocusLog {
    @MainActor private static var token: NSObjectProtocol?

    @MainActor public static func startIfAsked() {
        guard token == nil, ProcessInfo.processInfo.arguments.contains("-log-focus") else { return }
        let path = "/tmp/bluebox-tv-focus.log"
        try? "".write(toFile: path, atomically: true, encoding: .utf8)
        token = NotificationCenter.default.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main) { note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            let item = context?.nextFocusedItem
            var line = item.map { String(describing: type(of: $0)) } ?? "nil"
            if let item {
                // The nearest view up the focus chain, for a place on screen.
                var env: UIFocusEnvironment? = item
                while let e = env, !(e is UIView) { env = e.parentFocusEnvironment }
                let space: UICoordinateSpace = (env as? UIView) ?? UIScreen.main.coordinateSpace
                let frame = space.convert(item.frame, to: UIScreen.main.coordinateSpace)
                line += " \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
            }
            if false, let item, let space = item.focusItemContainer?.coordinateSpace {
                let frame = space.convert(item.frame, to: UIScreen.main.coordinateSpace)
                line += " \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
            }
            if let label = (item as? NSObject)?.accessibilityLabel { line += " '\(label)'" }
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile(); handle.write(Data((line + "\n").utf8)); try? handle.close()
            }
        }
    }
}
#endif
