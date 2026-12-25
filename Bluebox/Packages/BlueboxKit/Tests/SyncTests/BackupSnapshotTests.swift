import CryptoKit
import Domain
import Foundation
import Sync
import Testing

@Suite struct BackupSnapshotTests {
    @Test func localBackupSelection() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appending(path: "Backup (1).BLUEBOXBACKUP")
        try BackupSnapshot(appVersion: "1.4.0").encodedData().write(to: file)
        try Data().write(to: folder.appending(path: "Movie.blueboxdownload"))
        try Data().write(to: folder.appending(path: ".partial.blueboxbackup"))
        try fm.createDirectory(at: folder.appending(path: "folder.json"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: folder.appending(path: "link.blueboxbackup"), withDestinationURL: file)
        let files = try BackupSnapshot.localBackups(in: folder)
        #expect(files.map(\.lastPathComponent) == [file.lastPathComponent])
        #expect(try BackupSnapshot.readBackup(at: #require(files.first)).appVersion == "1.4.0")
    }

    @Test func restoreFromFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = try BackupSnapshot(appVersion: "1.4.0").encodedData()
        for ext in ["blueboxbackup", "BLUEBOXBACKUP", "json"] {
            let url = folder.appendingPathComponent("Backup (1)." + ext)
            try data.write(to: url)
            #expect(try BackupSnapshot.readBackup(at: url).appVersion == "1.4.0")
            try Data("{}".utf8).write(to: url)
            #expect(throws: BackupSnapshotError.invalidFormat) { try BackupSnapshot.readBackup(at: url) }
        }
        #expect(throws: BackupSnapshotError.invalidFormat) {
            try BackupSnapshot.readBackup(at: folder.appendingPathComponent("film.mkv"))
        }
    }

    private func sampleTitle(id: Int, name: String) -> Title {
        Title(
            key: .movie(tmdbID: id),
            kind: .movie,
            name: name,
            overview: "Overview for \(name)"
        )
    }

    // MARK: - 1. Round-trip encode / decode

    @Test func snapshotRoundTripEncodeDecode() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let profiles = [
            Profile.makeDefault(name: "Alex"),
            Profile(id: "kids-1", name: "Sam", symbol: "star.fill", color: 2, updatedAt: now, maturity: .age7, isKids: true),
        ]
        let watchlist = [
            WatchlistEntry(title: sampleTitle(id: 101, name: "Arrival"), addedAt: now, updatedAt: now, position: 0),
            WatchlistEntry(title: sampleTitle(id: 102, name: "Blade Runner 2049"), addedAt: now, updatedAt: now, position: 1),
        ]
        let progress = [
            WatchProgress(key: .movie(tmdbID: 101), position: 1200, duration: 6960, isCompleted: false, updatedAt: now),
        ]
        let list = UserList(id: "list-scifi", name: "Sci-Fi", symbol: "sparkles", position: 0, createdAt: now, updatedAt: now)
        let listEntries = [
            ListEntry(listID: list.id, title: sampleTitle(id: 101, name: "Arrival"), position: 0, addedAt: now, updatedAt: now),
        ]

        let snapshot = BackupSnapshot(
            exportedAt: now,
            appVersion: "2.3.0",
            profiles: profiles,
            homeLayouts: ["default": ["trending", "preset.torrentio:top"]],
            preferences: [
                "bluebox.playback.skipBack": "15",
                "bluebox.playback.autoplayNext": "true",
            ],
            nonSecretSources: [
                SourceConfiguration(
                    id: SourceID("jellyfin-home"),
                    kind: .jellyfin,
                    name: "Home Jellyfin",
                    settings: ["server": "http://192.168.1.50:8096", "user": "alex"]
                ),
            ],
            addonMetadata: [
                BackupAddonMetadata(id: "preset.torrentio", kind: .preset, origin: "torrentio", name: "Torrentio"),
                BackupAddonMetadata(id: "custom.1", kind: .custom, origin: "https://addon.example", name: "My Add-on"),
            ],
            library: BackupLibrary(
                watchlist: watchlist,
                progress: progress,
                lists: [list],
                listEntries: listEntries
            ),
            encryptedSecrets: nil
        )

        let data = try snapshot.encodedData()
        let decoded = try BackupSnapshot.decode(from: data)

        #expect(decoded == snapshot)
        #expect(decoded.schemaVersion == BackupSnapshot.currentSchemaVersion)
        #expect(decoded.diffSummary.profileCount == 2)
        #expect(decoded.diffSummary.addonCount == 2)
        #expect(decoded.diffSummary.settingCount == 2)
        #expect(decoded.diffSummary.watchlistCount == 2)
        #expect(decoded.diffSummary.progressCount == 1)
        #expect(decoded.diffSummary.customListCount == 1)
        #expect(decoded.diffSummary.hasEncryptedSecrets == false)
        #expect(decoded.diffSummary.headline == "2 profiles · 2 add-ons · 2 settings · 2 My List titles")
    }

    // MARK: - 2. Passphrase encryption & wrong passphrase rejection

    @Test func encryptedSecretsRoundTripAndWrongPassphraseRejected() throws {
        let secrets = BackupSecretsPayload(
            apiKeys: [
                "tmdb.credential": "tmdb-super-secret-token",
                "debrid.apiKey": "rd-secret-key-987654",
            ],
            addonLinks: [
                "custom.1": "https://torrentio.strem.fun/realdebrid=SECRETKEY123/manifest.json",
            ],
            sourceSecrets: [
                "jellyfin-home": "jf-access-token-xyz",
            ],
            connectLink: "bluebox://connect?url=https://proj.supabase.co&key=anon"
        )

        // Minimum 8-character passphrase enforced.
        #expect(throws: BackupCryptoError.passphraseTooShort(minimum: 8)) {
            _ = try BackupCrypto.encrypt(secrets, passphrase: "short")
        }

        // Encrypt with a valid passphrase (use lower iterations only in unit tests? No, test real 200,000!).
        let box = try BackupCrypto.encrypt(secrets, passphrase: "correct-horse-battery")
        #expect(box.algorithm == EncryptedSecretsBox.standardAlgorithm)
        #expect(box.iterations == Int(BackupCrypto.pbkdf2Iterations))
        #expect(box.salt.count == BackupCrypto.saltLength)
        #expect(box.nonce.count == BackupCrypto.nonceLength)
        #expect(box.tag.count == BackupCrypto.tagLength)

        // Plaintext secrets must not appear in the encrypted box bytes.
        let boxJSON = String(decoding: try JSONEncoder().encode(box), as: UTF8.self)
        #expect(!boxJSON.contains("tmdb-super-secret-token"))
        #expect(!boxJSON.contains("SECRETKEY123"))
        #expect(!boxJSON.contains("jf-access-token-xyz"))

        // Decrypt with the right passphrase succeeds.
        let decrypted = try BackupCrypto.decrypt(box, passphrase: "correct-horse-battery")
        #expect(decrypted == secrets)

        // Wrong passphrase is rejected cleanly.
        #expect(throws: BackupCryptoError.decryptionFailed) {
            _ = try BackupCrypto.decrypt(box, passphrase: "wrong-passphrase-here")
        }

        // Tampered ciphertext is rejected by AES-GCM tag verification.
        var tampered = box
        tampered.ciphertext[tampered.ciphertext.startIndex] ^= 0xFF
        #expect(throws: BackupCryptoError.decryptionFailed) {
            _ = try BackupCrypto.decrypt(tampered, passphrase: "correct-horse-battery")
        }
    }

    // MARK: - 3. Unencrypted secret redaction

    @Test func unencryptedSnapshotRedactsSecretBearingURLsAndSourceFields() throws {
        let secretAddonURL = "https://my-addon.example:8443/realdebrid=SUPER_SECRET_DEBRID_TOKEN/manifest.json?apikey=LEAKED"
        let sourceWithSecrets = SourceConfiguration(
            id: SourceID("plex-1"),
            kind: .plex,
            name: "Living Room Plex",
            settings: [
                "server": "http://192.168.1.20:32400",
                "machineID": "abc123",
                "token": "SHOULD_BE_STRIPPED_TOKEN",
                "password": "SHOULD_BE_STRIPPED_PASSWORD",
                "apiKey": "SHOULD_BE_STRIPPED_API_KEY",
                "bookmark": "SHOULD_BE_STRIPPED_BOOKMARK",
            ]
        )

        let snapshot = BackupSnapshot(
            nonSecretSources: [sourceWithSecrets],
            addonMetadata: [
                BackupAddonMetadata(
                    id: "custom.secret",
                    kind: .custom,
                    origin: secretAddonURL,
                    name: "Custom Add-on"
                ),
            ],
            encryptedSecrets: nil
        )

        let json = String(decoding: try snapshot.encodedData(), as: UTF8.self)

        // Add-on origin keeps only scheme://host:port; path/query/debrid token are stripped.
        #expect(snapshot.addonMetadata.first?.origin == "https://my-addon.example:8443")
        #expect(!json.contains("SUPER_SECRET_DEBRID_TOKEN"))
        #expect(!json.contains("LEAKED"))
        #expect(!json.contains("manifest.json"))

        // Source keeps non-secret settings and strips secret-like fields.
        let sanitizedSource = try #require(snapshot.nonSecretSources.first)
        #expect(sanitizedSource.settings["server"] == "http://192.168.1.20:32400")
        #expect(sanitizedSource.settings["machineID"] == "abc123")
        #expect(!json.contains("SHOULD_BE_STRIPPED_TOKEN"))
        #expect(!json.contains("SHOULD_BE_STRIPPED_PASSWORD"))
        #expect(!json.contains("SHOULD_BE_STRIPPED_API_KEY"))
        #expect(!json.contains("SHOULD_BE_STRIPPED_BOOKMARK"))
    }

    // MARK: - 4. Future schema version rejection

    @Test func futureSchemaVersionIsRejectedCleanly() throws {
        let futureJSON = Data(#"{"schemaVersion":99,"exportedAt":"2030-01-01T00:00:00Z","appVersion":"9.0"}"#.utf8)
        do {
            _ = try BackupSnapshot.decode(from: futureJSON)
            Issue.record("Expected unsupportedSchemaVersion(99) error")
        } catch let error as BackupSnapshotError {
            #expect(error == .unsupportedSchemaVersion(99))
            #expect(error.errorDescription?.contains("version 99") == true)
        }

        let invalidVersionJSON = Data(#"{"schemaVersion":0}"#.utf8)
        #expect(throws: BackupSnapshotError.invalidFormat) {
            _ = try BackupSnapshot.decode(from: invalidVersionJSON)
        }

        let garbageJSON = Data("not-json".utf8)
        #expect(throws: BackupSnapshotError.invalidFormat) {
            _ = try BackupSnapshot.decode(from: garbageJSON)
        }
    }

    // MARK: - 5. >64 KB chunked KeyHandoff round-trip

    @Test func chunkedKeyHandoffRoundTripOver64KB() throws {
        // Build a large snapshot (>160 KB uncompressed, with varied entries so compressed payload
        // spans multiple chunks and exceeds the legacy 64 KB single-frame cap).
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        var watchlist: [WatchlistEntry] = []
        var progress: [WatchProgress] = []
        for i in 1...600 {
            let uniqueTag = UUID().uuidString + "-" + UUID().uuidString
            let title = Title(
                key: .movie(tmdbID: i),
                kind: .movie,
                name: "Film \(i) \(uniqueTag)",
                overview: "Synopsis \(i): \(uniqueTag) \(UUID().uuidString)"
            )
            watchlist.append(WatchlistEntry(title: title, addedAt: now, updatedAt: now, position: Double(i)))
            progress.append(WatchProgress(key: title.key, position: Double(i * 10), duration: 7200, updatedAt: now))
        }

        let snapshot = BackupSnapshot(
            exportedAt: now,
            appVersion: "2.3.0",
            profiles: [Profile.makeDefault(name: "Living Room")],
            preferences: ["bluebox.playback.skipForward": "30"],
            addonMetadata: [
                BackupAddonMetadata(id: "preset.torrentio", kind: .preset, origin: "torrentio", name: "Torrentio"),
            ],
            library: BackupLibrary(watchlist: watchlist, progress: progress)
        )

        let encoded = try snapshot.encodedData()
        #expect(encoded.count > 128 * 1024, "Test payload must exceed 64 KB (actual: \(encoded.count) bytes)")

        let key = SymmetricKey(size: .bits256)
        let (header, chunks) = try KeyHandoffChunking.encode(
            payload: encoded,
            kind: .backupSnapshot,
            using: key
        )

        #expect(header.version == KeyHandoffChunkHeader.currentVersion)
        #expect(header.kind == .backupSnapshot)
        #expect(header.uncompressedSize == encoded.count)
        #expect(chunks.count >= 2, "Expected multiple chunks for >128 KB high-entropy snapshot, got \(chunks.count)")

        // Every individual JSON-encoded chunk frame must stay under 64 KB.
        let encoder = JSONEncoder()
        for chunk in chunks {
            let frameBytes = try encoder.encode(chunk)
            #expect(frameBytes.count < 64 * 1024, "Chunk \(chunk.index) exceeded 64 KB wire cap (\(frameBytes.count) bytes)")
        }

        // Reassemble on the receiving side and decode back to the exact snapshot.
        var reassembler = try KeyHandoffChunking.Reassembler(header: header, key: key)
        for chunk in chunks {
            try reassembler.append(chunk)
        }
        #expect(reassembler.isComplete)
        let reassembled = try reassembler.finalize()
        let decoded = try BackupSnapshot.decode(from: reassembled)
        #expect(decoded == snapshot)

        // Wrong key must fail decryption.
        let wrongKey = SymmetricKey(size: .bits256)
        var wrongReassembler = try KeyHandoffChunking.Reassembler(header: header, key: wrongKey)
        #expect(throws: KeyHandoffChunkError.decryptionFailed) {
            try wrongReassembler.append(chunks[0])
        }

        // Out-of-order chunk must be rejected.
        if chunks.count >= 2 {
            var orderReassembler = try KeyHandoffChunking.Reassembler(header: header, key: key)
            #expect(throws: KeyHandoffChunkError.invalidChunk) {
                try orderReassembler.append(chunks[1])
            }
        }
    }
}
