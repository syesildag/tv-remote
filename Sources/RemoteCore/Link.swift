import Foundation
import Network
import os
import Security

public enum LinkError: Error, Equatable {
    /// Nothing answers at this address.
    case unreachable
    /// macOS does not let this app use the local network.
    case notAllowed
    /// The TV does not know this Mac (any more).
    case refused
    /// Another certificate than the one seen while pairing: a reset TV, or something pretending to be it.
    case changed
    case closed
    case silent
    case badData
}

/// Where a TV listens. Pairing uses the next port.
public struct Address: Hashable, Codable, Sendable {
    public var host: String
    public var port: UInt16
    public init(host: String, port: UInt16 = 6466) { self.host = host; self.port = port }

    /// What a user may type: `192.168.1.20`, `tv.local:6466`, `fe80::1%en0` or `[2001:db8::1]:6466`.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let long = text.wholeMatch(of: /\[(.+)\](?::(\d+))?|([^\[\]]*:[^\[\]]*:[^\[\]]*)/) { // IPv6 has colons of its own.
            guard let host = long.1 ?? long.3, IPv6Address(String(host.prefix { $0 != "%" })) != nil else { return nil }
            self.init(host, long.2)
        } else {
            guard let short = text.wholeMatch(of: /([^\s:\/\[\]]+)(?::(\d+))?/) else { return nil }
            self.init(short.1, short.2)
        }
    }

    private init?(_ host: Substring, _ port: Substring?) {
        // The last port has no next one for pairing.
        guard let port = port.map({ UInt16($0) }) ?? 6466, port > 0, port < .max else { return nil }
        self.init(host: String(host), port: port)
    }

    var pairing: Address { Address(host: host, port: port + 1) }
}

/// An encrypted connection that carries messages.
final class Link: Sendable {
    private struct State {
        var messages: [Data] = []
        var framer = MessageFramer()
        var end: LinkError?
        var reader: (id: Int, waiting: CheckedContinuation<Data, any Error>)?
        var readers = 0
        var opening: CheckedContinuation<Void, any Error>?
        var isOpen = false
        var heard = false
        /// When the last message went to the TV.
        var sent = DispatchTime(uptimeNanoseconds: 0)
        var certificate: Data?
        var changed = false
    }

    /// More messages than this are never waiting, unless the TV has gone mad.
    static let limit = 1000

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "link")
    private let state: OSAllocatedUnfairLock<State>

    /// The certificate that the TV showed.
    var certificate: Data? { state.withLock { $0.certificate } }

    /// Connects, or throws a `LinkError`. With a [pin], only the TV with that certificate is accepted.
    static func open(_ address: Address, identity: Identity, pin: Data?, within seconds: Double = 5) async throws -> Link {
        let link = Link(address, identity: identity, pin: pin)
        try await withTaskCancellationHandler {
            try await link.start(within: seconds)
        } onCancel: {
            link.close()
        }
        return link
    }

    private init(_ address: Address, identity: Identity, pin: Data?) {
        let state = OSAllocatedUnfairLock(uncheckedState: State())
        self.state = state
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        if let own = sec_identity_create(identity.sec) {
            sec_protocol_options_set_local_identity(options, own)
        }
        // A TV signs its certificate itself, so there is no authority to ask. Pairing proves that the
        // certificate belongs to the TV with the code on its screen; after that it must stay the same.
        sec_protocol_options_set_verify_block(options, { _, trust, answer in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            let shown = chain?.first.map { SecCertificateCopyData($0) as Data }
            let good = shown != nil && (pin == nil || pin == shown.map(fingerprint))
            state.withLock { $0.certificate = shown; $0.changed = !good }
            answer(good)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        // While we send, no ping tells that the TV is there (see `next`), but its network has to confirm what it gets.
        // At least this many seconds; as macOS tries again more and more slowly, it may take some more.
        tcp.connectionDropTime = 10
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.preferNoProxies = true
        connection = NWConnection(
            host: NWEndpoint.Host(address.host), port: NWEndpoint.Port(rawValue: address.port) ?? 6466, using: parameters
        )
    }

    private func start(within seconds: Double) async throws {
        connection.stateUpdateHandler = { [weak self] in self?.changed(to: $0) }
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, !state.withLock({ $0.isOpen }) else { return }
            finish(.unreachable)
        }
        try await withCheckedThrowingContinuation { opening in
            let ended = state.withLockUnchecked { s -> LinkError? in
                if s.end == nil { s.opening = opening }
                return s.end
            }
            if let ended { opening.resume(throwing: ended) } else { connection.start(queue: queue) }
        }
    }

    private func changed(to new: NWConnection.State) {
        switch new {
        case .ready:
            let opening = state.withLockUnchecked { s in
                s.isOpen = true
                defer { s.opening = nil }
                return s.opening
            }
            opening?.resume()
            receive()
        case .waiting(let error), .failed(let error):
            // Waiting means that the network may come back; the session tries again by itself.
            finish(reason(error))
        case .cancelled: finish(.closed)
        default: break
        }
    }

    private func reason(_ error: NWError) -> LinkError {
        let (isOpen, heard, changed) = state.withLock { ($0.isOpen, $0.heard, $0.changed) }
        if isOpen, Self.isGone(error) { return .silent }
        if changed { return .changed }
        if case .tls = error { return .refused }
        if connection.currentPath?.unsatisfiedReason == .localNetworkDenied { return .notAllowed }
        if !isOpen { return .unreachable }
        // A TV that does not know our certificate says so only after the connection has opened.
        return heard ? .closed : .refused
    }

    /// The TV has not hung up, it just does not confirm any more what it gets.
    static func isGone(_ error: NWError) -> Bool {
        [.posix(.ETIMEDOUT), .posix(.EHOSTUNREACH), .posix(.EHOSTDOWN)].contains(error)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do { try take(data) } catch { return finish(.badData) }
            }
            if let error { return finish(reason(error)) }
            if done { return finish(state.withLock { $0.heard } ? .closed : .refused) }
            receive()
        }
    }

    private func take(_ data: Data) throws {
        let deliver = try state.withLockUnchecked { s -> (CheckedContinuation<Data, any Error>, Data)? in
            guard s.end == nil else { return nil }
            s.framer.add(data)
            while let message = try s.framer.next() {
                s.heard = true
                s.messages.append(message)
                guard s.messages.count <= Self.limit else { throw BadData() }
            }
            guard let reader = s.reader, !s.messages.isEmpty else { return nil }
            s.reader = nil
            return (reader.waiting, s.messages.removeFirst())
        }
        if let (reader, message) = deliver { reader.resume(returning: message) }
    }

    /// The next message. Only one caller at a time.
    ///
    /// Ends the connection when nothing has come for this many seconds, and nothing was sent either: a TV only pings while it
    /// hears nothing from us. With a finger on the trackpad it may say nothing for minutes, and is still there.
    func next(within seconds: Double) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                enum Now { case message(Data), end(LinkError), wait(Int) }
                let now = state.withLockUnchecked { s -> Now in
                    if !s.messages.isEmpty { return .message(s.messages.removeFirst()) }
                    if let end = s.end { return .end(end) }
                    s.readers += 1
                    s.reader = (s.readers, waiting)
                    return .wait(s.readers)
                }
                switch now {
                case .message(let message): waiting.resume(returning: message)
                case .end(let error): waiting.resume(throwing: error)
                case .wait(let id): expect(id, within: seconds, from: .now())
                }
            }
        } onCancel: {
            close()
        }
    }

    private func expect(_ id: Int, within seconds: Double, from start: DispatchTime) {
        queue.asyncAfter(deadline: start + seconds) { [weak self] in
            guard let self, let sent = state.withLockUnchecked({ $0.reader?.id == id ? $0.sent : nil }) else { return }
            if sent > start { expect(id, within: seconds, from: sent) } else { finish(.silent) }
        }
    }

    func send(_ message: Data) {
        state.withLock { $0.sent = .now() }
        connection.send(content: MessageFramer.frame(message), completion: .contentProcessed { [weak self] error in
            if let self, let error { finish(reason(error)) }
        })
    }

    /// Nobody here wants to hear any more, not even what has arrived already.
    func close() { finish(.closed, forgetting: true) }

    private func finish(_ error: LinkError, forgetting: Bool = false) {
        let (opening, reader) = state.withLockUnchecked { s in
            if s.end == nil { s.end = error }
            if forgetting { s.messages = [] }
            defer { s.opening = nil; s.reader = nil }
            return (s.opening, s.reader?.waiting)
        }
        connection.cancel()
        opening?.resume(throwing: error)
        reader?.resume(throwing: error)
    }

    deinit { connection.cancel() }
}
