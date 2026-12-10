import Foundation
import SystemSnapshot
import TVServices

// The Apple TV's Top Shelf: with Bluebox in the top row of the Home Screen,
// the shelf above shows Continue Watching (with next episodes) and My List,
// from the snapshot the app writes to the App Group whenever the library
// changes (Features/AppModel+System.swift, which also asks for a refresh).
// With nothing to show, or no App Group, the static Top Shelf image stays.

final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        guard let store = LibrarySnapshotStore.shared, let snapshot = store.read() else { return completionHandler(nil) }
        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        let watching = snapshot.continueWatching + snapshot.upNext
        if !watching.isEmpty {
            sections.append(Self.section(String(localized: "Continue Watching"), watching, id: "watching", store: store))
        }
        if !snapshot.myList.isEmpty {
            sections.append(Self.section(String(localized: "My List"), snapshot.myList, id: "list", store: store))
        }
        completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
    }

    /// One row. The snapshot keeps posters, so the items are poster-shaped.
    private static func section(_ title: String, _ items: [LibrarySnapshot.Item], id: String,
                                store: LibrarySnapshotStore) -> TVTopShelfItemCollection<TVTopShelfSectionedItem> {
        var seen = Set<String>()
        let shelfItems = items.filter { seen.insert($0.key).inserted }.prefix(12).map { item in
            // Unique across rows: a title can be both in progress and on My List.
            let shelfItem = TVTopShelfSectionedItem(identifier: "\(id):\(item.key)")
            shelfItem.title = item.subtitle.map { "\(item.title) · \($0)" } ?? item.title
            shelfItem.imageShape = .poster
            // The web poster first: the Top Shelf draws in a system process that
            // can't open files in the App Group (seen on the simulator).
            if let url = item.posterURL ?? item.thumbnail.map(store.thumbnailURL) {
                shelfItem.setImageURL(url, for: [.screenScale1x, .screenScale2x])
            }
            if let progress = item.progress { shelfItem.playbackProgress = progress }
            // The link opens the title (or resumes it) in Bluebox, as the widgets' do.
            shelfItem.displayAction = TVTopShelfAction(url: item.link)
            shelfItem.playAction = TVTopShelfAction(url: item.link)
            return shelfItem
        }
        let collection = TVTopShelfItemCollection(items: Array(shelfItems))
        collection.title = title
        return collection
    }
}
