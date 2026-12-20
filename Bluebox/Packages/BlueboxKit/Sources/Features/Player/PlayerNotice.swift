import DesignSystem
import SwiftUI

/// A short message at the top of the player ("Volume 60%", "Skipped intro",
/// "Saved to Pictures"), optionally with one action (Undo). On the cards'
/// surface (`playerNoticeSurface`), with a symbol, and a level bar for values
/// that have one.
struct PlayerNotice: Equatable {
    enum Style: Equatable { case normal, warning }

    var message: String
    var symbol: String?
    /// 0…1, drawn as a bar (volume, how far through).
    var level: Double?
    var style: Style = .normal
    var actionTitle: String?
    /// Notices of the same kind (pressing volume up again) replace each other
    /// in place, without coming in again.
    var kind: String
    var id = UUID()

    var duration: Duration {
        if actionTitle == "Undo" { return .seconds(8) }
        if actionTitle != nil { return .seconds(5) }
        return style == .warning ? .seconds(3) : .seconds(1.6)
    }

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.message == b.message && a.level == b.level && a.symbol == b.symbol
            && a.actionTitle == b.actionTitle && a.style == b.style
    }
}

struct PlayerNoticeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notice: PlayerNotice
    let action: (() -> Void)?

    private var maximumWidth: CGFloat {
        #if os(tvOS)
        850
        #else
        420
        #endif
    }

    var body: some View {
        HStack(spacing: 10) {
            if let symbol = notice.symbol {
                Image(systemName: symbol)
                    #if os(tvOS)
                    .font(.callout.weight(.semibold))
                    .frame(width: 48)
                    #else
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 20)
                    #endif
                    .foregroundStyle(notice.style == .warning ? Palette.warning : Palette.brandBright)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(ui: notice.message)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                if let level = notice.level {
                    LevelBar(value: level).frame(width: 140)
                }
            }
            if let title = notice.actionTitle, let action {
                Divider().frame(height: 20).overlay(Palette.edge)
                Button(action: action) {
                    Text(ui: title)
                        .font(.callout.weight(.bold))
                        .foregroundStyle(Palette.brandBright)
                        .padding(.horizontal, 6)
                        #if os(tvOS)
                        .frame(minWidth: 110, minHeight: 72)
                        #else
                        .frame(minHeight: 32)
                        .hitTarget(height: 32)
                        #endif
                }
                .buttonStyle(PanelPressStyle())
                .accessibilityIdentifier("toastAction")
            }
        }
        .padding(.leading, notice.symbol == nil ? 16 : 12)
        .padding(.trailing, notice.actionTitle == nil ? 16 : 8)
        .padding(.vertical, notice.level == nil ? 10 : 9)
        #if os(tvOS)
        .frame(minHeight: 80)
        .padding(.horizontal, Spacing.l)
        #else
        .frame(minHeight: 40)
        #endif
        .playerNoticeSurface()
        .frame(maxWidth: maximumWidth)
        .allowsHitTesting(notice.actionTitle != nil)
        .accessibilityElement(children: notice.actionTitle != nil && action != nil ? .contain : .combine)
    }
}

/// A slim bar for a level, filled in the brand colour.
private struct LevelBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule().fill(Palette.brandBright)
                    .frame(width: max(4, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 4)
        .animation(Motion.press, value: value)
        .accessibilityHidden(true)
    }
}

/// A label in a notice: the symbol in the brand colour beside the words.
struct NoticeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(Palette.brandBright)
            configuration.title.foregroundStyle(Palette.textPrimary)
        }
    }
}

extension View {
    /// The player's notices and floating buttons: the cards' raised grey and
    /// hairline edge (not a translucent black pill), rounded to match them.
    func playerNoticeSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: PlayerCardMetrics.radius, style: .continuous)
        return self
            .background(shape.fill(Palette.surface))
            .overlay(shape.strokeBorder(Palette.edge))
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            .environment(\.colorScheme, .dark)
    }
}
