import DesignSystem
import SwiftUI

/// Building blocks for the player's cards: titled sections, chips for short
/// option lists, sliders with a value and a reset, and key caps that show
/// Mac shortcuts. Touch targets are 44 pt on iOS and compact (28 pt) on the Mac.
@MainActor
enum PanelMetrics {
    #if os(tvOS)
    static var dense = false
    static let control: CGFloat = 72
    static let chipFont = Font.footnote.weight(.semibold)
    static let valueFont = Font.title2.weight(.bold)
    static let showsShortcuts = false
    #elseif os(iOS)
    /// A phone on its side: the cards are short, so their type is a step
    /// smaller; targets stay 44 pt. Set by the player from its stage height.
    static var dense = false
    static let control: CGFloat = 44
    static var chipFont: Font { dense ? .footnote.weight(.semibold) : .subheadline.weight(.semibold) }
    /// The big number in a dial (speed, delays).
    static var valueFont: Font { dense ? .title3.weight(.bold) : .title2.weight(.bold) }
    static let showsShortcuts = false
    #else
    static let dense = false
    static let control: CGFloat = 28
    static let chipFont = Font.callout.weight(.medium)
    static let valueFont = Font.title2.weight(.bold)
    static let showsShortcuts = true
    #endif
    static let cardRadius: CGFloat = 14
    /// A chip in a row of options (PanelChip): drawn this high, with these corners.
    #if os(tvOS)
    static let chipHeight: CGFloat = 68
    #elseif os(iOS)
    static let chipHeight: CGFloat = 34
    #else
    static let chipHeight: CGFloat = 26
    #endif
    static let chipRadius: CGFloat = Radius.chip
    static let padding: CGFloat = 14
}

/// A titled group on a card page: a small caps heading, then its controls.
/// No box of its own: the card is the surface.
struct PanelSection<Content: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title; self.accessory = accessory(); self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: 6) {
                Text(ui: title)
                    .textCase(.uppercase)
                    .font(.caption2.weight(.bold)).tracking(0.8)
                    .foregroundStyle(Palette.textTertiary)
                Spacer(minLength: Spacing.s)
                accessory
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One choice in a card's row of options: a square-cornered chip, filled in
/// the theme colour when chosen (CategoryChip's look, squared to sit with the
/// cards' other controls). Sized to its title; rows of them wrap.
struct PanelChip<Label: View>: View {
    let on: Bool
    @ViewBuilder var label: Label
    @State private var hovering = false

    var body: some View {
        label
            .font(PanelMetrics.chipFont).monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(minHeight: PanelMetrics.chipHeight)
            .foregroundStyle(.white)
            .background(on ? Palette.brand.opacity(0.28) : (hovering ? Palette.glassFill : .clear),
                        in: RoundedRectangle(cornerRadius: PanelMetrics.chipRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: PanelMetrics.chipRadius, style: .continuous)
                .strokeBorder(on ? Palette.brandBright.opacity(0.9) : .white.opacity(0.3), lineWidth: 1))
            #if os(iOS)
            // Drawn smaller; taken 44 high for a finger.
            .frame(minHeight: PanelMetrics.control)
            #endif
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(Motion.hover, value: hovering)
    }
}

/// A row of chips whose last is a "More" menu for the rarer choices:
/// Aspect and Crop's ten ratios, the sleep timer's minutes. When the choice
/// is one of the rarer ones, More shows it, chosen.
struct PanelSegmentsWithMore<Value: Hashable>: View {
    @Binding var selection: Value
    let shown: [(String, Value)]
    let more: [(String, Value)]
    /// Chips after More (Crop's Custom).
    var after: [(String, Value)] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let picked = more.first { $0.1 == selection }
        FlowLayout(spacing: 6) {
            ForEach(shown, id: \.1) { title, value in
                let on = value == selection
                Button { selection = value } label: { PanelChip(on: on) { Text(ui: title) } }
                    .buttonStyle(PanelPressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
            // Bluebox's own menu, as everywhere else in the player.
            BlueboxMenu(String(localized: "More")) {
                for (title, value) in more {
                    BlueboxMenuButton(title, checked: value == selection) { selection = value }
                }
            } label: {
                PanelChip(on: picked != nil) {
                    HStack(spacing: 3) {
                        Text(picked?.0 ?? String(localized: "More"))
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                }
            }
            .accessibilityLabel(picked.map { "\($0.0), more choices" } ?? "More choices")
            ForEach(after, id: \.1) { title, value in
                let on = value == selection
                Button { selection = value } label: { PanelChip(on: on) { Text(ui: title) } }
                    .buttonStyle(PanelPressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(Motion.snappy(reduceMotion), value: selection)
    }
}

/// A plain left-to-right wrapping layout.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

/// A slider with its title and value on one line, and a reset when it's moved.
struct PanelSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var defaultValue: Double? = nil
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Spacing.s) {
                Text(ui: title).font(.subheadline)
                Spacer(minLength: Spacing.s)
                // Reset sits before the value, so the value lines up with the
                // slider's end whether or not there's anything to reset.
                if let defaultValue {
                    Button { value = defaultValue } label: {
                        Image(systemName: "arrow.counterclockwise").font(.caption.weight(.bold))
                            .frame(width: PanelMetrics.control * 0.8, height: PanelMetrics.control * 0.8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PanelPressStyle())
                    .foregroundStyle(Palette.textSecondary)
                    .opacity(abs(value - defaultValue) > 0.0001 ? 1 : 0)
                    .disabled(abs(value - defaultValue) <= 0.0001)
                    .accessibilityLabel("Reset \(title)")
                    .help("Reset \(title)")
                }
                Text(format(value)).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            BlueboxSlider(value: $value, in: range, step: step, defaultValue: defaultValue)
            .accessibilityLabel(title)
            .accessibilityValue(format(value))
        }
    }
}

/// A list row you pick from (tracks): title, optional detail, and a check.
struct PanelPickRow: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.s) {
                if let symbol {
                    Image(systemName: symbol).font(.footnote).foregroundStyle(Palette.textSecondary).frame(width: 18)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(ui: title).font(.subheadline.weight(selected ? .semibold : .regular)).lineLimit(2)
                    if let detail { Text(detail).font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1) }
                }
                Spacer(minLength: Spacing.s)
                Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(Palette.brandBright)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: PanelMetrics.control + 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Palette.brand.opacity(0.22) : .white.opacity(hovering ? 0.08 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PanelPressStyle())
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A full-width secondary action inside a card.
struct PanelActionButton: View {
    let title: String
    let symbol: String
    var shortcut: String? = nil
    var role: ButtonRole? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: Spacing.s) {
                Image(systemName: symbol).frame(width: 18)
                Text(ui: title).lineLimit(1)
                Spacer(minLength: Spacing.s)
                if let shortcut { KeyCap(shortcut) }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: PanelMetrics.control + 4)
            .background(.white.opacity(hovering ? 0.13 : 0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PanelPressStyle())
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}

/// A keyboard shortcut drawn as a key (Mac only; nothing on iOS).
struct KeyCap: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }

    var body: some View {
        if PanelMetrics.showsShortcuts {
            Text(keys)
                .font(.caption2.weight(.semibold)).monospaced()
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, 5)
                .frame(minWidth: 20, minHeight: 18)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.18)))
                .accessibilityLabel("Shortcut \(keys)")
        }
    }
}

/// Dim and (on iOS) shrink slightly while pressed.
struct PanelPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            #if os(iOS)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            #endif
            .animation(Motion.press, value: configuration.isPressed)
            .tvFocus(.row)
    }
}

/// One number you tune by ear or eye (subtitle timing, audio delay, speed):
/// the value large, what it means in words, fine and coarse steps that repeat
/// while held, and a slider for big moves. The same in every card that has one.
struct ValueDial: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    /// Fine and coarse step sizes (the buttons are −coarse −fine +fine +coarse).
    let fine: Double
    let coarse: Double
    let format: (Double) -> String
    /// "Subtitles show 0.4 s later": what the value does, in words.
    let meaning: (Double) -> String
    /// Mac keys for the fine steps ("{" and "}").
    var keys: (String, String)? = nil
    /// Mac keys for the coarse steps ("⌥{" and "⌥}").
    var coarseKeys: (String, String)? = nil
    var stepLabel: (Double) -> String = { String(format: "%+g", $0) }
    /// How far the steps go, when further than the slider's `range`: a step
    /// from outside the range used to jump to its end (+0.1 at +20 s gave +10).
    var limit: ClosedRange<Double>? = nil
    let set: (Double) -> Void

    private var isDefault: Bool { abs(value - defaultValue) < 0.0005 }

    var body: some View {
        VStack(spacing: PanelMetrics.dense ? 5 : 8) {
            VStack(spacing: 1) {
                Text(format(value))
                    .font(PanelMetrics.valueFont).monospacedDigit()
                    .foregroundStyle(isDefault ? Palette.textPrimary : Palette.brandBright)
                    .contentTransition(.numericText(value: value))
                Text(meaning(value))
                    .font(.caption).foregroundStyle(Palette.textSecondary)
                    .lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue("\(format(value)), \(meaning(value))")
            .accessibilityAdjustableAction { d in set(clampStep(value + (d == .increment ? fine : -fine))) }
            HStack(spacing: 6) {
                step(-coarse, key: coarseKeys?.0)
                step(-fine, key: keys?.0)
                step(fine, key: keys?.1)
                step(coarse, key: coarseKeys?.1)
            }
            HStack(spacing: Spacing.s) {
                // Fills from the default (a delay of zero sits in the middle), with a tick there.
                BlueboxSlider(value: Binding(get: { value }, set: { set(snap($0)) }), in: range, defaultValue: defaultValue)
                    .accessibilityHidden(true)
                Button { set(defaultValue) } label: {
                    Image(systemName: "arrow.counterclockwise").font(.caption.weight(.bold))
                        .frame(width: PanelMetrics.control * 0.8, height: PanelMetrics.control * 0.8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PanelPressStyle())
                .foregroundStyle(Palette.textSecondary)
                .opacity(isDefault ? 0.3 : 1)
                .disabled(isDefault)
                .accessibilityLabel("Reset \(title)")
                .help("Reset \(title)")
            }
        }
        .padding(PanelMetrics.dense ? 6 : 8)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: PlayerCardMetrics.tileRadius, style: .continuous))
        .animation(Motion.press, value: value)
    }

    private func clamp(_ v: Double) -> Double { min(max(v, range.lowerBound), range.upperBound) }
    private func clampStep(_ v: Double) -> Double {
        let bounds = limit ?? range
        return min(max(v, bounds.lowerBound), bounds.upperBound)
    }
    /// The slider lands on fine steps, and on the default when near it.
    private func snap(_ v: Double) -> Double {
        let s = (v / fine).rounded() * fine
        return abs(s - defaultValue) < fine * 1.5 ? defaultValue : clamp(s)
    }

    private func step(_ d: Double, key: String?) -> some View {
        let next = clampStep(value + d)
        return Button { set(next) } label: {
            VStack(spacing: 2) {
                Text(stepLabel(d)).font(PanelMetrics.chipFont).monospacedDigit()
                if let key { KeyCap(key) }
            }
            // All four the same height, whether or not they show a key.
            .frame(maxWidth: .infinity, minHeight: PanelMetrics.control + (keys != nil && PanelMetrics.showsShortcuts ? 16 : 0))
            .background(.white.opacity(abs(d) == coarse ? 0.06 : 0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PanelPressStyle())
        .buttonRepeatBehavior(.enabled)
        .disabled(abs(next - value) < 0.0001)
        .accessibilityLabel("\(title) \(stepLabel(d))")
    }
}
