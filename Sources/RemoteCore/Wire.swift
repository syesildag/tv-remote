import Foundation

/// The small part of Google's "protocol buffers" format that the TV uses.
struct ProtoWriter {
    private(set) var data = Data()

    mutating func int(_ field: Int, _ value: Int) {
        varint(UInt64(field) << 3)
        varint(UInt64(bitPattern: Int64(value)))
    }

    mutating func bytes(_ field: Int, _ value: Data) {
        varint(UInt64(field) << 3 | 2)
        varint(UInt64(value.count))
        data.append(value)
    }

    mutating func string(_ field: Int, _ value: String) { bytes(field, Data(value.utf8)) }

    mutating func message(_ field: Int, _ fill: (inout ProtoWriter) -> Void) {
        var inner = ProtoWriter()
        fill(&inner)
        bytes(field, inner.data)
    }

    mutating func varint(_ value: UInt64) {
        var rest = value
        while rest > 0x7f {
            data.append(UInt8(rest & 0x7f) | 0x80)
            rest >>= 7
        }
        data.append(UInt8(rest))
    }
}

struct BadData: Error {}

/// A received message. The TV's data is checked at every step, because anything on the network could send it.
struct ProtoReader {
    private var numbers: [Int: UInt64] = [:]
    private var blobs: [Int: [Data]] = [:]

    init(_ data: Data) throws {
        var bytes = data[...]
        while !bytes.isEmpty {
            let key = try Self.varint(&bytes)
            guard key >> 3 > 0, key >> 3 < 1 << 29 else { throw BadData() }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0: numbers[field] = try Self.varint(&bytes)
            case 1: try Self.skip(8, &bytes)
            case 2:
                let length = try Self.varint(&bytes)
                guard length <= UInt64(bytes.count) else { throw BadData() }
                blobs[field, default: []].append(Data(bytes.prefix(Int(length))))
                bytes = bytes.dropFirst(Int(length))
            case 5: try Self.skip(4, &bytes)
            default: throw BadData()
            }
        }
    }

    func has(_ field: Int) -> Bool { numbers[field] != nil || blobs[field] != nil }
    func int(_ field: Int) -> Int { Int(Int32(truncatingIfNeeded: numbers[field] ?? 0)) }
    func bool(_ field: Int) -> Bool { (numbers[field] ?? 0) != 0 }
    func bytes(_ field: Int) -> Data? { blobs[field]?.last }
    func string(_ field: Int) -> String { bytes(field).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    func message(_ field: Int) throws -> ProtoReader? { try bytes(field).map(ProtoReader.init) }

    private static func skip(_ count: Int, _ bytes: inout Data.SubSequence) throws {
        guard bytes.count >= count else { throw BadData() }
        bytes = bytes.dropFirst(count)
    }

    private static func varint(_ bytes: inout Data.SubSequence) throws -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from: 0, to: 64, by: 7) {
            guard let byte = bytes.popFirst() else { throw BadData() }
            result |= UInt64(byte & 0x7f) << UInt64(shift)
            if byte & 0x80 == 0 { return result }
        }
        throw BadData()
    }
}

/// Cuts the stream of bytes into messages: each one comes after its length.
struct MessageFramer {
    private var buffer = Data()
    static let limit = 1 << 20

    static func frame(_ message: Data) -> Data {
        var out = ProtoWriter()
        out.varint(UInt64(message.count))
        return out.data + message
    }

    mutating func add(_ data: Data) { buffer.append(data) }

    /// The next complete message, or nil if more bytes are needed.
    mutating func next() throws -> Data? {
        var length = 0
        for (i, byte) in buffer.prefix(5).enumerated() {
            length |= Int(byte & 0x7f) << (7 * i)
            guard byte & 0x80 == 0 else { continue }
            guard length <= Self.limit else { throw BadData() }
            guard buffer.count >= i + 1 + length else { return nil }
            let message = Data(buffer.dropFirst(i + 1).prefix(length))
            buffer = Data(buffer.dropFirst(i + 1 + length))
            return message
        }
        if buffer.count >= 5 { throw BadData() }
        return nil
    }
}
