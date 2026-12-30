import CryptoKit
import Foundation

/// Introduces this Mac to a TV. The TV shows a code, and the user types it here.
public actor Pairing {
    public enum Failure: Error, Equatable { case wrongCode, refused }

    private let link: Link
    private let identity: Identity

    /// After this returns, the TV shows its code.
    public static func start(with address: Address, identity: Identity, name: String) async throws -> Pairing {
        let link = try await Link.open(address.pairing, identity: identity, pin: nil)
        let pairing = Pairing(link: link, identity: identity)
        do { try await pairing.begin(name: name) } catch { link.close(); throw error }
        return pairing
    }

    private init(link: Link, identity: Identity) {
        self.link = link
        self.identity = identity
    }

    private func begin(name: String) async throws {
        send { $0.message(10) { $0.string(1, "atvremote"); $0.string(2, name) } }
        try await wait(for: 11)
        // "I will type a code of six hexadecimal characters."
        send { $0.message(20) { $0.message(1) { $0.int(1, 3); $0.int(2, 6) }; $0.int(3, 1) } }
        try await wait(for: 20)
        send { $0.message(30) { $0.message(1) { $0.int(1, 3); $0.int(2, 6) }; $0.int(2, 1) } }
        try await wait(for: 31)
    }

    /// Returns the fingerprint of the TV's certificate, to recognise it later.
    /// After `wrongCode` the same code on the screen can be tried again.
    public func finish(code: String) async throws -> Data {
        guard let shown = link.certificate else { throw LinkError.closed }
        guard let secret = Self.secret(code: code, client: identity.publicKey, server: try RSAPublicKey(certificate: shown)) else {
            throw Failure.wrongCode
        }
        send { $0.message(40) { $0.bytes(1, secret) } }
        try await wait(for: 41)
        link.close()
        return fingerprint(shown)
    }

    public nonisolated func cancel() { link.close() }

    /// Both sides mix the code with both certificates. The first two characters of the code are a
    /// check of the result, so a typing error, or somebody in between, is noticed right here.
    static func secret(code: String, client: RSAPublicKey, server: RSAPublicKey) -> Data? {
        let digits = code.uppercased().filter { !$0.isWhitespace }
        guard digits.count == 6, let value = UInt32(digits, radix: 16), !digits.hasPrefix("+") else { return nil }
        let nonce = Data([UInt8(value >> 8 & 0xff), UInt8(value & 0xff)])
        let hash = Data(SHA256.hash(data: client.modulus + client.exponent + server.modulus + server.exponent + nonce))
        return hash.first == UInt8(value >> 16) ? hash : nil
    }

    private func send(_ fill: (inout ProtoWriter) -> Void) {
        var w = ProtoWriter()
        w.int(1, 2) // version of the protocol
        w.int(2, 200) // all is well
        fill(&w)
        link.send(w.data)
    }

    private func wait(for field: Int) async throws {
        let answer: ProtoReader
        do { answer = try ProtoReader(try await link.next(within: 10)) } catch is BadData { throw LinkError.badData }
        guard answer.int(2) == 200, answer.has(field) else { throw Failure.refused }
    }
}
