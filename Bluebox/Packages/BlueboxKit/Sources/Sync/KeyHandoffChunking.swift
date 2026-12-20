import CryptoKit
import Foundation

/// Payload kind carried inside a versioned, compressed, chunked `KeyHandoff` transfer.
public enum KeyHandoffPayloadKind: String, Codable, Equatable, Sendable {
    case keyBundle
    case backupSnapshot
}

/// Metadata header sent at the start of a chunked `KeyHandoff` transfer.
public struct KeyHandoffChunkHeader: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var kind: KeyHandoffPayloadKind
    public var totalChunks: Int
    public var compressedSize: Int
    public var uncompressedSize: Int
    /// SHA-256 digest of the uncompressed payload bytes for end-to-end verification.
    public var sha256: Data

    public init(
        version: Int = KeyHandoffChunkHeader.currentVersion,
        kind: KeyHandoffPayloadKind,
        totalChunks: Int,
        compressedSize: Int,
        uncompressedSize: Int,
        sha256: Data
    ) {
        self.version = version
        self.kind = kind
        self.totalChunks = totalChunks
        self.compressedSize = compressedSize
        self.uncompressedSize = uncompressedSize
        self.sha256 = sha256
    }
}

/// One sealed chunk in a chunked `KeyHandoff` transfer.
public struct KeyHandoffChunkFrame: Codable, Equatable, Sendable {
    public var index: Int
    /// ChaCha20-Poly1305 combined representation (`nonce || ciphertext || tag`), authenticated
    /// with the chunk index so chunks cannot be reordered or replayed.
    public var sealedData: Data

    public init(index: Int, sealedData: Data) {
        self.index = index
        self.sealedData = sealedData
    }
}

/// Compresses, chunks, seals, reassembles, and verifies payloads larger than 64 KB
/// (up to `maxUncompressedBytes`, 10 MB) for LAN `KeyHandoff` transfers while keeping
/// every individual wire frame well under 64 KB.
public enum KeyHandoffChunking {
    /// Maximum uncompressed payload accepted (10 MB).
    public static let maxUncompressedBytes = 10 * 1024 * 1024
    /// Maximum compressed payload accepted (10 MB).
    public static let maxCompressedBytes = 10 * 1024 * 1024
    /// Plaintext chunk size (32 KB). After ChaChaPoly overhead (28 B) and Base64 JSON framing,
    /// each wire frame stays around ~44 KB — safely under the legacy 64 KB frame cap.
    public static let defaultChunkSize = 32 * 1024

    /// Compresses `payload` with zlib, splits into chunks of at most `chunkSize` bytes,
    /// and seals each chunk with ChaCha20-Poly1305 using `key`.
    public static func encode(
        payload: Data,
        kind: KeyHandoffPayloadKind,
        using key: SymmetricKey,
        chunkSize: Int = defaultChunkSize
    ) throws -> (header: KeyHandoffChunkHeader, chunks: [KeyHandoffChunkFrame]) {
        guard !payload.isEmpty, payload.count <= maxUncompressedBytes else {
            throw KeyHandoffChunkError.payloadTooLarge
        }
        guard chunkSize > 0 else {
            throw KeyHandoffChunkError.invalidChunk
        }

        let digest = Data(SHA256.hash(data: payload))
        let compressed: Data
        do {
            compressed = try (payload as NSData).compressed(using: .zlib) as Data
        } catch {
            throw KeyHandoffChunkError.compressionFailed
        }
        guard compressed.count <= maxCompressedBytes else {
            throw KeyHandoffChunkError.payloadTooLarge
        }

        var frames: [KeyHandoffChunkFrame] = []
        var offset = 0
        var index = 0
        while offset < compressed.count {
            let end = min(offset + chunkSize, compressed.count)
            let slice = compressed.subdata(in: offset..<end)
            let aad = chunkAAD(index: index, kind: kind)
            let sealed = try ChaChaPoly.seal(slice, using: key, authenticating: aad).combined
            frames.append(KeyHandoffChunkFrame(index: index, sealedData: sealed))
            offset = end
            index += 1
        }

        let header = KeyHandoffChunkHeader(
            version: KeyHandoffChunkHeader.currentVersion,
            kind: kind,
            totalChunks: frames.count,
            compressedSize: compressed.count,
            uncompressedSize: payload.count,
            sha256: digest
        )
        return (header, frames)
    }

    /// Stateful reassembler for the receiving side.
    public struct Reassembler: Sendable {
        public let header: KeyHandoffChunkHeader
        private let key: SymmetricKey
        private var buffer = Data()
        private var nextIndex = 0

        public init(header: KeyHandoffChunkHeader, key: SymmetricKey) throws {
            guard header.version == KeyHandoffChunkHeader.currentVersion else {
                throw KeyHandoffChunkError.unsupportedVersion(header.version)
            }
            guard header.totalChunks > 0,
                  header.compressedSize > 0,
                  header.compressedSize <= KeyHandoffChunking.maxCompressedBytes,
                  header.uncompressedSize > 0,
                  header.uncompressedSize <= KeyHandoffChunking.maxUncompressedBytes,
                  header.sha256.count == 32 else {
                throw KeyHandoffChunkError.invalidHeader
            }
            self.header = header
            self.key = key
            self.buffer.reserveCapacity(header.compressedSize)
        }

        public var isComplete: Bool { nextIndex == header.totalChunks }

        /// Decrypts and appends the next chunk in sequence.
        public mutating func append(_ frame: KeyHandoffChunkFrame) throws {
            guard frame.index == nextIndex, nextIndex < header.totalChunks else {
                throw KeyHandoffChunkError.invalidChunk
            }
            let aad = KeyHandoffChunking.chunkAAD(index: frame.index, kind: header.kind)
            let opened: Data
            do {
                opened = try ChaChaPoly.open(
                    ChaChaPoly.SealedBox(combined: frame.sealedData),
                    using: key,
                    authenticating: aad
                )
            } catch {
                throw KeyHandoffChunkError.decryptionFailed
            }
            guard buffer.count + opened.count <= header.compressedSize else {
                throw KeyHandoffChunkError.payloadTooLarge
            }
            buffer.append(opened)
            nextIndex += 1
        }

        /// Decompresses the reassembled bytes and verifies length + SHA-256 digest.
        public func finalize() throws -> Data {
            guard nextIndex == header.totalChunks, buffer.count == header.compressedSize else {
                throw KeyHandoffChunkError.incompleteTransfer
            }
            let uncompressed: Data
            do {
                uncompressed = try (buffer as NSData).decompressed(using: .zlib) as Data
            } catch {
                throw KeyHandoffChunkError.decompressionFailed
            }
            guard uncompressed.count == header.uncompressedSize,
                  uncompressed.count <= KeyHandoffChunking.maxUncompressedBytes else {
                throw KeyHandoffChunkError.integrityMismatch
            }
            guard Data(SHA256.hash(data: uncompressed)) == header.sha256 else {
                throw KeyHandoffChunkError.integrityMismatch
            }
            return uncompressed
        }
    }

    static func chunkAAD(index: Int, kind: KeyHandoffPayloadKind) -> Data {
        Data("bluebox.handoff.v1.\(kind.rawValue).\(index)".utf8)
    }
}

public enum KeyHandoffChunkError: LocalizedError, Equatable, Sendable {
    case unsupportedVersion(Int)
    case invalidHeader
    case invalidChunk
    case payloadTooLarge
    case compressionFailed
    case decompressionFailed
    case decryptionFailed
    case incompleteTransfer
    case integrityMismatch

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let v):
            return "The other device used a newer transfer format (version \(v)). Update Bluebox to receive it."
        case .invalidHeader, .invalidChunk, .incompleteTransfer:
            return "The transfer from the other device was incomplete. Try again."
        case .payloadTooLarge:
            return "This backup is too large to send over the local network."
        case .compressionFailed, .decompressionFailed:
            return "Bluebox couldn't unpack the backup sent from the other device."
        case .decryptionFailed, .integrityMismatch:
            return "The transfer couldn't be verified, so it wasn't used. Try again."
        }
    }
}
