import SwiftUI

// Bluebox's own dropdown menus: a solid grey panel anchored under its button,
// in place of the stock system `Menu`.
//
//     BlueboxMenu("Profile") {
//         BlueboxMenuSection("Who's Watching") {
//             for p in profiles {
//                 BlueboxMenuButton(p.name, avatar: p.symbol, color: p.color, checked: p.id == current) { … }
//             }
//         }
//         BlueboxMenuButton("Settings…", systemImage: "gearshape", shortcut: "⌘,") { … }
//         BlueboxMenuNote("Library on this device")
//     } label: { Avatar() }
//
// For a trigger you draw yourself (a split button, say) use
// `.blueboxMenu(isPresented:) { … }` on it.
//
// Panels draw in a layer installed once near the root with `.blueboxMenuHost()`,
// so they float over the top bar and everything else and can't be clipped.
// Without a host (a sheet, another window) the panel falls back to a popover.
//
// Mac: hover highlights, ↑/↓ and Home/End move, Return or Space picks, typing
// a letter jumps, Esc or a click outside closes. iOS: press highlight and a
// light haptic on open and pick. VoiceOver reads it as a modal group of buttons.

// MARK: - Content

/// One line of a menu.
public enum BlueboxMenuEntry {
    case item(BlueboxMenuItem)
    /// Starts a group: a separator above it (unless it's first) and an optional small header.
    case section(String?)
    case divider
    /// Non-interactive text, such as a status line.
    case note(String)
    /// What the menu is about, at its top: a title in full weight and a line
    /// of detail ("Sintel" / "2010 · Film · 15 min").
    case title(String, subtitle: String?)
    /// A highlighted status block: a symbol, a headline, an explanation and
    /// an optional fix, e.g. "Not syncing since 14:02 … Sign In Again".
    case alert(BlueboxMenuAlert)
    /// A row of big avatars, one click each (the profile menu's switcher).
    case avatars([BlueboxMenuAvatar])
}

/// One avatar in a menu's avatar row.
public struct BlueboxMenuAvatar: Identifiable {
    public var id: String
    public var title: String
    public var symbol: String
    public var color: Color
    public var isCurrent: Bool
    public var isLocked: Bool
    /// Shown in the tooltip ("⌃⌘2").
    public var shortcut: String?
    public var action: @MainActor () -> Void

    public init(id: String, title: String, symbol: String, color: Color, isCurrent: Bool, isLocked: Bool = false,
                shortcut: String? = nil, action: @escaping @MainActor () -> Void) {
        self.id = id; self.title = title; self.symbol = symbol; self.color = color
        self.isCurrent = isCurrent; self.isLocked = isLocked; self.shortcut = shortcut; self.action = action
    }
}

public struct BlueboxMenuAvatarRow: BlueboxMenuElement {
    let avatars: [BlueboxMenuAvatar]
    public init(_ avatars: [BlueboxMenuAvatar]) { self.avatars = avatars }
    public var entries: [BlueboxMenuEntry] { avatars.isEmpty ? [] : [.avatars(avatars)] }
}

/// A status block at the top of a menu, with one fix.
public struct BlueboxMenuAlert {
    public var systemImage: String
    public var title: String
    public var message: String?
    public var actionTitle: String?
    public var action: (@MainActor () -> Void)?

    public init(systemImage: String = "exclamationmark.circle.fill", title: String, message: String? = nil,
                actionTitle: String? = nil, action: (@MainActor () -> Void)? = nil) {
        self.systemImage = systemImage; self.title = title; self.message = message
        self.actionTitle = actionTitle; self.action = action
    }
}

/// The menu's subject: a title and a line of detail.
public struct BlueboxMenuTitle: BlueboxMenuElement {
    let title: String
    let subtitle: String?
    public init(_ title: String, subtitle: String? = nil) { self.title = title; self.subtitle = subtitle }
    public var entries: [BlueboxMenuEntry] { [.title(title, subtitle: subtitle)] }
}

public struct BlueboxMenuAlertBlock: BlueboxMenuElement {
    let alert: BlueboxMenuAlert
    public init(_ alert: BlueboxMenuAlert) { self.alert = alert }
    public var entries: [BlueboxMenuEntry] { [.alert(alert)] }
}

public struct BlueboxMenuItem {
    public enum Leading {
        case none
        case symbol(String)
        /// A profile-style badge: a rounded square in `color` with a symbol.
        case avatar(symbol: String, color: Color)
    }

    public var title: String
    public var subtitle: String?
    public var leading: Leading
    public var isChecked: Bool
    public var isDestructive: Bool
    public var isDisabled: Bool
    /// Shown trailing, for reference only ("⌘,"). The real shortcut lives in the app's commands.
    public var shortcut: String?
    public var action: @MainActor () -> Void
}

/// Anything that can sit in a `BlueboxMenu` builder.
public protocol BlueboxMenuElement {
    var entries: [BlueboxMenuEntry] { get }
}

extension BlueboxMenuEntry: BlueboxMenuElement {
    public var entries: [BlueboxMenuEntry] { [self] }
}

/// A menu item.
public struct BlueboxMenuButton: BlueboxMenuElement {
    let item: BlueboxMenuItem
    public var entries: [BlueboxMenuEntry] { [.item(item)] }

    public init(_ title: String, systemImage: String? = nil, subtitle: String? = nil, checked: Bool = false,
                role: ButtonRole? = nil, disabled: Bool = false, shortcut: String? = nil,
                action: @escaping @MainActor () -> Void) {
        item = BlueboxMenuItem(title: title, subtitle: subtitle, leading: systemImage.map { .symbol($0) } ?? .none,
                               isChecked: checked, isDestructive: role == .destructive, isDisabled: disabled,
                               shortcut: shortcut, action: action)
    }

    /// An item led by a profile-style badge.
    public init(_ title: String, avatar symbol: String, color: Color, subtitle: String? = nil, checked: Bool = false,
                action: @escaping @MainActor () -> Void) {
        item = BlueboxMenuItem(title: title, subtitle: subtitle, leading: .avatar(symbol: symbol, color: color),
                               isChecked: checked, isDestructive: false, isDisabled: false, shortcut: nil, action: action)
    }
}

/// A group of items with an optional header; separated from what's above it.
public struct BlueboxMenuSection: BlueboxMenuElement {
    public let entries: [BlueboxMenuEntry]
    public init(_ title: String? = nil, @BlueboxMenuBuilder _ content: () -> [BlueboxMenuEntry]) {
        entries = [.section(title)] + content()
    }
}

public struct BlueboxMenuDivider: BlueboxMenuElement {
    public init() {}
    public var entries: [BlueboxMenuEntry] { [.divider] }
}

public struct BlueboxMenuNote: BlueboxMenuElement {
    let text: String
    public init(_ text: String) { self.text = text }
    public var entries: [BlueboxMenuEntry] { [.section(nil), .note(text)] }
}

@resultBuilder
public enum BlueboxMenuBuilder {
    public static func buildExpression(_ e: some BlueboxMenuElement) -> [BlueboxMenuEntry] { e.entries }
    public static func buildExpression(_ e: [BlueboxMenuEntry]) -> [BlueboxMenuEntry] { e }
    public static func buildBlock(_ parts: [BlueboxMenuEntry]...) -> [BlueboxMenuEntry] { parts.flatMap { $0 } }
    public static func buildOptional(_ e: [BlueboxMenuEntry]?) -> [BlueboxMenuEntry] { e ?? [] }
    public static func buildEither(first e: [BlueboxMenuEntry]) -> [BlueboxMenuEntry] { e }
    public static func buildEither(second e: [BlueboxMenuEntry]) -> [BlueboxMenuEntry] { e }
    public static func buildArray(_ parts: [[BlueboxMenuEntry]]) -> [BlueboxMenuEntry] { parts.flatMap { $0 } }
    public static func buildLimitedAvailability(_ e: [BlueboxMenuEntry]) -> [BlueboxMenuEntry] { e }
}

// MARK: - Trigger

/// A button that opens a Bluebox menu. Drop-in for SwiftUI's `Menu`.
public struct BlueboxMenu<Label: View>: View {
    let title: String
    let content: @MainActor () -> [BlueboxMenuEntry]
    let label: Label
    @State private var isPresented = false
    @State private var returningFocus = false
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool

    /// - Parameter title: names the menu for VoiceOver.
    public init(_ title: String, @BlueboxMenuBuilder content: @escaping @MainActor () -> [BlueboxMenuEntry],
                @ViewBuilder label: () -> Label) {
        self.title = title; self.content = content; self.label = label()
    }

    public var body: some View {
        Button { isPresented.toggle() } label: { label }
            .buttonStyle(MenuTriggerStyle(isOpen: isPresented))
            #if os(tvOS)
            .modifier(TelevisionControl(kind: "menu", label: title) { isPresented.toggle() })
            #endif
            .focused($focused)
            .accessibilityFocused($accessibilityFocused)
            .modifier(BlueboxMenuAnchor(isPresented: $isPresented, title: title, content: content,
                                        onBack: { returningFocus = true }))
            .onChange(of: returningFocus) { _, requested in
                // Wait for the host to re-enable the page before asking for focus.
                guard requested else { return }
                returningFocus = false
                guard !isPresented else { return }
                focused = true
                accessibilityFocused = true
            }
            .accessibilityHint("Opens a menu")
    }
}

/// Dims a trigger while pressed or while its menu is open.
private struct MenuTriggerStyle: ButtonStyle {
    let isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : isOpen ? 0.8 : 1)
            #if os(iOS)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            #endif
            .animation(Motion.press, value: configuration.isPressed)
            .tvFocus(.row)
    }
}

public extension View {
    /// Shows a Bluebox menu anchored to this view while `isPresented` is true.
    func blueboxMenu(isPresented: Binding<Bool>, title: String = "Menu",
                     @BlueboxMenuBuilder content: @escaping @MainActor () -> [BlueboxMenuEntry]) -> some View {
        modifier(BlueboxMenuAnchor(isPresented: isPresented, title: title, content: content))
    }

    /// Installs the layer menus draw in. Put it once, outermost, on each window's root view.
    func blueboxMenuHost() -> some View { modifier(BlueboxMenuHost()) }
}

// MARK: - Presentation

@MainActor @Observable
final class BlueboxMenuPresenter {
    struct Active {
        let id: UUID
        var anchor: CGRect
        let title: String
        let content: @MainActor () -> [BlueboxMenuEntry]
        let onDismiss: @MainActor (_ returnFocus: Bool) -> Void
    }

    var active: Active?

    func present(_ a: Active) {
        if let old = active, old.id != a.id { old.onDismiss(false) }
        active = a
    }

    func dismiss(_ id: UUID? = nil, returnFocus: Bool = false) {
        guard let a = active, id == nil || a.id == id else { return }
        active = nil
        a.onDismiss(returnFocus)
    }

    func move(_ id: UUID, to anchor: CGRect) {
        if active?.id == id, active?.anchor != anchor { active?.anchor = anchor }
    }
}

extension EnvironmentValues {
    @Entry var blueboxMenuPresenter: BlueboxMenuPresenter? = nil
}

/// Not observable on purpose: writing it never re-renders anything.
final class AnchorBox {
    /// Where the anchor is, measured only while its menu is open.
    var frame: CGRect?
    /// Asked to open and waiting for the first measurement to place it.
    var opening = false
}

private struct BlueboxMenuAnchor: ViewModifier {
    @Environment(\.blueboxMenuPresenter) private var presenter
    @Binding var isPresented: Bool
    let title: String
    let content: @MainActor () -> [BlueboxMenuEntry]
    var onBack: (@MainActor () -> Void)? = nil
    @State private var id = UUID()
    /// Where the anchor is, in a plain box, so measuring it never re-renders the card.
    @State private var box = AnchorBox()

    func body(content view: Content) -> some View {
        if let presenter {
            view
                // Measured only while the menu is open: one or two anchors sit on
                // every poster, and following them all cost work on every frame
                // of a scroll. A background, so adding it leaves the view as it is;
                // its first measurement places the menu, later ones move it along.
                .background {
                    if isPresented {
                        Color.clear
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { new in
                                box.frame = new
                                if presenter.active?.id == id { presenter.move(id, to: new) } else { openIfReady(presenter) }
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onChange(of: isPresented) { _, open in
                    if open {
                        box.opening = true
                        openIfReady(presenter)
                    } else {
                        box.opening = false
                        box.frame = nil
                        presenter.dismiss(id)
                    }
                }
                .onDisappear { presenter.dismiss(id) }
        } else {
            view.popover(isPresented: $isPresented, arrowEdge: .bottom) {
                BlueboxMenuPanel(title: title, entries: content(), dismiss: { isPresented = false },
                                 back: { isPresented = false; onBack?() }, inPopover: true)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    /// Opens the menu once it's been asked for and the anchor has been
    /// measured, whichever of the two comes second.
    private func openIfReady(_ presenter: BlueboxMenuPresenter) {
        guard box.opening, let frame = box.frame else { return }
        box.opening = false
        presenter.present(.init(id: id, anchor: frame, title: title, content: content) { returnFocus in
            isPresented = false
            if returnFocus { onBack?() }
        })
    }
}

private struct BlueboxMenuHost: ViewModifier {
    @State private var presenter = BlueboxMenuPresenter()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            #if os(tvOS)
            // Focus can't be held by an app on the TV, only kept from leaving:
            // with the page switched off, it stays in the open menu.
            .disabled(presenter.active != nil)
            #endif
            .environment(\.blueboxMenuPresenter, presenter)
            .overlay {
                // The outer reader keeps to the safe area, the inner one fills the
                // window: menus are placed in the first, and the click-catcher covers the second.
                GeometryReader { safe in
                    let safeFrame = safe.frame(in: .global)
                    GeometryReader { proxy in
                        let window = proxy.frame(in: .global)
                        let origin = window.origin
                        ZStack {
                            if let active = presenter.active {
                                // Clicks outside close the menu (and, like a system menu, go no further).
                                Color.black.opacity(0.29)
                                    .transition(.opacity)
                                    .contentShape(Rectangle())
                                    .onTapGesture { presenter.dismiss(active.id) }
                                    .accessibilityHidden(true)
                                MenuPlacement(anchor: active.anchor.offsetBy(dx: -origin.x, dy: -origin.y),
                                              area: safeFrame.offsetBy(dx: -origin.x, dy: -origin.y)) {
                                    BlueboxMenuPanel(title: active.title, entries: active.content(),
                                                     dismiss: { presenter.dismiss(active.id) },
                                                     back: { presenter.dismiss(active.id, returnFocus: true) })
                                }
                                .id(active.id)
                                .transition(transition(for: active.anchor, in: window))
                            }
                        }
                        .animation(Motion.popover(reduceMotion), value: presenter.active?.id)
                    }
                    .ignoresSafeArea()
                }
            }
            #if os(iOS)
            .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: presenter.active?.id) { _, new in new != nil }
            #endif
    }

    private func transition(for anchor: CGRect, in window: CGRect) -> AnyTransition {
        // The layout fills the window, so the same pivot works above, below
        // and beside the button without guessing the height of a scrolling menu.
        let pivot = BlueboxMenuPlacement.pivot(anchor: anchor, in: window)
        return .asymmetric(insertion: Motion.pop(reduceMotion, scale: 0.94, anchor: pivot), removal: .opacity)
    }
}

/// Places the panel with `BlueboxMenuPlacement` inside `area`, the host's
/// safe area (clear of the status bar, notch, home indicator, a Mac window's
/// title bar and the keyboard), measured in the host's own coordinates.
private struct MenuPlacement: Layout {
    let anchor: CGRect
    let area: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let panel = subviews.first else { return }
        let area = self.area.offsetBy(dx: bounds.minX, dy: bounds.minY).intersection(bounds)
        let usable = area.isNull || area.isEmpty ? bounds : area
        let anchor = self.anchor.offsetBy(dx: bounds.minX, dy: bounds.minY)
        let room = BlueboxMenuPlacement.room(anchor: anchor, in: usable)
        let natural = panel.sizeThatFits(.init(width: nil, height: max(room.below, room.above, 0)))
        var frame = BlueboxMenuPlacement.frame(anchor: anchor, natural: natural, in: usable)
        // Asked again at the size it will get, in case it's shorter than offered (a scrolling list).
        let size = panel.sizeThatFits(.init(frame.size))
        frame.size.height = min(size.height, frame.height)
        panel.place(at: frame.origin, proposal: .init(frame.size))
    }
}

/// Where a menu goes, worked out without any views so it can be tested.
///
/// Under its anchor, or above when it doesn't fit below and there's more room
/// above; lined up with the anchor's leading edge, or its trailing edge on
/// the right half; and always wholly inside `area`, however close the anchor
/// is to an edge or even if it has scrolled out of sight. When neither side
/// has room for a useful list (an anchor as tall as the screen), it sits over
/// the anchor instead.
enum BlueboxMenuPlacement {
    #if os(tvOS)
    static let margin: CGFloat = 80  // clear of the TV's overscan
    static let gap: CGFloat = 20
    #else
    static let margin: CGFloat = 8
    static let gap: CGFloat = 6
    #endif
    /// The least room worth opening into: below this it covers the anchor.
    static let minimumRoom: CGFloat = 120

    static func pivot(anchor: CGRect, in window: CGRect) -> UnitPoint {
        guard window.width > 0, window.height > 0 else { return .center }
        return UnitPoint(x: min(1, max(0, (anchor.midX - window.minX) / window.width)),
                         y: min(1, max(0, (anchor.midY - window.minY) / window.height)))
    }

    /// Space for the menu below and above the anchor, once both are held inside `area`.
    static func room(anchor: CGRect, in area: CGRect,
                     margin: CGFloat = margin, gap: CGFloat = gap) -> (below: CGFloat, above: CGFloat) {
        let inner = area.insetBy(dx: margin, dy: margin)
        let a = held(anchor, in: inner)
        return (inner.maxY - a.maxY - gap, a.minY - gap - inner.minY)
    }

    /// The menu's frame: `natural` is the size it would like, which this may shrink to fit.
    static func frame(anchor: CGRect, natural: CGSize, in area: CGRect,
                      margin: CGFloat = margin, gap: CGFloat = gap) -> CGRect {
        let inner = area.insetBy(dx: min(margin, area.width / 2), dy: min(margin, area.height / 2))
        let a = held(anchor, in: inner)
        let (below, above) = room(anchor: anchor, in: area, margin: margin, gap: gap)
        let width = max(0, min(natural.width, inner.width))
        let wanted = max(0, min(natural.height, inner.height))

        var y: CGFloat
        var height: CGFloat
        if wanted <= below || (below >= above && below >= min(wanted, minimumRoom)) {
            height = min(wanted, below)
            y = a.maxY + gap
        } else if above >= min(wanted, minimumRoom) {
            height = min(wanted, above)
            y = a.minY - gap - height
        } else {
            height = wanted
            y = a.maxY + gap
        }
        y = min(max(y, inner.minY), inner.maxY - height)

        var x = anchor.midX > area.midX ? anchor.maxX - width : anchor.minX
        x = min(max(x, inner.minX), inner.maxX - width)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The anchor pulled inside `inner`, so one that's scrolled partly or wholly
    /// out of sight still has its menu open from the nearest edge.
    private static func held(_ anchor: CGRect, in inner: CGRect) -> CGRect {
        let minY = min(max(anchor.minY, inner.minY), inner.maxY)
        let maxY = min(max(anchor.maxY, inner.minY), inner.maxY)
        return CGRect(x: anchor.minX, y: minY, width: anchor.width, height: maxY - minY)
    }
}

// MARK: - Panel

struct BlueboxMenuPanel: View {
    let title: String
    let entries: [BlueboxMenuEntry]
    let dismiss: @MainActor () -> Void
    let back: @MainActor () -> Void
    var inPopover = false

    /// The highlighted item, kept where a remote can move it too (`BlueboxMenuRemote`).
    @State private var driver = BlueboxMenuDriver()
    private var highlighted: Int? {
        get { driver.highlighted }
        nonmutating set { driver.highlighted = newValue }
    }
    @FocusState private var focused: Bool
    #if os(tvOS)
    /// The focused row: the remote moves focus itself, starting on the first.
    @FocusState private var tvRow: Int?
    #endif
    @Environment(\.colorSchemeContrast) private var contrast

    #if os(tvOS)
    // Read from the sofa: wide enough for a row's second line, with room round the focused row.
    static let radius: CGFloat = 32
    static let inset: CGFloat = 22
    static let minWidth: CGFloat = 640, maxWidth: CGFloat = 880
    static let rowGap: CGFloat = 6
    #else
    static let rowGap: CGFloat = 0
    static let radius: CGFloat = 12
    static let inset: CGFloat = 6
    static let minWidth: CGFloat = 220, maxWidth: CGFloat = 340
    #endif
    /// Headers, notes and the title line up with the rows' text.
    static let textInset: CGFloat = MenuRow.padding

    var body: some View {
        let rows = layout
        ViewThatFits(in: .vertical) {
            list(rows)
            ScrollView { list(rows) }.scrollIndicators(.automatic)
        }
        .frame(minWidth: Self.minWidth, maxWidth: Self.maxWidth)
        // In the host the placement offers its natural width, or less on a
        // narrow screen (the rows' text truncates); a popover sizes to fit.
        .fixedSize(horizontal: inPopover, vertical: false)
        .background { if !inPopover { surface } }
        .environment(\.colorScheme, .dark)
        #if os(tvOS)
        .focusSection()
        .defaultFocus($tvRow, selectable.first)
        .onChange(of: tvRow) { _, row in
            if let row, highlighted != row { highlighted = row }
        }
        .onChange(of: highlighted) { _, row in
            if let row, tvRow != row { tvRow = row }
        }
        .onExitCommand { back() }
        #else
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        #endif
        .onAppear {
            focused = true
            #if os(tvOS)
            // The button that opened it keeps focus even once switched off:
            // ask for the first row (after this frame, once the rows can take it).
            Task { @MainActor in tvRow = selectable.first }
            #endif
            driver.title = title
            driver.entries = entries
            driver.activateItem = { item in activate(item) }
            driver.close = { [back, dismiss] returnFocus in
                if returnFocus { back() } else { dismiss() }
            }
            BlueboxMenuRemote.opened(driver)
        }
        .onDisappear { BlueboxMenuRemote.closed(driver) }
        .onKeyPress(.downArrow) { step(1); return .handled }
        .onKeyPress(.upArrow) { step(-1); return .handled }
        .onKeyPress(.home) { highlighted = selectable.first; return .handled }
        .onKeyPress(.end) { highlighted = selectable.last; return .handled }
        .onKeyPress(.return) { activateHighlighted() }
        .onKeyPress(.space) { activateHighlighted() }
        .onKeyPress(.escape) { back(); return .handled }
        .onKeyPress(phases: .down) { press in jump(to: press.characters) }
        #if os(macOS)
        .onExitCommand { back() }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("blueboxMenuPanel")
        .accessibilityAction(.escape) { back() }
    }

    /// A solid panel (the OLED finish has no glass): opaque grey, a faint
    /// edge, and a soft shadow to lift it off black.
    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        return ZStack {
            shape.fill(Palette.surface)
            shape.strokeBorder(contrast == .increased ? Color.white.opacity(0.35) : Palette.edge, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.5), radius: 16, y: 12)
    }

    // MARK: Rows

    private enum Row {
        case item(Int, BlueboxMenuItem)
        case header(String)
        case separator
        case note(String)
        case title(String, String?)
        case alert(BlueboxMenuAlert)
        case avatars([BlueboxMenuAvatar])
    }

    /// Entries cleaned up: no separator first, last or doubled.
    private var layout: [Row] {
        var out: [Row] = []
        var pendingSeparator = false
        for (i, e) in entries.enumerated() {
            switch e {
            case .section(let title):
                if !out.isEmpty { pendingSeparator = true }
                if let title {
                    if pendingSeparator { out.append(.separator); pendingSeparator = false }
                    out.append(.header(title))
                }
            case .divider:
                if !out.isEmpty { pendingSeparator = true }
            case .item(let item):
                if pendingSeparator { out.append(.separator); pendingSeparator = false }
                out.append(.item(i, item))
            case .note(let text):
                if pendingSeparator { out.append(.separator); pendingSeparator = false }
                out.append(.note(text))
            case .title(let title, let subtitle):
                if pendingSeparator { out.append(.separator); pendingSeparator = false }
                out.append(.title(title, subtitle))
                pendingSeparator = true  // the subject stands apart from the actions
            case .alert(let alert):
                if pendingSeparator { out.append(.separator); pendingSeparator = false }
                out.append(.alert(alert))
            case .avatars(let avatars):
                if pendingSeparator { out.append(.separator); pendingSeparator = false }
                out.append(.avatars(avatars))
                pendingSeparator = true
            }
        }
        return out
    }

    private var showsLeadingColumn: Bool {
        entries.contains { entry in
            guard case .item(let i) = entry else { return false }
            if case .none = i.leading { return false }
            return true
        }
    }

    private var showsCheckColumn: Bool {
        entries.contains { if case .item(let i) = $0 { i.isChecked } else { false } }
    }

    private func list(_ rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: Self.rowGap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case .item(let index, let item):
                    MenuRow(item: item, highlighted: highlighted == index,
                            leadingColumn: showsLeadingColumn, checkColumn: showsCheckColumn) {
                        activate(item)
                    }
                    #if os(tvOS)
                    .focused($tvRow, equals: index)
                    #endif
                    .onHover { inside in
                        if inside, !item.isDisabled { highlighted = index } else if highlighted == index { highlighted = nil }
                    }
                case .header(let text):
                    Text(text)
                        .font(Self.headerFont)
                        .foregroundStyle(Palette.textTertiary)
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .padding(.horizontal, Self.textInset)
                        .padding(.top, 6).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                case .separator:
                    Rectangle().fill(Palette.separator).frame(height: 1)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .accessibilityHidden(true)
                case .note(let text):
                    Text(text)
                        .font(Self.noteFont)
                        .foregroundStyle(Palette.textTertiary)
                        .padding(.horizontal, Self.textInset).padding(.vertical, 5)
                        .fixedSize(horizontal: false, vertical: true)
                case .title(let title, let subtitle):
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).foregroundStyle(Palette.textPrimary).lineLimit(2)
                        if let subtitle {
                            Text(subtitle).font(Self.noteFont).foregroundStyle(Palette.textTertiary).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, Self.textInset).padding(.top, 4).padding(.bottom, 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                case .alert(let alert):
                    MenuAlertRow(alert: alert, dismiss: dismiss)
                case .avatars(let avatars):
                    MenuAvatarRow(avatars: avatars, dismiss: dismiss)
                }
            }
        }
        .padding(Self.inset)
    }

    #if os(tvOS)
    static let headerFont = Font.caption.weight(.semibold)
    static let noteFont = Font.caption
    #elseif os(macOS)
    static let headerFont = Font.caption2.weight(.semibold)
    static let noteFont = Font.caption
    #else
    static let headerFont = Font.caption.weight(.semibold)
    static let noteFont = Font.footnote
    #endif

    // MARK: Keyboard

    private var selectable: [Int] { driver.selectable }

    private func step(_ delta: Int) { driver.step(delta) }

    private func activateHighlighted() -> KeyPress.Result {
        guard let h = highlighted, case .item(let item) = entries[h] else { return .ignored }
        activate(item)
        return .handled
    }

    /// Typing a letter highlights the next item starting with it.
    private func jump(to characters: String) -> KeyPress.Result {
        guard let c = characters.lowercased().first, c.isLetter || c.isNumber else { return .ignored }
        let list = selectable
        let start = highlighted.flatMap { list.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        let ordered = Array(list[start...] + list[..<start])
        if let hit = ordered.first(where: { if case .item(let i) = entries[$0] { i.title.lowercased().first == c } else { false } }) {
            highlighted = hit
            return .handled
        }
        return .ignored
    }

    private func activate(_ item: BlueboxMenuItem) {
        guard !item.isDisabled else { return }
        dismiss()
        item.action()
    }
}

// MARK: - Remote

/// The open Bluebox menu, for a remote control driving the app (the better
/// remote, 31 Oct 2026): the touch pad moves through its items, a tap picks
/// one, and the phone shows the same list to pick from.
@MainActor public enum BlueboxMenuRemote {
    public struct Item {
        /// Its index among the menu's entries (`BlueboxMenuDriver.pick`).
        public let index: Int
        public let title: String
        public let subtitle: String?
        public let systemImage: String?
        public let checked: Bool
        public let disabled: Bool
        public let destructive: Bool
    }

    /// The menu open now, if any.
    public private(set) static var current: BlueboxMenuDriver?
    /// A menu opened, closed or moved its highlight.
    public static var onChange: (@MainActor () -> Void)?

    static func opened(_ driver: BlueboxMenuDriver) {
        current = driver
        onChange?()
    }

    static func closed(_ driver: BlueboxMenuDriver) {
        guard current === driver else { return }
        current = nil
        onChange?()
    }
}

/// One open menu's items and highlight: what its panel draws, and what a remote drives.
@MainActor @Observable public final class BlueboxMenuDriver {
    public internal(set) var title = ""
    var entries: [BlueboxMenuEntry] = []
    var highlighted: Int? {
        didSet { if highlighted != oldValue, BlueboxMenuRemote.current === self { BlueboxMenuRemote.onChange?() } }
    }
    @ObservationIgnored var activateItem: @MainActor (BlueboxMenuItem) -> Void = { _ in }
    @ObservationIgnored var close: @MainActor (Bool) -> Void = { _ in }

    init() {}

    /// The menu's items (not its headers, notes or separators).
    public var items: [BlueboxMenuRemote.Item] {
        entries.enumerated().compactMap { i, e in
            guard case .item(let item) = e else { return nil }
            let symbol: String? = if case .symbol(let s) = item.leading { s } else if case .avatar(let s, _) = item.leading { s } else { nil }
            return BlueboxMenuRemote.Item(index: i, title: item.title, subtitle: item.subtitle, systemImage: symbol,
                                          checked: item.isChecked, disabled: item.isDisabled, destructive: item.isDestructive)
        }
    }

    /// The highlighted item's index.
    public var highlightedIndex: Int? { highlighted }

    var selectable: [Int] {
        entries.indices.filter { if case .item(let i) = entries[$0] { !i.isDisabled } else { false } }
    }

    /// The next (or previous) item that can be picked, wrapping round.
    public func step(_ delta: Int) {
        let list = selectable
        guard !list.isEmpty else { return }
        guard let current = highlighted, let at = list.firstIndex(of: current) else {
            highlighted = delta > 0 ? list.first : list.last
            return
        }
        highlighted = list[(at + delta + list.count) % list.count]
    }

    /// Picks the highlighted item; with none highlighted yet, highlights the first.
    public func activateHighlighted() {
        guard let h = highlighted else { step(1); return }
        pick(h)
    }

    public func pick(_ index: Int) {
        guard entries.indices.contains(index), case .item(let item) = entries[index] else { return }
        activateItem(item)
    }

    public func dismiss(returnFocus: Bool = false) { close(returnFocus) }
}

private struct MenuRow: View {
    let item: BlueboxMenuItem
    let highlighted: Bool
    let leadingColumn: Bool
    let checkColumn: Bool
    let action: () -> Void

    #if os(tvOS)
    private let minHeight: CGFloat = 88
    private let font = Font.body.weight(.medium)
    private let iconWidth: CGFloat = 44
    static let padding: CGFloat = 26
    private let subtitleLines = 2
    #elseif os(macOS)
    private let minHeight: CGFloat = 28
    private let font = Font.body.weight(.medium)
    private let iconWidth: CGFloat = 18
    static let padding: CGFloat = 10
    private let subtitleLines = 2
    #else
    private let minHeight: CGFloat = 44
    private let font = Font.body
    private let iconWidth: CGFloat = 24
    static let padding: CGFloat = 10
    private let subtitleLines = 2
    #endif

    var body: some View {
        Button(action: action) {
            HStack(spacing: Self.padding) {
                if leadingColumn { leading.frame(width: iconWidth) }
                VStack(alignment: .leading, spacing: Self.padding > 20 ? 6 : 1) {
                    Text(ui: item.title).font(font).lineLimit(1)
                    if let subtitle = item.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(dim(Palette.textTertiary)).lineLimit(subtitleLines)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: Spacing.l)
                if let shortcut = item.shortcut {
                    Text(shortcut).font(.callout).foregroundStyle(Palette.textTertiary).accessibilityHidden(true)
                }
                if checkColumn {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Palette.brandBright)
                        .opacity(item.isChecked ? 1 : 0)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(item.isDestructive ? AnyShapeStyle(Palette.destructive) : text)
            .padding(.horizontal, Self.padding)
            .padding(.vertical, item.subtitle == nil ? 2 : Self.padding / 2)
            .frame(minHeight: minHeight)
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(MenuRowStyle(highlighted: highlighted))
        .disabled(item.isDisabled)
        .opacity(item.isDisabled ? 0.4 : 1)
        .accessibilityAddTraits(item.isChecked ? .isSelected : [])
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: highlighted)
        #endif
    }

    // On the TV the focused row turns its words dark (`TVMenuRowFocus`), so
    // they take their colour from there rather than a fixed white.
    #if os(tvOS)
    private var text: AnyShapeStyle { AnyShapeStyle(.primary) }
    private func dim(_ color: Color) -> AnyShapeStyle { AnyShapeStyle(.secondary) }
    #else
    private var text: AnyShapeStyle { AnyShapeStyle(Palette.textPrimary) }
    private func dim(_ color: Color) -> AnyShapeStyle { AnyShapeStyle(color) }
    #endif

    @ViewBuilder private var leading: some View {
        switch item.leading {
        case .none: Color.clear.frame(height: 1)
        case .symbol(let name):
            Image(systemName: name)
                .font(.body.weight(.medium))
                .foregroundStyle(item.isDestructive ? AnyShapeStyle(Palette.destructive) : dim(Palette.textSecondary))
                .accessibilityHidden(true)
        case .avatar(let symbol, let color):
            let side = iconWidth + 2
            RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
                .fill(color)
                .frame(width: side, height: side)
                .overlay(Image(systemName: symbol).font(.system(size: side * 0.5, weight: .semibold)).foregroundStyle(.white))
                .accessibilityHidden(true)
        }
    }
}

/// Inner radius is concentric with the panel: 12 − 6 = 6. Hover and keyboard
/// highlight is a blue wash; a press deepens it.
private struct MenuRowStyle: ButtonStyle {
    let highlighted: Bool
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        TVMenuRowFocus(label: configuration.label, pressed: configuration.isPressed)
        #else
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: BlueboxMenuPanel.radius - BlueboxMenuPanel.inset, style: .continuous)
                    .fill(configuration.isPressed ? Palette.brand.opacity(0.32) : highlighted ? Palette.wash : .clear)
            }
            .animation(Motion.hover, value: highlighted)
        #endif
    }
}

#if os(tvOS)
/// The TV's own menu focus: the focused row fills white and its words turn
/// dark, lifted a little, like the system's long-press menus.
private struct TVMenuRowFocus<Label: View>: View {
    let label: Label
    let pressed: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        label
            .foregroundStyle(focused ? Color.black : Palette.textPrimary)
            .background {
                RoundedRectangle(cornerRadius: BlueboxMenuPanel.radius - BlueboxMenuPanel.inset, style: .continuous)
                    .fill(.white.opacity(focused ? (pressed ? 0.85 : 1) : 0))
                    .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 14, y: 8)
            }
            .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
            .animation(Motion.focus(reduceMotion), value: focused)
    }
}
#endif

/// The profile menu's switcher: a row of avatars with names under them. The
/// current one has a white ring; locked ones show a padlock by the name.
private struct MenuAvatarRow: View {
    let avatars: [BlueboxMenuAvatar]
    let dismiss: @MainActor () -> Void

    #if os(macOS)
    private let side: CGFloat = 40
    #else
    private let side: CGFloat = 48
    #endif

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(avatars) { a in
                MenuAvatarButton(avatar: a, side: side) {
                    dismiss()
                    a.action()
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 6).padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Who's Watching")
        .accessibilityIdentifier("menuAvatars")
    }
}

private struct MenuAvatarButton: View {
    let avatar: BlueboxMenuAvatar
    let side: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: side * 0.2, style: .continuous)
                    .fill(LinearGradient(colors: [avatar.color, avatar.color.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: side, height: side)
                    .overlay(Image(systemName: avatar.symbol).font(.system(size: side * 0.5, weight: .semibold)).foregroundStyle(.white))
                    .overlay {
                        RoundedRectangle(cornerRadius: side * 0.2 + 3, style: .continuous)
                            .strokeBorder(.white.opacity(avatar.isCurrent ? 1 : hovering ? 0.5 : 0), lineWidth: 2)
                            .padding(-3)
                    }
                HStack(spacing: 3) {
                    if avatar.isLocked { Image(systemName: "lock.fill").font(.system(size: 8, weight: .bold)) }
                    Text(avatar.title).lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(avatar.isCurrent || hovering ? Palette.textPrimary : Palette.textSecondary)
            }
            .frame(width: side + 22)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .help(avatar.shortcut.map { "\(avatar.title) (\($0))" } ?? avatar.title)
        .accessibilityLabel(avatar.isLocked ? "\(avatar.title), locked" : avatar.title)
        .accessibilityAddTraits(avatar.isCurrent ? .isSelected : [])
        .accessibilityIdentifier("menuAvatar.\(avatar.title)")
    }
}

/// A status block in a menu: amber symbol, headline, explanation, and one
/// fix as a blue text button. Picking the fix closes the menu.
private struct MenuAlertRow: View {
    let alert: BlueboxMenuAlert
    let dismiss: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: alert.systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.caution)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(alert.title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = alert.message {
                    Text(ui: message).font(.caption).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let title = alert.actionTitle, let action = alert.action {
                    Button {
                        dismiss()
                        action()
                    } label: {
                        Text(ui: title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.brandBright)
                            .frame(minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("menuAlert.action")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: 300, alignment: .leading)
        .background(Palette.caution.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: BlueboxMenuPanel.radius - BlueboxMenuPanel.inset, style: .continuous))
        .padding(.bottom, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menuAlert")
    }
}

public extension Palette {
    /// Destructive menu items and buttons: a soft red that passes 4.5:1 on the menu surface.
    static let destructive = Color(red: 1.0, green: 0.45, blue: 0.45)
    /// Something needs attention but nothing is broken (sync paused): amber,
    /// the one warm colour, used sparingly.
    static let caution = Color(red: 0.91, green: 0.71, blue: 0.36)
}

