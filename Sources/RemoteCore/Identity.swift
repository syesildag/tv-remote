import CryptoKit
import Foundation
import Security

/// This Mac's own key and certificate. The TV remembers the certificate when it is paired.
public struct Identity: @unchecked Sendable { // SecIdentity never changes.
    let sec: SecIdentity
    let publicKey: RSAPublicKey
    public let certificate: Data

    struct Failure: Error { let step: String }

    /// Loads the key from [folder], or makes one the first time.
    ///
    /// It is a file that only this user can read, not a keychain item: without a paid Apple
    /// certificate the keychain would ask for permission after every update of the app.
    public static func stored(in folder: URL) throws -> Identity {
        let keyFile = folder.appending(path: "key.der")
        let certificateFile = folder.appending(path: "certificate.der")
        if let key = try? Data(contentsOf: keyFile), let certificate = try? Data(contentsOf: certificateFile),
           let identity = try? Identity(key: key, certificate: certificate) {
            return identity
        }
        let (key, certificate) = try make(name: "Salon Remote")
        let identity = try Identity(key: key, certificate: certificate)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (file, data) in [(keyFile, key), (certificateFile, certificate)] {
            try? files.removeItem(at: file)
            guard files.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw Failure(step: "save \(file.lastPathComponent)")
            }
        }
        return identity
    }

    init(key: Data, certificate: Data) throws {
        let kind: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        guard let privateKey = SecKeyCreateWithData(key as CFData, kind as CFDictionary, nil) else { throw Failure(step: "key") }
        guard let cert = SecCertificateCreateWithData(nil, certificate as CFData) else { throw Failure(step: "certificate") }
        guard let sec = SecIdentityCreate(nil, cert, privateKey) else { throw Failure(step: "identity") }
        self.sec = sec
        self.certificate = certificate
        publicKey = try RSAPublicKey(certificate: certificate)
    }

    /// A new key and a certificate signed with itself, in the DER format.
    static func make(name: String) throws -> (key: Data, certificate: Data) {
        let kind: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        guard let key = SecKeyCreateRandomKey(kind as CFDictionary, nil),
              let privateData = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let publicKey = SecKeyCopyPublicKey(key),
              let publicData = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?
        else { throw Failure(step: "new key") }

        let rsa = DER.sequence(DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]), DER.null)
        let sha256WithRSA = DER.sequence(DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b]), DER.null)
        let who = DER.sequence(DER.item(0x31, DER.sequence(DER.oid([0x55, 0x04, 0x03]), DER.item(0x0c, Data(name.utf8)))))
        var serial = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        serial[0] = serial[0] & 0x7f | 0x40 // positive, and without leading zeros
        let body = DER.sequence(
            DER.item(0xa0, DER.item(0x02, Data([2]))), // version 3
            DER.item(0x02, serial),
            sha256WithRSA,
            who,
            DER.sequence(DER.item(0x17, Data("240101000000Z".utf8)), DER.item(0x17, Data("491231235959Z".utf8))),
            who,
            DER.sequence(rsa, DER.item(0x03, Data([0]) + publicData))
        )
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, body as CFData, nil) as Data? else {
            throw Failure(step: "signature")
        }
        return (privateData, DER.sequence(body, sha256WithRSA, DER.item(0x03, Data([0]) + signature)))
    }
}

/// The two numbers of a public RSA key, without leading zeros.
struct RSAPublicKey: Equatable, Sendable {
    let modulus: Data
    let exponent: Data

    init(certificate: Data) throws {
        guard let cert = SecCertificateCreateWithData(nil, certificate as CFData),
              let key = SecCertificateCopyKey(cert),
              let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
              attributes[kSecAttrKeyType] as? String == kSecAttrKeyTypeRSA as String,
              let data = SecKeyCopyExternalRepresentation(key, nil) as Data?
        else { throw Identity.Failure(step: "public key") }
        // SEQUENCE { INTEGER modulus, INTEGER exponent }
        var rest = try DER.content(0x30, of: data[...]).content
        let first = try DER.content(0x02, of: rest)
        rest = first.rest
        modulus = Data(first.content.drop { $0 == 0 })
        exponent = Data(try DER.content(0x02, of: rest).content.drop { $0 == 0 })
    }
}

/// The little of the DER format that a certificate needs.
enum DER {
    static let null = Data([5, 0])
    static func oid(_ bytes: [UInt8]) -> Data { item(6, Data(bytes)) }
    static func sequence(_ parts: Data...) -> Data { item(0x30, parts.reduce(Data(), +)) }

    static func item(_ tag: UInt8, _ content: Data) -> Data {
        var length = Data()
        if content.count < 0x80 {
            length.append(UInt8(content.count))
        } else {
            var bytes = Data()
            var n = content.count
            while n > 0 { bytes.insert(UInt8(n & 0xff), at: 0); n >>= 8 }
            length = Data([0x80 | UInt8(bytes.count)]) + bytes
        }
        return Data([tag]) + length + content
    }

    static func content(_ tag: UInt8, of data: Data.SubSequence) throws -> (content: Data.SubSequence, rest: Data.SubSequence) {
        var bytes = data
        guard bytes.popFirst() == tag, let first = bytes.popFirst() else { throw BadData() }
        var length = Int(first)
        if first >= 0x80 {
            guard (0x81...0x84).contains(first) else { throw BadData() }
            length = 0
            for _ in 0..<Int(first & 0x7f) {
                guard let next = bytes.popFirst() else { throw BadData() }
                length = length << 8 | Int(next)
            }
        }
        guard length <= bytes.count else { throw BadData() }
        return (bytes.prefix(length), bytes.dropFirst(length))
    }
}

func fingerprint(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
