import Foundation

/// Where Bluebox keeps its files. An Apple TV lets an app keep files only in
/// Caches, which tvOS may clear when it needs space (Application Support and
/// Documents can't be written on a real Apple TV), so there both folders
/// point into Caches and the library comes back from sync after a clear.
public enum AppFolders {
    /// On iOS, Documents is shared with Files and Finder.
    public static var diagnostics: URL {
        #if os(iOS)
        support.appending(path: "diagnostics", directoryHint: .isDirectory)
        #else
        documents.appending(path: "diagnostics", directoryHint: .isDirectory)
        #endif
    }

    /// Application Support everywhere but the Apple TV.
    public static var support: URL {
        #if os(tvOS)
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Support", directoryHint: .isDirectory)
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
    }

    /// Documents everywhere but the Apple TV.
    public static var documents: URL {
        #if os(tvOS)
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Documents", directoryHint: .isDirectory)
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
    }
}
