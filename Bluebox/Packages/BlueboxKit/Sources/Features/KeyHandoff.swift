import Addons
import CryptoKit
#if canImport(Darwin)
import Darwin
#endif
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
    /// Kept 100% backwards-compatible for legacy `KeyBundle` transfers.
    case sealed(Data)
    /// iPhone → TV: begins a versioned, zlib-compressed, chunked transfer (supports >64 KB up to 10 MB).
    case chunkedStart(KeyHandoffChunkHeader)
    /// iPhone → TV: one individually-sealed chunk of a chunked transfer.
    case chunk(KeyHandoffChunkFrame)
    /// iPhone → TV: marks the end of all chunks in a chunked transfer.
    case chunkedEnd
    /// TV → iPhone: it arrived and opened.
    case received
}

enum KeyHandoffError: LocalizedError, Equatable {
    case closed, tooLarge, unexpected, commitmentMismatch, cantOpen, localNetworkDenied, timedOut, invalidAddress

    var errorDescription: String? {
        switch self {
        case .closed: String(localized: "The connection closed. Try again.")
        case .tooLarge, .unexpected: String(localized: "The other device answered something Bluebox didn't expect.")
        case .commitmentMismatch, .cantOpen: String(localized: "The keys couldn't be checked, so they weren't used. Try again.")
        case .localNetworkDenied: String(localized: "Allow Local Network access for Bluebox in Settings to send keys to your Apple TV.")
        case .timedOut: String(localized: "The connection timed out. Make sure both devices are on the same Wi-Fi network and try again.")
        case .invalidAddress: String(localized: "Enter the address shown on your Apple TV, like 192.168.1.20:51234.")
        }
    }

    static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) { return true }
        if case .posix(let code) = error, code == .EPERM { return true }
        return false
    }

    static func errorCode(_ error: Error) -> Int? {
        guard let nw = error as? NWError else { return nil }
        switch nw {
        case .dns(let code): return Int(code)
        case .posix(let code): return Int(code.rawValue)
        case .tls(let code): return Int(code)
        default: return nil
        }
    }
}

/// Length-prefixed JSON messages over a TCP connection.
final class KeyHandoffConnection: @unchecked Sendable {
    static let serviceType = "_bluebox-keys._tcp"
    /// Per-frame ceiling (128 KB). Legacy `KeyBundle` frames stay under 64 KB;
    /// chunked transfers send 32 KB compressed chunks (~44 KB Base64 JSON per frame)
    /// and reassemble payloads up to `KeyHandoffChunking.maxUncompressedBytes` (10 MB).
    static let maxLength = 128 * 1024

    let connection: NWConnection
    private let queue = DispatchQueue(label: "app.bluebox.keyhandoff")

    init(_ connection: NWConnection) { self.connection = connection }

    convenience init(to endpoint: NWEndpoint) {
        self.init(NWConnection(to: endpoint, using: .tcp))
    }

    /// Starts the connection and waits until it's ready.
    func start(timeout: Duration = .seconds(20)) async throws {
        let once = ResumeOnce()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.connection.cancel()
        }
        defer { timeoutTask.cancel() }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            if once.claim() { c.resume() }
                        case .failed(let e):
                            let mapped: Error = KeyHandoffError.isPolicyDenied(e) ? KeyHandoffError.localNetworkDenied : e
                            if once.claim() { c.resume(throwing: mapped) }
                        case .waiting(let e):
                            // Transient .waiting happens while Bonjour resolves or iOS asks for
                            // Local Network permission; fail immediately only if access was denied.
                            if KeyHandoffError.isPolicyDenied(e) {
                                if once.claim() { c.resume(throwing: KeyHandoffError.localNetworkDenied) }
                            }
                        case .cancelled:
                            if once.claim() { c.resume(throwing: KeyHandoffError.closed) }
                        default: break
                        }
                    }
                    connection.start(queue: queue)
                }
            } onCancel: {
                connection.cancel()
            }
        } catch KeyHandoffError.closed where !Task.isCancelled && !timeoutTask.isCancelled {
            throw KeyHandoffError.timedOut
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
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let remaining = count - buffer.count
            let chunk: Data = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, complete, error in
                        if let error { c.resume(throwing: error) }
                        else if let data, !data.isEmpty { c.resume(returning: data) }
                        else { c.resume(throwing: complete ? KeyHandoffError.closed : KeyHandoffError.unexpected) }
                    }
                }
            } onCancel: {
                connection.cancel()
            }
            buffer.append(chunk)
        }
        return buffer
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
        /// A full backup snapshot arrived over chunked transfer: Merge, Replace, or Not Now.
        case receivedSnapshot(BackupSnapshot, from: String)
        case failed(String)
    }

    private(set) var phase: Phase = .starting
    /// TCP port once the listener is ready (used for direct IP fallback when Bonjour is unavailable).
    private(set) var listenPort: UInt16?
    /// Local `ip:port` shown on Apple TV so an iPhone can connect directly without Bonjour.
    private(set) var listenAddress: String?
    private var listener: NWListener?
    private var current: KeyHandoffConnection?

    func start(name: String) {
        guard listener == nil else { return }
        DiagnosticTrail.shared.record(.network, .local, .started)
        do {
            let listener = try NWListener(using: .tcp)
            listener.service = NWListener.Service(name: name, type: KeyHandoffConnection.serviceType)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        let port = listener.port?.rawValue
                        self.listenPort = port
                        if let port, let ip = Self.localIPv4Address() {
                            self.listenAddress = "\(ip):\(port)"
                        }
                        DiagnosticTrail.shared.record(.network, .local, .ok, code: port.map(Int.init))
                        if self.phase == .starting { self.phase = .waiting }
                    case .waiting(let e):
                        let result: DiagnosticTrail.Result = KeyHandoffError.isPolicyDenied(e) ? .unauthorized : .failed
                        DiagnosticTrail.shared.record(.network, .waiting, result, code: KeyHandoffError.errorCode(e))
                    case .failed(let e):
                        let result: DiagnosticTrail.Result = KeyHandoffError.isPolicyDenied(e) ? .unauthorized : .failed
                        DiagnosticTrail.shared.record(.network, .local, result, code: KeyHandoffError.errorCode(e))
                        self.phase = .failed(e.localizedDescription)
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
            DiagnosticTrail.shared.record(.network, .local, .failed, code: KeyHandoffError.errorCode(error))
            phase = .failed(error.localizedDescription)
        }
    }

    func stop() {
        listener?.cancel(); listener = nil
        current?.cancel(); current = nil
        listenPort = nil
        listenAddress = nil
    }

    /// Best local IPv4 address for direct LAN pairing (prefers Ethernet/Wi-Fi `en*`).
    static func localIPv4Address() -> String? {
        #if canImport(Darwin)
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &sin.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ip = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            guard !ip.hasPrefix("169.254.") else { continue }
            let iface = String(cString: current.pointee.ifa_name)
            if iface == "en0" || iface == "en1" { return ip }
            if fallback == nil { fallback = ip }
        }
        return fallback
        #else
        return nil
        #endif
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
        Task { [weak self] in
            let timeout = Task {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, self?.current === connection else { return }
                connection.cancel()
            }
            defer { timeout.cancel() }
            do {
                try await connection.start()
                guard case .hello(let name, let commitment) = try await connection.receive() else { throw KeyHandoffError.unexpected }
                let mine = Curve25519.KeyAgreement.PrivateKey()
                let myPublic = mine.publicKey.rawRepresentation
                try await connection.send(.key(name: Self.deviceName, publicKey: myPublic))
                guard case .reveal(let theirs, let nonce) = try await connection.receive() else { throw KeyHandoffError.unexpected }
                guard KeyHandoffCrypto.commitment(publicKey: theirs, nonce: nonce) == commitment else { throw KeyHandoffError.commitmentMismatch }
                let shared = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs))
                guard let self, self.current === connection else { return }
                phase = .comparing(code: KeyHandoffCrypto.comparisonCode(shared, phone: theirs, tv: myPublic), from: name)
                let key = KeyHandoffCrypto.sealingKey(shared, phone: theirs, tv: myPublic)
                let nextMessage = try await connection.receive()
                switch nextMessage {
                case .sealed(let sealed):
                    guard let opened = try? ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: key),
                          let bundle = try? JSONDecoder().decode(KeyBundle.self, from: opened) else { throw KeyHandoffError.cantOpen }
                    try? await connection.send(.received)
                    connection.cancel()
                    guard current === connection else { return }
                    current = nil
                    phase = .received(bundle, from: name)
                case .chunkedStart(let header):
                    var reassembler = try KeyHandoffChunking.Reassembler(header: header, key: key)
                    for _ in 0..<header.totalChunks {
                        guard case .chunk(let frame) = try await connection.receive() else {
                            throw KeyHandoffError.unexpected
                        }
                        try reassembler.append(frame)
                    }
                    guard case .chunkedEnd = try await connection.receive() else {
                        throw KeyHandoffError.unexpected
                    }
                    let payload = try reassembler.finalize()
                    switch header.kind {
                    case .keyBundle:
                        guard let bundle = try? JSONDecoder().decode(KeyBundle.self, from: payload) else {
                            throw KeyHandoffError.cantOpen
                        }
                        try? await connection.send(.received)
                        connection.cancel()
                        guard current === connection else { return }
                        current = nil
                        phase = .received(bundle, from: name)
                    case .backupSnapshot:
                        let snapshot = try BackupSnapshot.decode(from: payload)
                        try? await connection.send(.received)
                        connection.cancel()
                        guard current === connection else { return }
                        current = nil
                        phase = .receivedSnapshot(snapshot, from: name)
                    }
                default:
                    throw KeyHandoffError.unexpected
                }
            } catch {
                connection.cancel()
                guard let self, self.current === connection else { return }
                self.current = nil
                // An iPhone that gave up (Cancel, or the numbers didn't match) just goes back to waiting.
                if case .comparing = self.phase { self.phase = .waiting } else if error as? KeyHandoffError != .closed {
                    self.phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                } else { self.phase = .waiting }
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
        var id: NWEndpoint { endpoint }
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
    /// Non-fatal Bonjour browsing error (e.g. blocked under LiveContainer); manual IP pairing still works.
    private(set) var browseError: String?
    private var browser: NWBrowser?
    private var connection: KeyHandoffConnection?
    private var sealingKey: SymmetricKey?

    func startBrowsing() {
        guard browser == nil else { return }
        browseError = nil
        DiagnosticTrail.shared.record(.network, .search, .started)
        let browser = NWBrowser(for: .bonjour(type: KeyHandoffConnection.serviceType, domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.browser === browser else { return }
                switch state {
                case .ready:
                    self.browseError = nil
                    DiagnosticTrail.shared.record(.network, .search, .ok)
                case .failed(let e):
                    let denied = KeyHandoffError.isPolicyDenied(e)
                    DiagnosticTrail.shared.record(.network, .search, denied ? .unauthorized : .failed,
                                                  code: KeyHandoffError.errorCode(e))
                    self.browseError = denied ? KeyHandoffError.localNetworkDenied.localizedDescription : e.localizedDescription
                case .waiting(let e) where KeyHandoffError.isPolicyDenied(e):
                    DiagnosticTrail.shared.record(.network, .search, .unauthorized, code: KeyHandoffError.errorCode(e))
                    self.browseError = KeyHandoffError.localNetworkDenied.localizedDescription
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> FoundTV? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return FoundTV(name: name, endpoint: result.endpoint)
            }.sorted { $0.name < $1.name }
            Task { @MainActor in
                guard let self, self.browser === browser else { return }
                if self.tvs.count != found.count {
                    DiagnosticTrail.shared.record(.network, .search, found.isEmpty ? .empty : .ok, count: found.count)
                }
                self.tvs = found
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    /// Parses a direct `host:port` (or `[ipv6]:port`) address typed by the user.
    nonisolated static func parseAddress(_ raw: String) -> (host: String, port: UInt16)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let host: String
        let portString: Substring
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]"),
                  let colon = trimmed[close...].firstIndex(of: ":"),
                  colon == trimmed.index(after: close) else { return nil }
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            portString = trimmed[trimmed.index(after: colon)...]
        } else {
            guard let colon = trimmed.lastIndex(of: ":") else { return nil }
            let hostPart = trimmed[..<colon]
            guard !hostPart.contains(":") else { return nil }
            host = String(hostPart)
            portString = trimmed[trimmed.index(after: colon)...]
        }
        guard !host.isEmpty, let port = UInt16(portString), port > 0 else { return nil }
        return (host, port)
    }

    /// Connects directly to an Apple TV by `ip:port`, bypassing Bonjour discovery.
    func pair(address raw: String) async {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Self.parseAddress(trimmed),
              let port = NWEndpoint.Port(rawValue: parsed.port) else {
            phase = .failed(KeyHandoffError.invalidAddress.localizedDescription)
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(parsed.host), port: port)
        await pair(with: FoundTV(name: trimmed, endpoint: endpoint))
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
        DiagnosticTrail.shared.record(.network, .connect, .started)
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
            DiagnosticTrail.shared.record(.network, .connect, .ok)
            phase = .comparing(code: KeyHandoffCrypto.comparisonCode(shared, phone: myPublic, tv: theirs), tv: tv.name)
        } catch {
            fail(error, on: connection)
        }
    }

    /// The numbers match: seal the bundle and send it.
    /// Uses the legacy single-frame `.sealed` message when it fits within 64 KB so older
    /// Apple TVs remain 100% compatible, and falls back to chunked transfer for larger bundles.
    func send(_ bundle: KeyBundle) async {
        guard let connection, let sealingKey, case .comparing(_, let tv) = phase else { return }
        phase = .sending
        do {
            let encoded = try JSONEncoder().encode(bundle)
            let sealed = try ChaChaPoly.seal(encoded, using: sealingKey).combined
            // Base64 expands by ~4/3; 44 KB raw stays well under the 64 KB legacy wire frame cap.
            if sealed.count <= 44 * 1024 {
                try await connection.send(.sealed(sealed))
            } else {
                try await sendChunked(payload: encoded, kind: .keyBundle, using: sealingKey, on: connection)
            }
            guard case .received = try await connection.receive() else { throw KeyHandoffError.unexpected }
            connection.cancel()
            self.connection = nil
            self.sealingKey = nil
            phase = .sent(tv: tv)
        } catch {
            fail(error, on: connection)
        }
    }

    /// Sends a full `BackupSnapshot` (including large libraries >64 KB) using zlib compression and chunking.
    func sendSnapshot(_ snapshot: BackupSnapshot) async {
        guard let connection, let sealingKey, case .comparing(_, let tv) = phase else { return }
        phase = .sending
        do {
            let encoded = try snapshot.encodedData()
            try await sendChunked(payload: encoded, kind: .backupSnapshot, using: sealingKey, on: connection)
            guard case .received = try await connection.receive() else { throw KeyHandoffError.unexpected }
            connection.cancel()
            self.connection = nil
            self.sealingKey = nil
            phase = .sent(tv: tv)
        } catch {
            fail(error, on: connection)
        }
    }

    private func sendChunked(
        payload: Data,
        kind: KeyHandoffPayloadKind,
        using key: SymmetricKey,
        on connection: KeyHandoffConnection
    ) async throws {
        let (header, chunks) = try KeyHandoffChunking.encode(payload: payload, kind: kind, using: key)
        try await connection.send(.chunkedStart(header))
        for chunk in chunks {
            try await connection.send(.chunk(chunk))
        }
        try await connection.send(.chunkedEnd)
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
        let result: DiagnosticTrail.Result = switch error {
        case KeyHandoffError.localNetworkDenied: .unauthorized
        case KeyHandoffError.timedOut: .timeout
        default: .failed
        }
        DiagnosticTrail.shared.record(.network, .connect, result, code: KeyHandoffError.errorCode(error))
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
