import ActivityKit
import DownloadsActivity
import SwiftUI
import SystemSnapshot
import WidgetKit

/// Bluebox's widget extension: the Downloads Live Activity, started by the
/// app (Features/DownloadsPresence.swift), and the Continue Watching and Up
/// Next widgets (LibraryWidgets.swift).
@main
struct BlueboxWidgets: WidgetBundle {
    var body: some Widget {
        DownloadsLiveActivity()
        ContinueWatchingWidget()
        UpNextWidget()
    }
}

/// The theme colour the app last wrote with the library snapshot
/// (`LibrarySnapshot.accent`); Bluebox blue until it has, or with no App Group.
var brand: Color {
    if let rgb = ThemeColour.shared.current() {
        return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
    }
    return Color(red: DownloadsActivityStyle.brand.red, green: DownloadsActivityStyle.brand.green,
                 blue: DownloadsActivityStyle.brand.blue)
}

/// Reads the snapshot's colour once per write of the file, not on every
/// draw: the Live Activity redraws with each update while the extension runs.
final class ThemeColour: @unchecked Sendable {
    static let shared = ThemeColour()
    private let lock = NSLock()
    private var read: (modified: Date, rgb: [Double]?)?

    func current() -> [Double]? {
        guard let store = LibrarySnapshotStore.shared else { return nil }
        let modified = store.modificationDate ?? .distantPast
        lock.lock(); defer { lock.unlock() }
        if let read, read.modified == modified { return read.rgb }
        let rgb = store.read()?.accent.flatMap { $0.count == 3 ? $0 : nil }
        read = (modified, rgb)
        return rgb
    }
}
let secondary = Color(white: 0.64)

/// The whole queue on the Lock Screen and in the Dynamic Island. OLED black,
/// no poster, blue only for progress.
struct DownloadsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadsActivityAttributes.self) { context in
            LockScreenView(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ProgressRing(fraction: state.fraction, lineWidth: 4)
                        .frame(width: 36, height: 36)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(state.percentText)
                        .contentTransition(.numericText(value: state.fraction))
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    TitleLine(state: state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressBar(fraction: state.fraction)
                        Text(context.isStale ? "Open Bluebox to keep downloading" : state.detailLine)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                ProgressRing(fraction: state.fraction, lineWidth: 2.5)
                    .frame(width: 18, height: 18)
            } compactTrailing: {
                Text(state.percentText)
                    .contentTransition(.numericText(value: state.fraction))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
            } minimal: {
                ProgressRing(fraction: state.fraction, lineWidth: 2.5)
                    .frame(width: 18, height: 18)
            }
            .keylineTint(brand)
        }
    }
}

private struct LockScreenView: View {
    let state: DownloadsActivityState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                TitleLine(state: state)
                Spacer(minLength: 8)
                Text(state.percentText)
                    .contentTransition(.numericText(value: state.fraction))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
            Text(isStale ? "Paused · open Bluebox to keep downloading" : state.detailLine)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(secondary)
                .lineLimit(1)
            ProgressBar(fraction: state.fraction)
        }
        .padding(16)
    }
}

/// The current item in bold, its episode after it.
private struct TitleLine: View {
    let state: DownloadsActivityState

    var body: some View {
        HStack(spacing: 6) {
            Text(state.title).font(.headline.weight(.bold)).foregroundStyle(.white)
            if let subtitle = state.subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(secondary)
            }
        }
        .lineLimit(1)
    }
}

struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16))
                Capsule().fill(brand).frame(width: max(g.size.width * fraction, fraction > 0 ? 4 : 0))
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((fraction * 100).rounded(.down))) percent")
    }
}

private struct ProgressRing: View {
    let fraction: Double
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(brand, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .accessibilityLabel("Downloads \(Int((fraction * 100).rounded(.down))) percent")
    }
}
