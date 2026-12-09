import Domain
import Foundation

/// Runs `transform` over `items` with up to `limit` at a time and returns the
/// results in the items' order. For lookups that each may wait on the network
/// (a title per Continue Watching entry), where one after another adds up.
func concurrentMap<Item: Sendable, Result: Sendable>(
    _ items: [Item], limit: Int = 6, _ transform: @escaping @Sendable (Item) async -> Result
) async -> [Result] {
    guard !items.isEmpty else { return [] }
    return await withTaskGroup(of: (Int, Result).self) { group in
        var results = [Result?](repeating: nil, count: items.count)
        var next = 0
        for _ in 0..<min(max(limit, 1), items.count) {
            let i = next, item = items[i]
            group.addTask { (i, await transform(item)) }
            next += 1
        }
        for await (i, value) in group {
            results[i] = value
            if next < items.count {
                let j = next, item = items[j]
                group.addTask { (j, await transform(item)) }
                next += 1
            }
        }
        return results.map { $0! }
    }
}

extension AppModel {
    /// `title(for:)` for many keys at once, in the keys' order: the cache is
    /// read in one batch, and only the misses go to the network, side by side.
    func titles(for keys: [MediaKey]) async -> [Title?] {
        guard !keys.isEmpty else { return [] }
        let cached = (try? await store.titles(for: keys)) ?? [:]
        // Each missing key is fetched once, however often it repeats (episodes of one series).
        var missing: [MediaKey] = []
        var asked = Set<MediaKey>()
        for key in keys where cached[key] == nil && asked.insert(key).inserted { missing.append(key) }
        var found = cached
        if !missing.isEmpty {
            let resolver = TitleLookup(app: self)
            let fetched = await concurrentMap(missing) { await resolver.title(for: $0) }
            for (key, title) in zip(missing, fetched) { found[key] = title }
        }
        return keys.map { found[$0] }
    }
}

/// Lets a `@Sendable` closure call back into the main-actor app.
private struct TitleLookup: Sendable {
    weak var app: AppModel?
    @MainActor init(app: AppModel) { self.app = app }
    func title(for key: MediaKey) async -> Title? { await app?.title(for: key) }
}
