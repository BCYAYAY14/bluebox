import Foundation

/// Which player implementation should open a resource.
public enum PlaybackEngineKind: Equatable, Sendable {
    /// AVFoundation: keeps PiP, AirPlay and the custom-scheme stream loader.
    case avFoundation
    /// VLC: the containers AVFoundation can't open (MKV, AVI, WebM…).
    case vlc
}

/// Pure routing rules between the AVFoundation and VLC engines. The engines'
/// container lists are passed in so this stays testable without either engine.
public enum PlaybackEngineRouting {
    /// URL schemes only AVPlayer can read: they're served through
    /// `StreamResourceLoader` (AVAssetResourceLoader), which VLC can't use.
    public static let avOnlySchemes: Set<String> = ["bluebox-torrent"]

    /// Audio/video codecs AVFoundation doesn't decode natively even inside MP4/MOV.
    private static let vlcOnlyCodecTokens: [String] = [
        "dts", "dtshd", "dts-hd", "truehd", "true-hd", "vorbis", "vp9", "xvid", "divx", "wmv", "ac4", "ac-4",
    ]

    /// AVFoundation when it can attempt the container (or the URL needs it), VLC otherwise.
    /// `codecHint` (usually the release's filename/display name) routes codecs
    /// AVFoundation can't decode straight to VLC without an open-and-fail round-trip.
    public static func choose(container: String?, url: URL?, codecHint: String? = nil,
                              preferVLC: Bool = false,
                              av: Set<String>, vlc: Set<String>) -> PlaybackEngineKind {
        if let scheme = url?.scheme?.lowercased(), avOnlySchemes.contains(scheme) { return .avFoundation }
        if preferVLC { return .vlc }
        if let codecHint, prefersVLC(forCodecHint: codecHint) { return .vlc }
        let c = normalized(container) ?? normalized(url?.pathExtension)
        guard let c else { return .avFoundation }  // unknown: AVFoundation decides, as before
        if av.contains(c) { return .avFoundation }
        return vlc.contains(c) ? .vlc : .avFoundation
    }

    /// True when `hint` names an audio or video codec AVPlayer won't decode.
    public static func prefersVLC(forCodecHint hint: String) -> Bool {
        let lower = hint.lowercased()
        let tokens = Set(lower.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init))
        return vlcOnlyCodecTokens.contains { tokens.contains($0) }
    }

    /// True when either engine can attempt the container. Unknown containers are attempted.
    public static func canAttempt(container: String?, av: Set<String>, vlc: Set<String>) -> Bool {
        guard let c = normalized(container) else { return true }
        return av.contains(c) || vlc.contains(c)
    }

    static func normalized(_ container: String?) -> String? {
        guard let c = container?.trimmingCharacters(in: .whitespaces).lowercased(), !c.isEmpty else { return nil }
        return c.hasPrefix(".") ? String(c.dropFirst()) : c
    }
}
