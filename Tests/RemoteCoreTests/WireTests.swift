import Foundation
import Testing
import FakeTV
@testable import RemoteCore

@Suite struct WireTests {
    @Test func writesLikeGooglesOwnLibrary() {
        // Made with Google's protobuf library for Python.
        #expect(Outgoing.key(.right, .short).hex == "520408161003")
        #expect(Outgoing.text("été", counter: 7, field: 9).hex == "aa0115080710091a0f0801120b080310031a05c3a974c3a9")
        #expect(Outgoing.link("https://arte.tv").hex == "d205110a0f68747470733a2f2f617274652e7476")
        #expect(Outgoing.pong(5).hex == "4a020805")
    }

    @Test func framesCanArriveInAnyPieces() throws {
        let messages = [Data([1, 2, 3]), Data(), Data(repeating: 7, count: 300)]
        let stream = messages.reduce(Data()) { $0 + MessageFramer.frame($1) }
        for size in [1, 2, 7, 1000] {
            var framer = MessageFramer()
            var found: [Data] = []
            for start in stride(from: 0, to: stream.count, by: size) {
                framer.add(stream[start..<min(start + size, stream.count)])
                while let message = try framer.next() { found.append(message) }
            }
            #expect(found == messages)
        }
    }

    @Test func refusesNonsense() {
        for bad in ["0a05", "0a", "ffffffffffffffffffffff", "0b", "00", "0f"] {
            #expect(throws: BadData.self) { try ProtoReader(Data(hex: bad)) }
        }
        #expect(throws: BadData.self) { var f = MessageFramer(); f.add(Data(hex: "ffffffff0f")); _ = try f.next() }
        #expect(throws: BadData.self) { var f = MessageFramer(); f.add(Data(hex: "ffffffffffff")); _ = try f.next() }
        // Random bytes may be refused, but must never crash.
        var random = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            _ = try? Incoming(Data((0..<Int.random(in: 0...40)).map { _ in UInt8.random(in: 0...255, using: &random) }))
        }
    }

    @Test func negativeAndLargeNumbers() throws {
        var w = ProtoWriter()
        w.int(1, -1)
        w.int(2, Int(Int32.max))
        let m = try ProtoReader(w.data)
        #expect(m.int(1) == -1)
        #expect(m.int(2) == Int(Int32.max))
    }

    @Test func linksForTheTV() {
        #expect(TVLink.make(" arte.tv ") == "https://arte.tv")
        #expect(TVLink.make("https://youtu.be/x?a=1") == "https://youtu.be/x?a=1")
        #expect(TVLink.make("www.france.tv/films") == "https://www.france.tv/films")
        #expect(TVLink.make("app:fr.salon.tv") == "market://launch?id=fr.salon.tv")
        #expect(TVLink.make("org.videolan.vlc") == "market://launch?id=org.videolan.vlc")
        for page in ["fr.wikipedia.org", "tv.apple.com", "app.primevideo.com", "tv.orange.fr", "fr.salon.tv", "com.google.android/x", "net.fr"] {
            #expect(TVLink.make(page) == "https://\(page)")
        }
        #expect(TVLink.make("com.google.android.youtube.tv") == "market://launch?id=com.google.android.youtube.tv")
        #expect(TVLink.make("market://launch?id=a.b") == "market://launch?id=a.b")
        for text in ["", "hello", "hello world", "e.g. this", "1.5", "app:", "app:youtube", "app:fr.salon.tv/x"] { #expect(TVLink.make(text) == nil) }
    }
}

@Suite struct AddressTests {
    @Test func understandsWhatAUserTypes() {
        for (text, host, port) in [
            (" 192.168.1.20 ", "192.168.1.20", 6466), ("tv.local:7466", "tv.local", 7466), ("fe80::1%en0", "fe80::1%en0", 6466),
            ("::1", "::1", 6466), ("[2001:db8::1]:7466", "2001:db8::1", 7466), ("[2001:db8::1]", "2001:db8::1", 6466),
        ] as [(String, String, UInt16)] { #expect(Address(text) == Address(host: host, port: port)) }
        for text in ["", ":", "a:b", "a:", "a:0", "a:99999", "a:65535", "1:2:3", "my tv", "http://192.168.1.20", "[1.2.3.4]:5", "[::1", "[::1]:x"] {
            #expect(Address(text) == nil, "\(text)")
        }
    }
}

@Suite struct IdentityTests {
    @Test func staysTheSameAndIsPrivate() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try Identity.stored(in: folder)
        #expect(try Identity.stored(in: folder).certificate == first.certificate)
        #expect(first.publicKey.modulus.count == 256)
        #expect(first.publicKey.exponent == Data([1, 0, 1]))
        for file in ["key.der", "certificate.der"] {
            let rights = try FileManager.default.attributesOfItem(atPath: folder.appending(path: file).path)[.posixPermissions] as? Int
            #expect(rights == 0o600)
        }
        // A damaged file is replaced instead of blocking the app for ever.
        try Data("rubbish".utf8).write(to: folder.appending(path: "key.der"))
        #expect(try Identity.stored(in: folder).certificate != first.certificate)
    }

    @Test func codeIsCheckedBeforeItIsSent() throws {
        let client = try RSAPublicKey(certificate: Identity.make(name: "a").certificate)
        let server = try RSAPublicKey(certificate: Identity.make(name: "b").certificate)
        let good = (0...255).map { String(format: "%02xBEEF", $0) }.filter { Pairing.secret(code: $0, client: client, server: server) != nil }
        #expect(good.count == 1)
        let code = try #require(good.first)
        #expect(Pairing.secret(code: " " + code.uppercased() + " ", client: client, server: server) != nil)
        #expect(Pairing.secret(code: code, client: server, server: client) == nil)
        for bad in ["", "12345", "1234567", "GGGGGG", "+12345", "é12345"] {
            #expect(Pairing.secret(code: bad, client: client, server: server) == nil)
        }
    }
}

@Suite struct SwipeTests {
    /// Moves by (dx, dy) in [count] parts, one every 8 ms, and then lets the rest of the way be made.
    private func swipe(_ s: inout Swipe, _ dx: Double, _ dy: Double, count: Int = 20, from start: Double = 100, every: Double = 0.008) -> [Swipe.Output] {
        var outputs: [Swipe.Output] = [], now = start
        for _ in 0..<count { outputs += s.move(dx / Double(count), dy / Double(count), at: now); now += every }
        while s.isBusy, now < start + 60 { outputs += s.tick(at: now); now += Swipe.pause }
        clock.rest = now - start - Double(count) * every
        return outputs
    }
    /// How long the TV went on after the finger.
    private final class Clock { var rest = 0.0 }
    /// Every test has its own, because they run at the same time.
    private let clock = Clock()
    private var rest: Double { clock.rest }

    @Test func aShortSwipeIsOneStep() {
        for (dx, dy, direction) in [(40.0, 5.0, Direction.right), (-40, 5, .left), (5, 40, .down), (-5, -40, .up)] {
            var s = Swipe()
            #expect(swipe(&s, dx, dy) == [.step(direction)])
        }
        var s = Swipe()
        #expect(swipe(&s, 15, 10) == [])
    }

    @Test func aLongSwipeIsSeveralStepsInOneDirection() {
        var s = Swipe()
        let steps = swipe(&s, 260, 90, count: 60)
        #expect(steps.count >= 5 && steps.count <= 7)
        #expect(steps.allSatisfy { $0 == .step(.right) }, "a crooked swipe stays straight")
        #expect(swipe(&s, 0, 100, from: 100.6).first == .step(.down), "but a corner is a corner")
    }

    @Test func aFlickDoesNotRunAway() {
        var s = Swipe()
        #expect(swipe(&s, 3000, 0, count: 20).count <= 6)
        #expect(rest < 0.15)
    }

    @Test func smallMovesFarApartDoNotAddUp() {
        var s = Swipe()
        #expect(swipe(&s, 100, 0, count: 10, every: 0.5) == [])
    }

    private func distance(_ outputs: [Swipe.Output], _ on: Direction, _ back: Direction) -> Double {
        outputs.reduce(0) { $0 + ($1 == .step(on) ? Swipe.press : $1 == .step(back) ? -Swipe.press : 0) }
    }

    @Test func thePointerGoesExactlyAsFarAsTheFinger() {
        for (dx, dy) in [(200.0, 100.0), (-300, 40), (30, -200), (-9, -9), (62, 0)] {
            for every in [0.004, 0.008, 0.016] { // a quick, a normal and a slow finger
                var s = Swipe(style: .pointer)
                let outputs = swipe(&s, dx, dy, count: 40, every: every)
                #expect(abs(distance(outputs, .right, .left) - dx) <= Swipe.press * 0.71)
                #expect(abs(distance(outputs, .down, .up) - dy) <= Swipe.press * 0.71)
                #expect(rest < 0.2)
            }
        }
    }

    @Test func thePointerFollowsAtOnceAndStraight() {
        var s = Swipe(style: .pointer)
        #expect(s.move(6, 0, at: 100) == [.step(.right)], "without waiting")
        s = Swipe(style: .pointer)
        var x = 0.0, y = 0.0
        for output in swipe(&s, 200, 200) {
            x += distance([output], .right, .left)
            y += distance([output], .down, .up)
            #expect(abs(x - y) <= 14)
        }
    }

    @Test func salonGetsTheExactWay() {
        for (dx, dy) in [(200.0, 100.0), (-300, 41), (30, -200), (-9, -9), (3, 0), (0, 900)] {
            for every in [0.004, 0.008, 0.016] {
                var s = Swipe(style: .nudges)
                var x = 0.0, y = 0.0
                for output in swipe(&s, dx, dy, count: 60, every: every) {
                    guard case .nudge(let direction, let wide) = output else { Issue.record("only nudges"); continue }
                    let way = wide ? Swipe.wide : Swipe.small
                    switch direction { case .up: y -= way; case .down: y += way; case .left: x -= way; case .right: x += way }
                }
                #expect(abs(x - dx) <= 1.5 && abs(y - dy) <= 1.5, "\(dx),\(dy) became \(x),\(y)")
                #expect(rest < 0.12, "\(dx),\(dy) every \(every): \(rest)")
            }
        }
    }

    @Test func turningBackCountsAtOnce() {
        var s = Swipe(style: .pointer)
        for i in 0..<10 { _ = s.move(60, 0, at: 100 + Double(i) * 0.008) }
        #expect(s.move(-8, 0, at: 100.1) == [.step(.left)])
    }

    @Test func pushingAtTheEdgeScrolls() {
        var s = Swipe(style: .pointer)
        let outputs = swipe(&s, 0, 700, count: 200)
        let holds = outputs.filter { if case .hold = $0 { true } else { false } }
        #expect(holds == [.hold([.down]), .hold([])], "held once, and let go when the finger rests")
        #expect(outputs.last == .hold([]))
        #expect(swipe(&s, 0, -50, from: 103).allSatisfy { $0 == .step(.up) })
    }

    @Test func nothingStaysPressedWhenTheAppChanges() {
        var s = Swipe(style: .pointer)
        for i in 0..<100 { _ = s.move(0, 10, at: 100 + Double(i) * 0.016) }
        #expect(s.isBusy)
        s.style = .steps
        #expect(s.isBusy)
        #expect(s.tick(at: 101.601) == [.hold([])])
        #expect(!s.isBusy)
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    init(hex: String) {
        self.init(stride(from: 0, to: hex.count, by: 2).map { i in
            UInt8(hex.dropFirst(i).prefix(2), radix: 16)!
        })
    }
}

@Suite struct DiscoveryTests {
    @Test func findsAnAnnouncedTV() async throws {
        let name = "Test TV \(UUID().uuidString.prefix(6))"
        let tv = try FakeTV(name: name)
        let address = try #require(await Discovery.find(name))
        #expect(address.port == tv.port && (address.host.contains(":") || !address.host.contains("%")))
    }
}
