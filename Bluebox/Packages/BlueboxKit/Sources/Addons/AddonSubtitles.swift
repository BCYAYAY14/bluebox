import Foundation

/// Stremio's subtitle resource. The identifier is enough for a search.
/// Never attach a local path, file name or file fingerprint.
public struct AddonSubtitle: Decodable, Sendable {
    public let url: URL
    public let lang: String
    public let label: String?

    private struct Row: Decodable {
        let value: AddonSubtitle?
        init(from decoder: any Decoder) throws { value = try? AddonSubtitle(from: decoder) }
    }
    private struct Page: Decodable { let subtitles: [Row] }

    static func parse(_ data: Data) throws -> [Self] {
        let page = try JSONDecoder().decode(Page.self, from: data)
        return page.subtitles.compactMap(\.value).filter { row in
            row.url.scheme?.lowercased() == "https" && row.url.host?.isEmpty == false
                && row.url.user == nil && row.url.password == nil && !row.lang.isEmpty
        }
    }
}

extension AddonClient {
    public func subtitles(base: URL, request: StreamRequest, timeout: TimeInterval) async throws -> [AddonSubtitle] {
        let url = base.appending(path: "subtitles").appending(path: request.type).appending(component: request.stremioID + ".json")
        return try AddonSubtitle.parse(await get(url, timeout: timeout))
    }
}
