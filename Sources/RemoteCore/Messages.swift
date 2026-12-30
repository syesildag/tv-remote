import Foundation

/// Keys of an Android TV remote, with Android's own numbers.
public enum Key: Int, Sendable, CaseIterable {
    case home = 3, back = 4
    case up = 19, down = 20, left = 21, right = 22, ok = 23
    case volumeUp = 24, volumeDown = 25, power = 26
    case enter = 66, delete = 67, menu = 82
    case playPause = 85, next = 87, previous = 88, rewind = 89, forward = 90
    case mute = 164, settings = 176
    /// F1 to F8. Salon takes them for small and wide movements of a pointer; no TV remote has them.
    case nudgeUp = 131, nudgeDown, nudgeLeft, nudgeRight, wideUp, wideDown, wideLeft, wideRight
}

public enum Press: Int, Sendable { case down = 1, up = 2, short = 3 }

public struct Volume: Equatable, Sendable {
    public var level = 0
    public var max = 0
    public var muted = false
    public var fraction: Double { max > 0 ? min(1, Double(level) / Double(max)) : 0 }
}

/// A text field that is open on the TV.
public struct TextField: Equatable, Sendable {
    public var label = ""
    public var value = ""
    var counter = 0

    init(_ m: ProtoReader) {
        counter = m.int(1)
        value = m.string(2)
        label = m.string(6)
    }
}

/// What the TV tells us.
enum Incoming: Equatable {
    case configure(features: Int, model: String, maker: String)
    case setActive
    case ping(Int)
    case app(package: String, counter: Int, field: TextField?)
    case keyboard(TextField?)
    case edit(counter: Int, field: Int)
    case started(Bool)
    case volume(Volume)
    case other

    init(_ data: Data) throws {
        let m = try ProtoReader(data)
        if let c = try m.message(1) {
            let device = try c.message(2)
            self = .configure(features: c.int(1), model: device?.string(1) ?? "", maker: device?.string(2) ?? "")
        } else if m.has(2) {
            self = .setActive
        } else if let p = try m.message(8) {
            self = .ping(p.int(1))
        } else if let i = try m.message(20) {
            let app = try i.message(1)
            self = .app(package: app?.string(12) ?? "", counter: app?.int(1) ?? 0, field: try i.message(2).map(TextField.init))
        } else if let e = try m.message(21) {
            self = .edit(counter: e.int(1), field: e.int(2))
        } else if let s = try m.message(22) {
            self = .keyboard(try s.message(2).map(TextField.init))
        } else if let s = try m.message(40) {
            self = .started(s.bool(1))
        } else if let v = try m.message(50) {
            self = .volume(Volume(level: v.int(7), max: v.int(6), muted: v.bool(8)))
        } else {
            self = .other
        }
    }
}

/// What we tell the TV.
enum Outgoing {
    /// Ping 1, keys 2, text 4, power 32, volume 64, links 512.
    static let features = 1 | 2 | 4 | 32 | 64 | 512

    private static func make(_ fill: (inout ProtoWriter) -> Void) -> Data {
        var w = ProtoWriter()
        fill(&w)
        return w.data
    }

    static func configure(features: Int) -> Data {
        make { $0.message(1) { c in
            c.int(1, features)
            c.message(2) { d in
                d.int(3, 1)
                d.string(4, "1")
                d.string(5, "atvremote")
                d.string(6, "1.0.0")
            }
        } }
    }

    static func active(features: Int) -> Data { make { $0.message(2) { $0.int(1, features) } } }
    static func pong(_ value: Int) -> Data { make { $0.message(9) { $0.int(1, value) } } }

    static func key(_ key: Key, _ press: Press) -> Data {
        make { $0.message(10) { $0.int(1, key.rawValue); $0.int(2, press.rawValue) } }
    }

    /// Inserts text at the cursor. Android counts text in UTF-16 units.
    static func text(_ text: String, counter: Int, field: Int) -> Data {
        make { $0.message(21) { e in
            e.int(1, counter)
            e.int(2, field)
            e.message(3) { i in
                i.int(1, 1)
                i.message(2) { t in
                    t.int(1, text.utf16.count)
                    t.int(2, text.utf16.count)
                    t.string(3, text)
                }
            }
        } }
    }

    static func link(_ link: String) -> Data { make { $0.message(90) { $0.string(1, link) } } }
}
