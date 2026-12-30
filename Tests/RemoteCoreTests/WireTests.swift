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
    /// Moves by (dx, dy) in [count] parts, one every 8 ms.
    private func swipe(_ s: inout Swipe, _ dx: Double, _ dy: Double, count: Int = 20, from start: Double = 100, every: Double = 0.008) -> [Swipe.Output] {
        (0..<count).flatMap { s.move(dx / Double(count), dy / Double(count), at: start + Double($0) * every) }
    }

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
        let steps = swipe(&s, 260, 60, count: 60)
        #expect(steps.count >= 4 && steps.count <= 6)
        #expect(Set(steps.map { "\($0)" }).count == 1)
    }

    @Test func aFlickDoesNotRunAway() {
        var s = Swipe()
        #expect(swipe(&s, 3000, 0, count: 20).count <= 3)
    }

    @Test func smallMovesFarApartDoNotAddUp() {
        var s = Swipe()
        #expect(swipe(&s, 100, 0, count: 10, every: 0.5) == [])
    }

    @Test func pointerHoldsTheArrowWhileTheFingerIsQuick() {
        var s = Swipe(style: .pointer)
        #expect(swipe(&s, 200, 0) == [.step(.right), .hold([.right])], "a small step at once, then quickly on")
        #expect(s.rest(at: 100.2) == [])
        #expect(s.rest(at: 100.3) == [.hold([])])
        #expect(s.rest(at: 100.4) == [])
        #expect(swipe(&s, -150, 150, from: 101).last == .hold([.left, .down]))
        s.style = .steps
        #expect(swipe(&s, 40, 0, from: 101.2).first == .hold([]), "nothing stays pressed when the app changes")
    }

    @Test func pointerMovesInSmallStepsWhenTheFingerIsSlow() {
        var s = Swipe(style: .pointer)
        let steps = swipe(&s, 60, 0, count: 60, every: 0.016)
        #expect(steps.count == 5)
        #expect(steps.allSatisfy { $0 == .step(.right) })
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
        let mac = try Identity.stored(in: FileManager.default.temporaryDirectory.appending(path: name))
        try await Pairing.start(with: address, identity: mac, name: "Mac").cancel()
    }
}
