import Addons
import CryptoKit
import Domain
@testable import Features
import Foundation
import Testing

/// Send to Apple TV's pairing: both ends reach the same number and key, a
/// changed half is caught, and the bundle says what's in it.
struct KeyHandoffTests {
    @Test func bothEndsShowTheSameNumberAndSealWithTheSameKey() throws {
        let phone = Curve25519.KeyAgreement.PrivateKey(), tv = Curve25519.KeyAgreement.PrivateKey()
        let p = phone.publicKey.rawRepresentation, t = tv.publicKey.rawRepresentation
        let phoneShared = try phone.sharedSecretFromKeyAgreement(with: tv.publicKey)
        let tvShared = try tv.sharedSecretFromKeyAgreement(with: phone.publicKey)

        let code = KeyHandoffCrypto.comparisonCode(phoneShared, phone: p, tv: t)
        #expect(code == KeyHandoffCrypto.comparisonCode(tvShared, phone: p, tv: t))
        #expect(code.count == 7 && code.filter(\.isNumber).count == 6)

        let bundle = KeyBundle(tmdb: "tmdb-key", debridProvider: .realDebrid, debridKey: "rd-key")
        let sealed = try ChaChaPoly.seal(JSONEncoder().encode(bundle),
                                         using: KeyHandoffCrypto.sealingKey(phoneShared, phone: p, tv: t)).combined
        let opened = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed),
                                         using: KeyHandoffCrypto.sealingKey(tvShared, phone: p, tv: t))
        #expect(try JSONDecoder().decode(KeyBundle.self, from: opened) == bundle)
    }

    @Test func someoneInTheMiddleGetsAnotherNumberAndCantOpenTheKeys() throws {
        let phone = Curve25519.KeyAgreement.PrivateKey(), tv = Curve25519.KeyAgreement.PrivateKey()
        let middle = Curve25519.KeyAgreement.PrivateKey()
        let p = phone.publicKey.rawRepresentation, t = tv.publicKey.rawRepresentation, m = middle.publicKey.rawRepresentation
        // The phone agreed with the middle, thinking it was the TV; the TV with the middle too.
        let phoneSide = try phone.sharedSecretFromKeyAgreement(with: middle.publicKey)
        let tvSide = try tv.sharedSecretFromKeyAgreement(with: middle.publicKey)
        #expect(KeyHandoffCrypto.comparisonCode(phoneSide, phone: p, tv: m) != KeyHandoffCrypto.comparisonCode(tvSide, phone: m, tv: t))

        let sealed = try ChaChaPoly.seal(Data("keys".utf8), using: KeyHandoffCrypto.sealingKey(phoneSide, phone: p, tv: m)).combined
        #expect(throws: (any Error).self) {
            try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: KeyHandoffCrypto.sealingKey(tvSide, phone: m, tv: t))
        }
    }

    @Test func aRevealThatDoesntMatchTheCommitmentIsCaught() {
        let key = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let other = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let nonce = Data(repeating: 7, count: 32)
        let commitment = KeyHandoffCrypto.commitment(publicKey: key, nonce: nonce)
        #expect(KeyHandoffCrypto.commitment(publicKey: key, nonce: nonce) == commitment)
        #expect(KeyHandoffCrypto.commitment(publicKey: other, nonce: nonce) != commitment)
        #expect(KeyHandoffCrypto.commitment(publicKey: key, nonce: Data(repeating: 8, count: 32)) != commitment)
    }

    @Test func messagesSurviveTheWire() throws {
        let messages: [KeyHandoffMessage] = [
            .hello(name: "Sam's iPhone", commitment: Data([1, 2, 3])), .key(name: "Living Room", publicKey: Data([4])),
            .reveal(publicKey: Data([5]), nonce: Data([6])), .sealed(Data([7, 8])), .received,
        ]
        for m in messages {
            #expect(try JSONDecoder().decode(KeyHandoffMessage.self, from: JSONEncoder().encode(m)) == m)
        }
    }

    /// The two ends over Bonjour on this machine: find, pair, compare, send, receive.
    @MainActor @Test(.timeLimit(.minutes(1))) func anIPhoneSendsKeysToATVOnTheSameNetwork() async throws {
        let receiver = KeyHandoffReceiver()
        let tvName = "Bluebox Test TV \(UUID().uuidString.prefix(6))"
        receiver.start(name: tvName)
        defer { receiver.stop() }
        let sender = KeyHandoffSender()
        sender.startBrowsing()
        defer { sender.stop() }

        let tv = try #require(await until { sender.tvs.first { $0.name == tvName } })
        await sender.pair(with: tv)
        guard case .comparing(let phoneCode, _) = sender.phase else { Issue.record("not paired: \(sender.phase)"); return }
        let tvCode = await until { if case .comparing(let code, _) = receiver.phase { code } else { nil } }
        #expect(tvCode == phoneCode)

        let bundle = KeyBundle(tmdb: "tmdb-key", debridProvider: .realDebrid, debridKey: "rd-key")
        await sender.send(bundle)
        #expect(sender.phase == .sent(tv: tvName))
        let arrived = await until { if case .received(let b, _) = receiver.phase { b } else { nil } }
        #expect(arrived == bundle)
    }

    @Test func parseAddressAcceptsHostAndPortAndRejectsMalformedInput() {
        #expect(KeyHandoffSender.parseAddress("192.168.1.20:51234")?.host == "192.168.1.20")
        #expect(KeyHandoffSender.parseAddress("192.168.1.20:51234")?.port == 51234)
        #expect(KeyHandoffSender.parseAddress("  apple-tv.local:8080 \n")?.host == "apple-tv.local")
        #expect(KeyHandoffSender.parseAddress("  apple-tv.local:8080 \n")?.port == 8080)
        #expect(KeyHandoffSender.parseAddress("[fe80::1]:51234")?.host == "fe80::1")
        #expect(KeyHandoffSender.parseAddress("[fe80::1]:51234")?.port == 51234)
        #expect(KeyHandoffSender.parseAddress("") == nil)
        #expect(KeyHandoffSender.parseAddress("192.168.1.20") == nil)
        #expect(KeyHandoffSender.parseAddress("192.168.1.20:0") == nil)
        #expect(KeyHandoffSender.parseAddress("192.168.1.20:70000") == nil)
        #expect(KeyHandoffSender.parseAddress(":51234") == nil)
        #expect(KeyHandoffSender.parseAddress("fe80::1:51234") == nil)
    }

    /// Direct IP:port fallback (no Bonjour browsing): pair, compare, send, receive.
    @MainActor @Test(.timeLimit(.minutes(1))) func anIPhoneSendsKeysDirectlyByAddressWithoutBonjour() async throws {
        let receiver = KeyHandoffReceiver()
        receiver.start(name: "Direct Test TV")
        defer { receiver.stop() }
        let port = try #require(await until { receiver.listenPort })

        let sender = KeyHandoffSender()
        defer { sender.stop() }
        let address = "127.0.0.1:\(port)"
        await sender.pair(address: address)
        guard case .comparing(let phoneCode, _) = sender.phase else { Issue.record("not paired: \(sender.phase)"); return }
        let tvCode = await until { if case .comparing(let code, _) = receiver.phase { code } else { nil } }
        #expect(tvCode == phoneCode)

        let bundle = KeyBundle(tmdb: "tmdb-direct", debridProvider: .torBox, debridKey: "tb-key")
        await sender.send(bundle)
        #expect(sender.phase == .sent(tv: address))
        let arrived = await until { if case .received(let b, _) = receiver.phase { b } else { nil } }
        #expect(arrived == bundle)
    }

    @MainActor private func until<T>(seconds: Double = 20, _ value: @MainActor () -> T?) async -> T? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let v = value() { return v }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    @Test func theBundleNamesWhatItHolds() {
        #expect(KeyBundle().isEmpty)
        // A debrid service without its key isn't sent as one.
        #expect(KeyBundle(debridProvider: .realDebrid).isEmpty)
        let full = KeyBundle(connectLink: "bluebox://connect?url=x&key=y", tmdb: "a", omdb: "b",
                             openSubtitles: "c", subdl: "d", debridProvider: .torBox, debridKey: "e")
        #expect(full.names.count == 6)
        #expect(full.names.contains(DebridProvider.torBox.title))
    }

    /// Send Sources from iPhone: servers keep their sign-in and settings through
    /// the bundle, are listed by name, and add-ons are counted.
    @Test func serversAndAddOnsTravelInTheBundle() throws {
        let plex = SourceConfiguration(id: SourceID("plex-1234"), kind: .plex, name: "Living Room",
                                       settings: ["server": "http://192.168.1.20:32400", "machineID": "abc"])
        let bundle = KeyBundle(servers: [.init(config: plex, secret: "fake-plex-token")],
                               addonLinks: ["https://addon.invalid/manifest.json", "https://other.invalid/manifest.json"])
        let decoded = try JSONDecoder().decode(KeyBundle.self, from: JSONEncoder().encode(bundle))
        #expect(decoded == bundle)
        #expect(decoded.servers?.first?.config.settings["machineID"] == "abc")
        #expect(bundle.names.contains("Living Room"))
        #expect(bundle.names.count == 2)
        #expect(!bundle.isEmpty)
    }
}
