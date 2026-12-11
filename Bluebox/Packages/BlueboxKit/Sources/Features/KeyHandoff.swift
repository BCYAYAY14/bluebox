import Addons
import CryptoKit
import Domain
import Foundation
import Network
import Persistence
import Sync
#if canImport(UIKit)
import UIKit
#endif

// Send to Apple TV (the Apple TV page, question 5): the iPhone sends the keys
// typed there to an Apple TV on the same network, so nobody types a debrid
// key with a remote. The TV keyboard still works for anyone without the iPhone app.
//
// Pairing is numeric comparison, as Bluetooth does it. The two agree a key
// (X25519), the iPhone having committed to its half before it sees the TV's,
// and both screens show a 6-digit number made from the key. Someone in the
// middle would have to make both numbers match without knowing either side's
// half in time, a one-in-a-million chance; listening alone learns nothing.
// The iPhone sends only once you've seen the numbers match, sealed with the
// agreed key, and the TV shows what arrived and asks before using it.

/// What the iPhone sends: the keys it has, and its account's connect link.
struct KeyBundle: Codable, Equatable, Sendable {
    /// `bluebox://connect?…`: the server, so the TV can sign in and sync the rest.
    var connectLink: String?
    var tmdb: String?
    var omdb: String?
    var openSubtitles: String?
    var subdl: String?
    var debridProvider: DebridProvider?
    var debridKey: String?
    /// Media servers with their sign-in (Send Sources from iPhone): the TV can't
    /// open folders or .torrent files, but it can use the same servers.
    var servers: [SentServer]?
    /// Add-ons added by link, as `https://…/manifest.json`.
    var addonLinks: [String]?

    /// A Jellyfin, Emby, Plex or WebDAV source: its configuration, and the
    /// token or password the Keychain keeps for it.
    struct SentServer: Codable, Equatable, Sendable {
        var config: SourceConfiguration
        var secret: String
    }

    /// What's in it, by name, for both screens.
    var names: [String] {
        var out: [String] = []
        if connectLink != nil { out.append(String(localized: "Account & Sync")) }
        if let debridProvider, debridProvider != .none, debridKey != nil { out.append(debridProvider.title) }
        if tmdb != nil { out.append("TMDB") }
        if omdb != nil { out.append("OMDb") }
        if openSubtitles != nil { out.append("OpenSubtitles") }
        if subdl != nil { out.append("Subdl") }
        for server in servers ?? [] { out.append(server.config.name) }
        if let count = addonLinks?.count, count > 0 {
            out.append(count == 1 ? String(localized: "1 add-on") : String(localized: "\(String(count)) add-ons"))
        }
        return out
    }

    var isEmpty: Bool { names.isEmpty }
}

/// The pairing's arithmetic, apart from the network so it can be tested.
enum KeyHandoffCrypto {
    static func commitment(publicKey: Data, nonce: Data) -> Data {
        Data(SHA256.hash(data: publicKey + nonce))
    }

    /// The 6-digit number both screens show, as "123 456".
    static func comparisonCode(_ shared: SharedSecret, phone: Data, tv: Data) -> String {
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: phone + tv,
                                                 sharedInfo: Data("bluebox keys code".utf8), outputByteCount: 8)
        let n = key.withUnsafeBytes { $0.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } } % 1_000_000
        let digits = String(format: "%06llu", n)
        return digits.prefix(3) + " " + digits.suffix(3)
    }

    /// The key the bundle is sealed with: from the same agreement, for another purpose.
    static func sealingKey(_ shared: SharedSecret, phone: Data, tv: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: phone + tv,
                                       sharedInfo: Data("bluebox keys seal".utf8), outputByteCount: 32)
    }
}

/// One message between the two, in the order they're sent.
enum KeyHandoffMessage: Codable, Equatable, Sendable {
    /// iPhone → TV: its name, and a commitment to the half it hasn't shown yet.
    case hello(name: String, commitment: Data)
    /// TV → iPhone: the TV's half.
    case key(name: String, publicKey: Data)
    /// iPhone → TV: its half, which must match the commitment.
    case reveal(publicKey: Data, nonce: Data)
    /// iPhone → TV: the bundle, sealed (ChaCha20-Poly1305), once you've compared the numbers.
    case sealed(Data)
    /// TV → iPhone: it arrived and opened.
    case received
}

enum KeyHandoffError: LocalizedError, Equatable {
    case closed, tooLarge, unexpected, commitmentMismatch, cantOpen

    var errorDescription: String? {
        switch self {
        case .closed: String(localized: "The connection closed. Try again.")
        case .tooLarge, .unexpected: String(localized: "The other device answered something Bluebox didn't expect.")
        case .commitmentMismatch, .cantOpen: String(localized: "The keys couldn't be checked, so they weren't used. Try again.")
        }
    }
}

/// Length-prefixed JSON messages over a TCP connection.
final class KeyHandoffConnection: @unchecked Sendable {
    static let serviceType = "_bluebox-keys._tcp"
    private static let maxLength = 64 * 1024

    let connection: NWConnection
    private let queue = DispatchQueue(label: "app.bluebox.keyhandoff")

    init(_ connection: NWConnection) { self.connection = connection }

    convenience init(to endpoint: NWEndpoint) {
        self.init(NWConnection(to: endpoint, using: .tcp))
    }

    /// Starts the connection and waits until it's ready.
    func start() async throws {
        let once = ResumeOnce()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { c.resume() }
                case .failed(let e), .waiting(let e): if once.claim() { c.resume(throwing: e) }
                case .cancelled: if once.claim() { c.resume(throwing: KeyHandoffError.closed) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ message: KeyHandoffMessage) async throws {
        let body = try JSONEncoder().encode(message)
        var length = UInt32(body.count).bigEndian
        let frame = Data(bytes: &length, count: 4) + body
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            })
        }
    }

    func receive() async throws -> KeyHandoffMessage {
        let header = try await read(4)
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= Self.maxLength else { throw KeyHandoffError.tooLarge }
        return try JSONDecoder().decode(KeyHandoffMessage.self, from: try await read(length))
    }

    func cancel() { connection.cancel() }

    private func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, complete, error in
                if let error { c.resume(throwing: error) }
                else if let data, data.count == count { c.resume(returning: data) }
                else { c.resume(throwing: complete ? KeyHandoffError.closed : KeyHandoffError.unexpected) }
            }
        }
    }
}

/// A continuation resumed from more than one callback: only the first counts.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

// MARK: - The TV's side

/// Apple TV: advertises itself while Get Keys from iPhone is open, shows the
/// number to compare, then what arrived, for you to use or turn down.
@MainActor @Observable
final class KeyHandoffReceiver {
    enum Phase: Equatable {
        case starting
        /// Advertising; nobody has connected yet.
        case waiting
        /// An iPhone connected: the number to compare with its screen.
        case comparing(code: String, from: String)
        /// The keys arrived: Use These Keys or Not Now.
        case received(KeyBundle, from: String)
        case failed(String)
    }

    private(set) var phase: Phase = .starting
    private var listener: NWListener?
    private var current: KeyHandoffConnection?

    func start(name: String) {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: .tcp)
            listener.service = NWListener.Service(name: name, type: KeyHandoffConnection.serviceType)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready: if self?.phase == .starting { self?.phase = .waiting }
                    case .failed(let e): self?.phase = .failed(e.localizedDescription)
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(KeyHandoffConnection(connection)) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func stop() {
        listener?.cancel(); listener = nil
        current?.cancel(); current = nil
    }

    /// After Not Now or a failure: wait for the next iPhone.
    func reset() {
        current?.cancel(); current = nil
        phase = listener == nil ? .starting : .waiting
    }

    private func accept(_ connection: KeyHandoffConnection) {
        // One iPhone at a time; a second is turned away until this one is done.
        guard current == nil else { connection.connection.start(queue: .main); connection.cancel(); return }
        current = connection
        Task {
            do {
                try await connection.start()
                guard case .hello(let name, let commitment) = try await connection.receive() else { throw KeyHandoffError.unexpected }
                let mine = Curve25519.KeyAgreement.PrivateKey()
                let myPublic = mine.publicKey.rawRepresentation
                try await connection.send(.key(name: Self.deviceName, publicKey: myPublic))
                guard case .reveal(let theirs, let nonce) = try await connection.receive() else { throw KeyHandoffError.unexpected }
                guard KeyHandoffCrypto.commitment(publicKey: theirs, nonce: nonce) == commitment else { throw KeyHandoffError.commitmentMismatch }
                let shared = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs))
                phase = .comparing(code: KeyHandoffCrypto.comparisonCode(shared, phone: theirs, tv: myPublic), from: name)
                guard case .sealed(let sealed) = try await connection.receive() else { throw KeyHandoffError.unexpected }
                let key = KeyHandoffCrypto.sealingKey(shared, phone: theirs, tv: myPublic)
                guard let opened = try? ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: key),
                      let bundle = try? JSONDecoder().decode(KeyBundle.self, from: opened) else { throw KeyHandoffError.cantOpen }
                try? await connection.send(.received)
                connection.cancel()
                guard current === connection else { return }
                current = nil
                phase = .received(bundle, from: name)
            } catch {
                connection.cancel()
                guard current === connection else { return }
                current = nil
                // An iPhone that gave up (Cancel, or the numbers didn't match) just goes back to waiting.
                if case .comparing = phase { phase = .waiting } else if error as? KeyHandoffError != .closed {
                    phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                } else { phase = .waiting }
            }
        }
    }

    /// The name the iPhone lists this TV by.
    static var deviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Bluebox"
        #endif
    }
}

// MARK: - The iPhone's side

/// iPhone: finds Apple TVs waiting for keys, pairs with one, shows the number
/// to compare, and sends once you've confirmed it matches.
@MainActor @Observable
final class KeyHandoffSender {
    struct FoundTV: Identifiable, Hashable {
        let name: String
        let endpoint: NWEndpoint
        var id: String { name }
    }

    enum Phase: Equatable {
        case browsing
        case connecting(String)
        /// Paired: the number to compare with the TV's screen.
        case comparing(code: String, tv: String)
        case sending
        case sent(tv: String)
        case failed(String)
    }

    private(set) var tvs: [FoundTV] = []
    private(set) var phase: Phase = .browsing
    private var browser: NWBrowser?
    private var connection: KeyHandoffConnection?
    private var sealingKey: SymmetricKey?

    func startBrowsing() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: KeyHandoffConnection.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> FoundTV? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return FoundTV(name: name, endpoint: result.endpoint)
            }.sorted { $0.name < $1.name }
            Task { @MainActor in self?.tvs = found }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel(); browser = nil
        connection?.cancel(); connection = nil
        sealingKey = nil
    }

    func pair(with tv: FoundTV) async {
        connection?.cancel()
        sealingKey = nil
        phase = .connecting(tv.name)
        let connection = KeyHandoffConnection(to: tv.endpoint)
        self.connection = connection
        do {
            try await connection.start()
            let mine = Curve25519.KeyAgreement.PrivateKey()
            let myPublic = mine.publicKey.rawRepresentation
            let nonce = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
            try await connection.send(.hello(name: KeyHandoffReceiver.deviceName,
                                             commitment: KeyHandoffCrypto.commitment(publicKey: myPublic, nonce: nonce)))
            guard case .key(_, let theirs) = try await connection.receive() else { throw KeyHandoffError.unexpected }
            try await connection.send(.reveal(publicKey: myPublic, nonce: nonce))
            let shared = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs))
            guard self.connection === connection else { return }
            sealingKey = KeyHandoffCrypto.sealingKey(shared, phone: myPublic, tv: theirs)
            phase = .comparing(code: KeyHandoffCrypto.comparisonCode(shared, phone: myPublic, tv: theirs), tv: tv.name)
        } catch {
            fail(error, on: connection)
        }
    }

    /// The numbers match: seal the bundle and send it.
    func send(_ bundle: KeyBundle) async {
        guard let connection, let sealingKey, case .comparing(_, let tv) = phase else { return }
        phase = .sending
        do {
            let sealed = try ChaChaPoly.seal(try JSONEncoder().encode(bundle), using: sealingKey).combined
            try await connection.send(.sealed(sealed))
            guard case .received = try await connection.receive() else { throw KeyHandoffError.unexpected }
            connection.cancel()
            self.connection = nil
            self.sealingKey = nil
            phase = .sent(tv: tv)
        } catch {
            fail(error, on: connection)
        }
    }

    /// Back to the list (the numbers didn't match, or you changed your mind).
    func cancel() {
        connection?.cancel(); connection = nil
        sealingKey = nil
        phase = .browsing
    }

    private func fail(_ error: Error, on connection: KeyHandoffConnection) {
        connection.cancel()
        guard self.connection === connection else { return }
        self.connection = nil
        sealingKey = nil
        phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }
}

// MARK: - Reading and using keys

extension AppModel {
    /// Everything this device can send: its keys, and its server if it has one.
    func keyBundleToSend() -> KeyBundle {
        func read(_ account: String) -> String? {
            (try? secrets.read(account)).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let debrid = addonSettings.debrid
        return KeyBundle(connectLink: account.connectLink?.absoluteString,
                         tmdb: read(SecretAccount.tmdb), omdb: read(SecretAccount.omdb),
                         openSubtitles: read(SecretAccount.openSubtitles), subdl: read(SecretAccount.subdl),
                         debridProvider: debrid == .none ? nil : debrid,
                         debridKey: debrid == .none || debridKey.isEmpty ? nil : debridKey,
                         servers: serversToSend(), addonLinks: addonLinksToSend())
    }

    /// The servers whose sign-in this device holds. Folders and torrents stay:
    /// an Apple TV has no files to open.
    private func serversToSend() -> [KeyBundle.SentServer]? {
        let sent = sourceConfigurations.compactMap { config -> KeyBundle.SentServer? in
            guard [.jellyfin, .emby, .plex, .webdav].contains(config.kind),
                  let secret = (try? secrets.read(SecretAccount.source(config.id.rawValue))).flatMap({ $0 }), !secret.isEmpty
            else { return nil }
            return KeyBundle.SentServer(config: config, secret: secret)
        }
        return sent.isEmpty ? nil : sent
    }

    /// Links of add-ons added by link (the built-in ones need none).
    private func addonLinksToSend() -> [String]? {
        let links = addonSettings.addons.compactMap { addon -> String? in
            guard case .custom = addon.kind else { return nil }
            return addonSettings.customLinks[addon.id].flatMap { $0.isEmpty ? nil : $0 }
                ?? (try? secrets.read(SecretAccount.addonLink(addon.id))).flatMap { $0 }
        }
        return links.isEmpty ? nil : links
    }

    /// Uses what arrived, through the same paths as typing each key in Settings
    /// (so each is checked the same way). Returns the names of any that failed.
    func useKeyBundle(_ bundle: KeyBundle) async -> [String] {
        var failed: [String] = []
        if let provider = bundle.debridProvider, provider != .none, let key = bundle.debridKey {
            var settings = addonSettings
            settings.debrid = provider
            setAddonSettings(settings)
            setDebridKey(key)
        }
        if let tmdb = bundle.tmdb { do { try await saveTMDBCredential(tmdb) } catch { failed.append("TMDB") } }
        if let omdb = bundle.omdb { do { try await saveOMDbKey(omdb) } catch { failed.append("OMDb") } }
        if let key = bundle.openSubtitles { do { try await saveOpenSubtitlesKey(key) } catch { failed.append("OpenSubtitles") } }
        if let key = bundle.subdl { do { try await saveSubdlKey(key) } catch { failed.append("Subdl") } }
        for server in bundle.servers ?? [] where !hasServer(server.config) {
            do { try await addSentServer(server) } catch { failed.append(server.config.name) }
        }
        for link in bundle.addonLinks ?? [] {
            do { try await addAddon(link: link) }
            catch AddonError.alreadyInstalled { continue }
            catch { failed.append(AddonURL.displayHost(link)) }
        }
        // Last: the server's link asks to connect (AccountLinkBanner), then to sign in.
        if let link = bundle.connectLink.flatMap(URL.init(string:)), ConnectLink.matches(link) { handleOpenURL(link) }
        return failed
    }
}
