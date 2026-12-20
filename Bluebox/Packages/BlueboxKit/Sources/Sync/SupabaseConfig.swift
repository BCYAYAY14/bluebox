import Foundation

/// Client-safe Supabase settings: the project URL and its publishable (or
/// legacy anon) key. Never the service-role key.
public struct SupabaseConfig: Sendable, Equatable {
    public let url: URL
    public let publishableKey: String

    public init?(url: String?, publishableKey: String?) {
        guard let url = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let key = publishableKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty, !key.hasPrefix("YOUR_"), !url.contains("YOUR-PROJECT"),
              let parsed = URL(string: url),
              let scheme = parsed.scheme?.lowercased(),
              let host = parsed.host?.lowercased(), !host.isEmpty,
              scheme == "https" || (scheme == "http" && Self.localHosts.contains(host)),
              // Never hold a key that bypasses row level security, wherever it came from.
              !SupabaseKeyKind(key).isPrivileged
        else { return nil }
        self.url = parsed
        self.publishableKey = key
    }

    private static let localHosts: Set<String> = ["localhost", "127.0.0.1", "[::1]", "::1"]

    /// Reads `SupabaseURL` / `SupabasePublishableKey` from an Info.plist, which
    /// the app targets fill from `Config/Secrets.xcconfig`. Nil when unset.
    public init?(bundle: Bundle) {
        self.init(url: bundle.object(forInfoDictionaryKey: "SupabaseURL") as? String,
                  publishableKey: bundle.object(forInfoDictionaryKey: "SupabasePublishableKey") as? String)
    }

    func endpoint(_ path: String) -> URL { url.appending(path: path) }
}
