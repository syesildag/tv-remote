import CryptoKit
import Foundation
import Network
import os
@testable import RemoteCore

/// A simulated TV: pairing with a code, and a remote service that writes down what it receives.
public final class FakeTV: Sendable {
    struct State {
        var paired: Set<Data> = []
        var code: String?
        var secret: Data?
        var log: [String] = []
        var remotes: [NWConnection] = []
        var pings = true
        var pingsAfter = 5.0
        var tellsApp = true
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let queue = DispatchQueue(label: "fake-tv")
    private let identity: Identity
    private let remote: NWListener
    private let pairing: NWListener
    public let port: UInt16
    public var address: Address { Address(host: "127.0.0.1", port: port) }

    public init(port: UInt16? = nil, name: String? = nil, folder: URL? = nil) throws {
        if let folder { identity = try Identity.stored(in: folder) } else {
            let (key, certificate) = try Identity.make(name: "Fake TV")
            identity = try Identity(key: key, certificate: certificate)
        }
        let state = state, queue = queue, identity = identity
        var tries = 0
        while true { // Another program may already use a port that was chosen by chance.
            let chosen = port ?? UInt16.random(in: 20_000...48_000) & ~1
            let remote = try NWListener(using: Self.parameters(identity, queue) { certificate in
                state.withLock { $0.paired.contains(certificate) }
            }, on: NWEndpoint.Port(rawValue: chosen)!)
            let pairing = try NWListener(using: Self.parameters(identity, queue) { _ in true }, on: NWEndpoint.Port(rawValue: chosen + 1)!)
            if let name { remote.service = .init(name: name, type: Discovery.type) }
            do {
                try Self.start(remote, queue)
                try Self.start(pairing, queue)
                self.port = chosen
                self.remote = remote
                self.pairing = pairing
                break
            } catch {
                remote.cancel()
                pairing.cancel()
                tries += 1
                if port != nil || tries == 10 { throw error }
            }
        }
        remote.newConnectionHandler = { [weak self] in self?.serveRemote($0) }
        pairing.newConnectionHandler = { [weak self] in self?.servePairing($0) }
    }

    /// Returns when the listener is ready, so that the first connection never comes too early.
    private static func start(_ listener: NWListener, _ queue: DispatchQueue) throws {
        let done = DispatchSemaphore(value: 0)
        let failure = OSAllocatedUnfairLock<NWError?>(initialState: nil)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: done.signal()
            case .failed(let error), .waiting(let error):
                failure.withLock { $0 = error }
                done.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: queue)
        guard done.wait(timeout: .now() + 5) == .success else { throw NWError.posix(.ETIMEDOUT) }
        if let error = failure.withLock({ $0 }) { throw error }
    }

    deinit { stop() }

    public func stop() {
        remote.cancel()
        pairing.cancel()
        dropConnections()
    }

    // For the tests

    public var code: String? { state.withLock { $0.code } }
    public var log: [String] { state.withLock { $0.log } }
    public var fingerprint: Data { RemoteCore.fingerprint(identity.certificate) }
    public var connections: Int { state.withLockUnchecked { $0.remotes.count } }
    public func clearLog() { state.withLock { $0.log = [] } }
    public func accept(_ identity: Identity) { _ = state.withLock { $0.paired.insert(identity.certificate) } }
    public func forgetEverybody() { state.withLock { $0.paired = [] } }
    public func stopPings() { state.withLock { $0.pings = false } }
    /// Like a real TV, it only pings a remote that it has not heard for this many seconds. For connections from now on.
    public func ping(after seconds: Double) { state.withLock { $0.pingsAfter = seconds } }
    /// New connections do not hear which app is open.
    public func hideApp() { state.withLock { $0.tellsApp = false } }
    public func dropConnections() {
        for c in state.withLockUnchecked({ s in defer { s.remotes = [] }; return s.remotes }) { c.cancel() }
    }

    /// Sends a message, or any bytes at all, to every connected remote.
    public func sendRaw(_ data: Data) {
        for c in state.withLockUnchecked({ $0.remotes }) { c.send(content: data, completion: .idempotent) }
    }

    private func send(_ fill: (inout ProtoWriter) -> Void) {
        var w = ProtoWriter()
        fill(&w)
        sendRaw(MessageFramer.frame(w.data))
    }

    public func show(app: String) {
        send { $0.message(20) { $0.message(1) { $0.int(1, 7); $0.string(12, app) } } }
    }

    /// Every field has its own number.
    public func show(field label: String, value: String = "", number: Int = 9) {
        send { $0.message(22) { $0.message(2) { $0.int(1, number); $0.string(2, value); $0.string(6, label) } } }
    }

    public func closeField() { send { $0.message(22) { _ in } } }

    public func set(volume: Int, muted: Bool = false) {
        send { $0.message(50) { $0.int(6, 100); $0.int(7, volume); $0.int(8, muted ? 1 : 0) } }
    }

    public func set(on: Bool) { send { $0.message(40) { $0.int(1, on ? 1 : 0) } } }

    // The inside

    private static func parameters(_ identity: Identity, _ queue: DispatchQueue, accept: @escaping @Sendable (Data) -> Bool) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options, sec_identity_create(identity.sec)!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_verify_block(options, { _, trust, answer in
            answer(certificate(trust).map(accept) ?? false)
        }, queue)
        let parameters = NWParameters(tls: tls)
        parameters.allowLocalEndpointReuse = true
        return parameters
    }

    private static func certificate(_ trust: sec_trust_t) -> Data? {
        (SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate])?.first
            .map { SecCertificateCopyData($0) as Data }
    }

    private static func certificate(of connection: NWConnection) -> Data? {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var found: Data?
        sec_protocol_metadata_access_peer_certificate_chain(tls.securityProtocolMetadata) { certificate in
            if found == nil { found = SecCertificateCopyData(sec_certificate_copy_ref(certificate).takeRetainedValue()) as Data }
        }
        return found
    }

    private func read(_ connection: NWConnection, _ framer: MessageFramer = MessageFramer(), _ handle: @escaping @Sendable (Data) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            var framer = framer
            framer.add(data ?? Data())
            while let message = try? framer.next() { handle(message) }
            guard !done, error == nil else {
                self?.state.withLockUnchecked { $0.remotes.removeAll { $0 === connection } }
                return connection.cancel()
            }
            self?.read(connection, framer, handle)
        }
    }

    private func servePairing(_ connection: NWConnection) {
        @Sendable func reply(status: Int = 200, _ fill: (inout ProtoWriter) -> Void = { _ in }) {
            var w = ProtoWriter()
            w.int(1, 2)
            w.int(2, status)
            fill(&w)
            connection.send(content: MessageFramer.frame(w.data), completion: .idempotent)
        }
        connection.start(queue: queue)
        read(connection) { [self] data in
            guard let m = try? ProtoReader(data) else { return connection.cancel() }
            if m.has(10) { reply { $0.message(11) { $0.string(1, "Fake TV") } } }
            else if m.has(20) { reply { $0.message(20) { $0.message(2) { $0.int(1, 3); $0.int(2, 6) } } } }
            else if m.has(30) {
                guard let client = Self.certificate(of: connection), let key = try? RSAPublicKey(certificate: client) else { return connection.cancel() }
                let own = identity.publicKey
                let nonce = Data([.random(in: 0...255), .random(in: 0...255)])
                let secret = Data(SHA256.hash(data: key.modulus + key.exponent + own.modulus + own.exponent + nonce))
                let code = ([secret[0]] + nonce).map { String(format: "%02X", $0) }.joined()
                state.withLock { $0.code = code; $0.secret = secret }
                print("Pairing code: \(code)")
                reply { $0.message(31) { _ in } }
            } else if let s = try? m.message(40) {
                write("code")
                guard s.bytes(1) == state.withLock({ $0.secret }), let client = Self.certificate(of: connection) else { return reply(status: 402) }
                state.withLock { _ = $0.paired.insert(client); $0.code = nil }
                reply { $0.message(41) { _ in } }
            }
        }
    }

    private func serveRemote(_ connection: NWConnection) {
        let pingsAfter = state.withLockUnchecked { $0.remotes.append(connection); return $0.pingsAfter }
        let heard = OSAllocatedUnfairLock(initialState: DispatchTime.now())
        connection.stateUpdateHandler = { [weak self] in
            if case .ready = $0 {
                self?.send { $0.message(1) { $0.int(1, 639); $0.message(2) { $0.string(1, "Fake TV"); $0.string(2, "Maker") } } }
                self?.ping(connection, after: pingsAfter, heard)
            }
        }
        connection.start(queue: queue)
        read(connection) { [self] data in
            heard.withLock { $0 = .now() }
            guard let m = try? ProtoReader(data) else { return write("bad data") }
            if m.has(1) { send { $0.message(2) { _ in } } }
            else if m.has(2) {
                set(volume: 30)
                set(on: true)
                if state.withLock({ $0.tellsApp }) { show(app: "com.google.android.tvlauncher") }
            } else if m.has(9) { write("pong") }
            else if let k = try? m.message(10) {
                let press = ["?", "down", "up", "short"][min(3, max(0, k.int(2)))]
                write("\(Key(rawValue: k.int(1)).map { "\($0)" } ?? "?") \(press)")
            } else if let e = try? m.message(21), let i = try? e.message(3)?.message(2) {
                write("text \(i.string(3)) \(e.int(1))/\(e.int(2)) \(i.int(1))")
            } else if let l = try? m.message(90) { write("link \(l.string(1))") }
        }
    }

    private func write(_ line: String) {
        state.withLock { $0.log.append(line) }
        print(line)
    }

    /// Measured on a Xiaomi TV: a ping every 5 seconds while the remote is quiet, and none at all while it sends keys.
    private func ping(_ connection: NWConnection, after seconds: Double, _ heard: OSAllocatedUnfairLock<DispatchTime>) {
        guard state.withLock({ $0.pings }), connection.state == .ready else { return }
        var next = heard.withLock { $0 } + seconds
        if next <= .now() {
            var w = ProtoWriter()
            w.message(8) { $0.int(1, 5) }
            connection.send(content: MessageFramer.frame(w.data), completion: .idempotent)
            next = .now() + seconds
        }
        queue.asyncAfter(deadline: next) { [weak self] in self?.ping(connection, after: seconds, heard) }
    }
}
