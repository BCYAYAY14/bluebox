import CryptoKit
import Foundation
import Network
import Sync

/// A shortcut for commands while both devices are on the account channel.
/// The TV shares a fresh session key on that channel, never in Bonjour.
/// Acks and retries still take the normal route with the same command ID.
@MainActor final class RemoteLocalLink {
    private static let service = "_bluebox-pad._tcp"
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var outgoing: NWConnection?
    private var destination: String?
    private var retryAfter: ContinuousClock.Instant?
    private var nextListen: ContinuousClock.Instant?
    private(set) var offer: RemoteDevice.LocalOffer?
    private(set) var connected = false
    var connecting: Bool { outgoing != nil && !connected }
    var port: NWEndpoint.Port? { listener?.port }
    var receive: ((RemoteCommand) -> Void)?
    var changed: (() -> Void)?

    private static func parameters(_ offer: RemoteDevice.LocalOffer) -> NWParameters? {
        guard offer.secret.count == 32 else { return nil }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let secret = offer.secret.withUnsafeBytes { DispatchData(bytes: $0) }
        let name = Data(offer.service.uuidString.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, name as __DispatchData)
        sec_protocol_options_set_tls_pre_shared_key_identity_hint(options, name as __DispatchData)
        // Require the PSK, including when the peer offers a trusted certificate.
        sec_protocol_options_set_verify_block(options, { _, _, finish in finish(false) }, .main)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        guard let suite = tls_ciphersuite_t(rawValue: 0x00A8) else { return nil } // TLS_PSK_WITH_AES_128_GCM_SHA256
        sec_protocol_options_append_tls_ciphersuite(options, suite)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        return NWParameters(tls: tls, tcp: tcp)
    }

    func listen(advertise: Bool = true) {
        guard listener == nil else { return }
        if let nextListen, nextListen > .now { return }
        nextListen = .now.advanced(by: .seconds(30))
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let invitation = RemoteDevice.LocalOffer(service: UUID(), secret: key)
        guard let parameters = Self.parameters(invitation),
              let listener = Self.makeListener(parameters, loopback: !advertise) else { return }
        self.listener = listener
        if advertise { listener.service = .init(name: invitation.service.uuidString, type: Self.service) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.nextListen = nil
                    self.offer = invitation
                    self.changed?()
                case .failed, .cancelled:
                    self.nextListen = .now.advanced(by: .seconds(30))
                    self.stop()
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener, self.clients.count < 4 else {
                    connection.cancel()
                    return
                }
                self.clients[ObjectIdentifier(connection)] = connection
                self.start(connection)
                self.read(connection, length: nil)
            }
        }
        listener.start(queue: .main)
    }

    private static func makeListener(_ parameters: NWParameters, loopback: Bool) -> NWListener? {
        if loopback { parameters.requiredInterfaceType = .loopback }
        return try? NWListener(using: parameters)
    }

    func connect(to target: String, offer: RemoteDevice.LocalOffer, endpoint: NWEndpoint? = nil) {
        if destination == target, self.offer == offer {
            if outgoing != nil || (retryAfter.map { $0 > .now } ?? false) { return }
        }
        stop()
        guard let parameters = Self.parameters(offer) else { return }
        self.offer = offer
        destination = target
        let service = NWEndpoint.service(name: offer.service.uuidString, type: Self.service, domain: "local.", interface: nil)
        let connection = NWConnection(to: endpoint ?? service, using: parameters)
        outgoing = connection
        start(connection)
        // Replies travel over the account channel. EOF here means the TV
        // stopped listening, so the very next command needs the usual route.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self, weak connection] _, _, _, _ in
            Task { @MainActor in if let connection { self?.drop(connection) } }
        }
    }

    private func start(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, let connection else { return }
                switch state {
                case .ready:
                    if self.outgoing === connection { self.connected = true }
                case .failed, .cancelled, .waiting: self.drop(connection)
                default: break
                }
            }
        }
        connection.start(queue: .main)
        Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(6))
            guard let connection, connection.state != .ready else { return }
            self?.drop(connection)
        }
    }

    // Two bytes of length followed by one JSON command. A short read, zero
    // length, or malformed command closes this connection only.
    private func read(_ connection: NWConnection, length: Int?) {
        let count = length ?? 2
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self, weak connection] bytes, _, ended, error in
            Task { @MainActor in
                guard let self, let connection, self.clients[ObjectIdentifier(connection)] != nil else { return }
                guard let bytes, bytes.count == count, error == nil else { self.drop(connection); return }
                if length == nil {
                    let size = bytes.reduce(0) { ($0 << 8) | Int($1) }
                    guard size > 0, !ended else { self.drop(connection); return }
                    self.read(connection, length: size)
                } else {
                    guard let command = try? JSONDecoder().decode(RemoteCommand.self, from: bytes) else {
                        self.drop(connection)
                        return
                    }
                    self.receive?(command)
                    if ended { self.drop(connection) } else { self.read(connection, length: nil) }
                }
            }
        }
    }

    func send(_ command: RemoteCommand) -> Bool {
        guard connected, let connection = outgoing, destination == command.target,
              let data = try? JSONEncoder().encode(command), data.count <= Int(UInt16.max) else { return false }
        var message = Data([UInt8(data.count >> 8), UInt8(data.count & 255)])
        message.append(data)
        connection.send(content: message, completion: .contentProcessed { [weak self, weak connection] error in
            if error != nil {
                Task { @MainActor in if let connection { self?.drop(connection) } }
            }
        })
        return true
    }

    private func drop(_ connection: NWConnection) {
        if outgoing === connection {
            retryAfter = .now.advanced(by: .seconds(15))
            outgoing = nil
            connected = false
        }
        clients[ObjectIdentifier(connection)] = nil
        connection.cancel()
    }

    func stop() {
        if let outgoing { drop(outgoing) }
        listener?.cancel()
        listener = nil
        for connection in clients.values { connection.cancel() }
        clients.removeAll()
        offer = nil
        destination = nil
        retryAfter = nil
    }
}
