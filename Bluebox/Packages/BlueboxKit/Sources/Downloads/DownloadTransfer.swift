import CryptoKit
import Domain
import Foundation

/// A bounded JSON header, then the video and its subtitles, then a SHA-256
/// checksum. No source URLs, credentials, profile IDs or original paths.
public struct DownloadTransfer: Codable, Equatable, Sendable {
    public static let fileExtension = "blueboxdownload"
    public let title: String
    public let subtitle: String?
    public let videoBytes: Int64
    let key: MediaKey?
    let container: String
    let resolution: String?
    let duration: Double?
    private let tracks: [Track]

    private struct Track: Codable, Equatable, Sendable {
        let label: String
        let language: String?
        let format: String
        let bytes: Int64
    }

    public enum Failure: Error { case invalid, noSpace }
    private static let magic = Data("BLUEBOX1".utf8)
    private static let limit = 256 * 1024

    private static func size(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize else { throw Failure.invalid }
        return Int64(size)
    }

    /// Unmatched items can use a full signed playback URL as their key.
    /// Only portable catalog identifiers belong in the package.
    private static func catalogKey(_ key: MediaKey?) -> MediaKey? {
        guard let key, key.rawValue.utf8.count < 96,
              key.rawValue.wholeMatch(of: /(?:tmdb:(?:movie|tv):[0-9]{1,12}|imdb:(?:movie|tv):tt[0-9]{1,12})(?::s[0-9]{1,6}e[0-9]{1,6})?/) != nil
        else { return nil }
        return key
    }

    private func validate() throws {
        guard Self.catalogKey(key) == key, duration.map({ $0 >= 0 && $0 < 1_000_000_000 }) ?? true else {
            throw Failure.invalid
        }
        guard !title.isEmpty, title.count <= 2048, videoBytes > 0, videoBytes < 1 << 50,
              ["mp4","mkv","mov","m4v","avi","webm","ts","m2ts","mpg","mpeg","flv","wmv","ogv","3gp","vob","m2v","divx","mts","asf"].contains(container),
              tracks.count <= 128, tracks.allSatisfy({
                  $0.bytes >= 0 && $0.bytes <= 100_000_000 &&
                  ["srt","vtt","ass","ssa","sub","ttml","smi","txt","idx","sup"].contains($0.format)
              }) else { throw Failure.invalid }
    }

    private static func copy(_ count: Int64, from input: FileHandle, to output: FileHandle,
                             hash: inout SHA256) throws {
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: min(Int(remaining), 1024 * 1024)),
                  !chunk.isEmpty else { throw Failure.invalid }
            hash.update(data: chunk)
            try output.write(contentsOf: chunk)
            remaining -= Int64(chunk.count)
        }
    }

    /// The destination must be a new file in a staging directory.
    public static func write(_ record: DownloadRecord, from manager: DownloadManager, to url: URL) throws {
        guard record.state == .completed, let video = manager.fileURL(record) else { throw Failure.invalid }
        let tracks = try record.subtitleFiles.map {
            Track(label: $0.label, language: $0.languageCode, format: $0.format.lowercased(),
                  bytes: try size(manager.subtitleURL($0)))
        }
        let header = Self(title: record.title, subtitle: record.subtitle, videoBytes: try size(video),
                          key: catalogKey(record.mediaKey), container: video.pathExtension.lowercased(),
                          resolution: record.origin.resolution, duration: record.origin.duration, tracks: tracks)
        try header.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = try encoder.encode(header)
        guard json.count <= limit else { throw Failure.invalid }
        let prefix = magic + withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) } + json
        try prefix.write(to: url, options: .withoutOverwriting)
        var done = false
        defer { if !done { try? FileManager.default.removeItem(at: url) } }
        let output = try FileHandle(forWritingTo: url)
        try output.seekToEnd()
        var hash = SHA256()
        hash.update(data: json)
        for (file, bytes) in zip([video] + record.subtitleFiles.map(manager.subtitleURL),
                                 [header.videoBytes] + tracks.map(\.bytes)) {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            try copy(bytes, from: input, to: output, hash: &hash)
        }
        try output.write(contentsOf: Data(hash.finalize()))
        try output.close()
        done = true
    }

    private static func read(_ file: FileHandle) throws -> (Self, Data) {
        guard try file.read(upToCount: magic.count) == magic,
              let length = try file.read(upToCount: 4), length.count == 4 else { throw Failure.invalid }
        let n = length.reduce(0) { $0 * 256 + Int($1) }
        guard n > 0, n <= limit, let json = try file.read(upToCount: n), json.count == n else { throw Failure.invalid }
        let info = try JSONDecoder().decode(Self.self, from: json)
        try info.validate()
        let start = try file.offset()
        let payload = info.tracks.reduce(info.videoBytes) { $0 + $1.bytes }
        guard try file.seekToEnd() == start + UInt64(payload) + 32 else { throw Failure.invalid }
        try file.seek(toOffset: start)
        return (info, json)
    }

    public static func preview(_ url: URL) throws -> Self {
        _ = try size(url)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try read(file).0
    }

    /// Recheck what the user approved. Only publish the record once all
    /// bytes are present and the checksum matches.
    public func install(from url: URL, into manager: DownloadManager, profile: String) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let (info, json) = try Self.read(file)
        guard info == self else { throw Failure.invalid }
        let bytes = tracks.reduce(videoBytes) { $0 + $1.bytes }
        if let free = manager.freeBytes(), free < bytes + DownloadManager.lowSpaceBytes {
            throw Failure.noSpace
        }
        var hash = SHA256()
        hash.update(data: json)
        let base = UUID().uuidString
        var files: [URL] = []
        var installed = false
        defer { if !installed { for file in files { try? FileManager.default.removeItem(at: file) } } }
        for (i, count) in ([videoBytes] + tracks.map(\.bytes)).enumerated() {
            let ext = i == 0 ? container : tracks[i - 1].format
            let target = manager.directory.appending(path: "\(base)-\(i).\(ext)")
            try Data().write(to: target, options: .withoutOverwriting)
            files.append(target)
            let output = try FileHandle(forWritingTo: target)
            try Self.copy(count, from: file, to: output, hash: &hash)
            try output.close()
        }
        let digest = Data(hash.finalize())
        guard try file.read(upToCount: 32) == digest else { throw Failure.invalid }
        let id = digest.map { String(format: "%02x", $0) }.joined()
        let origin = MediaVariant(id: id, sourceID: SourceID("transfer"), mediaKey: key, displayName: title,
                                  container: container, resolution: resolution, sizeBytes: videoBytes,
                                  duration: duration, location: .downloaded)
        let subs = zip(tracks, files.dropFirst()).map {
            DownloadRecord.SubtitleFile(fileName: $1.lastPathComponent, languageCode: $0.language,
                                        label: $0.label, format: $0.format)
        }
        var record = DownloadRecord(id: "transfer/" + id, mediaKey: key, title: title, subtitle: subtitle,
                                    origin: origin, state: .completed, receivedBytes: videoBytes, expectedBytes: videoBytes,
                                    createdAt: .now, fileName: files[0].lastPathComponent, subtitleFiles: subs, completedAt: .now)
        record.owners = [profile]
        installed = try manager.registerTransfer(record)
        return installed
    }
}
