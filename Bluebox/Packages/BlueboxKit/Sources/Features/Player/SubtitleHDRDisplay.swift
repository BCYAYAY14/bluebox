import AVFoundation
import Playback
import SwiftUI

extension EnvironmentValues {
    @Entry var subtitleHDRActive = false
}

/// A reported HDR transfer function alone isn't enough. The player can be on
/// an SDR monitor even while the Mac has another screen capable of HDR.
enum SubtitleHDR {
    static func active(range: PlaybackDiagnostics.DynamicRange?, eligible: Bool, headroom: CGFloat?,
                       adjustments: VideoAdjustments, composed: Bool) -> Bool {
        guard let range, range != .sdr, eligible, let headroom, headroom.isFinite, headroom > 1,
              adjustments.isDefault, !composed else { return false }
        return true
    }
}

struct SubtitleHDRDisplay: ViewModifier {
    let session: PlayerSession
    let range: PlaybackDiagnostics.DynamicRange?
    let enabled: Bool
    @State private var screen = SubtitleScreen()
    @State private var active = false

    func body(content: Content) -> some View {
        let candidate = enabled && range != nil && range != .sdr && session.videoAdjustments.isDefault
            && !session.drawsSubtitlesInPicture && !session.slowSnapshot.isExternalPlaybackActive
        content
            .environment(\.subtitleHDRActive, candidate && active)
            .background {
                if candidate {
                    SubtitleScreenReader(screen: screen)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .task(id: candidate) {
                active = false
                guard candidate else { return }
                // Headroom can change when a window moves or brightness changes.
                // Read only the display, never the whole stream log on each cue.
                while !Task.isCancelled {
                    let item = (session.engine as? AVPlayerEngine)?.player.currentItem
                    let hdr = SubtitleHDR.active(range: range, eligible: AVPlayer.eligibleForHDRPlayback,
                                                 headroom: screen.headroom, adjustments: session.videoAdjustments,
                                                 composed: item?.videoComposition != nil)
                    if active != hdr { active = hdr }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }
}

@MainActor
private final class SubtitleScreen {
    #if os(macOS)
    weak var view: NSView?
    var headroom: CGFloat? { view?.window?.screen?.maximumExtendedDynamicRangeColorComponentValue }
    #else
    weak var view: UIView?
    var headroom: CGFloat? { view?.window?.windowScene?.screen.currentEDRHeadroom }
    #endif
}

#if os(macOS)
private struct SubtitleScreenReader: NSViewRepresentable {
    let screen: SubtitleScreen
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        screen.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#else
private struct SubtitleScreenReader: UIViewRepresentable {
    let screen: SubtitleScreen
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        screen.view = view
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
