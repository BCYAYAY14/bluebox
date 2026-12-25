import Domain
@testable import Downloads
import Foundation
import Testing

struct DownloadTransferTests {
    @Test func transferAcrossProfilesAndRelaunch() async throws {
        let root = DownloadsTests.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let sender = DownloadManager(directory: root.appending(path: "sender"))
        let destination = root.appending(path: "receiver")
        let receiver = DownloadManager(directory: destination)
        let key = MediaKey.episode(seriesID: 123, season: 2, episode: 3)
        let origin = MediaVariant(id: "secret-source-link", sourceID: SourceID("source"),
                                  mediaKey: key, displayName: "secret-release", location: .remote)
        let video = Data(repeating: 42, count: 2_500_001)
        let captions = Data("captions".utf8)
        let track = DownloadRecord.SubtitleFile(fileName: "private.srt", languageCode: "en", label: "English", format: "srt")
        var r = DownloadRecord(id: "private-record", mediaKey: key, title: "Harbor", subtitle: "S2 E3", origin: origin,
                               state: .completed, receivedBytes: Int64(video.count), expectedBytes: nil, createdAt: .now,
                               fileName: "private.mkv", subtitleFiles: [track])
        r.owners = ["private-profile"]
        try video.write(to: #require(sender.fileURL(r)))
        try captions.write(to: sender.subtitleURL(track))
        let package = root.appending(path: "test.blueboxdownload")
        try DownloadTransfer.write(r, from: sender, to: package)
        var data = try Data(contentsOf: package)
        for word in ["private", "secret"] { #expect(data.range(of: Data(word.utf8)) == nil) }
        let preview = try DownloadTransfer.preview(package)
        #expect(preview.title == r.title)
        #expect(try preview.install(from: package, into: receiver, profile: "one"))
        #expect(try !preview.install(from: package, into: receiver, profile: "two"))
        let reopened = DownloadManager(directory: destination)
        #expect(reopened.all().count == 1)
        #expect(reopened.all().first?.owners == ["one", "two"])
        let source = DownloadsSource(manager: reopened)
        let variants = try await source.variants(for: key)
        let resource = try await source.resolve(#require(variants.first))
        #expect(try Data(contentsOf: resource.url) == video)
        #expect(try Data(contentsOf: #require(resource.externalSubtitles.first).url) == captions)
        let before = try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted()
        data[data.count - 50] ^= 1
        try data.write(to: package)
        #expect(throws: (any Error).self) { try preview.install(from: package, into: reopened, profile: "three") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted() == before)
        try data.prefix(50).write(to: package)
        #expect(throws: (any Error).self) { try DownloadTransfer.preview(package) }
        r.mediaKey = MediaKey(rawValue: "url:https://example.invalid/video?token=private")
        let direct = root.appending(path: "direct.blueboxdownload")
        try DownloadTransfer.write(r, from: sender, to: direct)
        #expect(try Data(contentsOf: direct).range(of: Data("private".utf8)) == nil)
        #expect(try DownloadTransfer.preview(direct).key == nil)
    }
}
