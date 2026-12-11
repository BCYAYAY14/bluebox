import Addons
import DesignSystem
import Playback
import SwiftUI

/// The few things worth knowing about a stream at a glance (DECISIONS.md,
/// stream details, question 5 A): 4K, the kind of HDR, and Atmos or the
/// surround layout. Taken from what the engine reports, and from the
/// release's name where the engine can't tell (Atmos travels inside E-AC-3
/// and TrueHD; AVPlayer doesn't always name Dolby Vision). SDR and stereo
/// aren't worth a badge.
enum StreamBadges {
    static func make(_ d: PlaybackDiagnostics, releaseName: String?) -> [String] {
        let release = releaseName.map(ReleaseNameParser.parse)
        var out: [String] = []
        // Wide films are cropped to as little as 3840×1600 (or narrower than 3840
        // for tall ones): either side reaching 4K's counts.
        if let size = d.videoSize, size.width >= 3200 || size.height >= 1600 {
            out.append("4K")
        } else if d.videoSize == nil, release?.resolution.map({ $0.contains("2160") || $0.lowercased().contains("4k") }) == true {
            out.append("4K")
        }
        switch d.dynamicRange {
        case .dolbyVision?: out.append("Dolby Vision")
        case .hdr10?: out.append(release?.hdr.contains(.hdr10Plus) == true ? "HDR10+" : "HDR10")
        case .hlg?: out.append("HLG")
        case .sdr?: break
        case nil:
            if let first = release?.hdr.first { out.append(first.title) }
        }
        // Only the layouts with a name everyone knows (5.1, 7.1): "4 channels" would need translating.
        let channels = d.audioChannels.flatMap { [6, 8].contains($0) ? PlaybackDiagnostics.channelLayout($0) : nil }
        let codec = d.audioCodec?.lowercased() ?? ""
        let canCarryAtmos = codec.isEmpty || codec.contains("e-ac-3") || codec.contains("truehd")
        if release?.audio.contains(.atmos) == true, canCarryAtmos {
            out.append(["Atmos", channels].compactMap { $0 }.joined(separator: " "))
        } else if let channels {
            out.append(channels)
        }
        return out
    }
}

/// The badges as small grey tags (Dolby Vision outlined, as on its logo).
struct StreamBadgeRow: View {
    let badges: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(badges, id: \.self) { badge in
                Text(badge)
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.white.opacity(badge == "Dolby Vision" ? 0.08 : 0.16),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay {
                        if badge == "Dolby Vision" {
                            RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.4))
                        }
                    }
            }
        }
        .foregroundStyle(Palette.textPrimary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badges.joined(separator: ", "))
    }
}
