import SwiftUI

/// Compact top-right rating badge (`★ 8.5`) for poster cards.
///
/// Uses Bluebox's square-cornered `Radius.tag` with a dark translucent backing,
/// gold star, and crisp white tabular numerals.
public struct PosterRatingBadge: View {
    public let text: String

    private static let gold = Color(red: 1.0, green: 0.78, blue: 0.18)

    public init(text: String) {
        self.text = text
    }

    public init?(rating: Double) {
        guard let formatted = Self.formatted(rating) else { return nil }
        self.text = formatted
    }

    /// Formats a 0–10 rating as one decimal place (e.g. `8.5`), or `nil` when absent/zero.
    public static func formatted(_ rating: Double) -> String? {
        guard rating.isFinite, rating > 0 else { return nil }
        return String(format: "%.1f", rating)
    }

    public var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "star.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Self.gold)
            Text(text)
                .font(.caption2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(
            Color.black.opacity(0.76),
            in: RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rated \(text) out of 10")
    }
}
