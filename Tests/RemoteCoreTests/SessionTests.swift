import Foundation
import Network
import Testing
import FakeTV
@testable import RemoteCore

/// Everything between the app and a TV, against the simulated one.
@MainActor @Suite(.serialized) struct SessionTests {
    let mac: Identity
    init() throws {
        let (key, certificate) = try Identity.make(name: "test")
        mac = try Identity(key: key, certificate: certificate)
    }

    private func connected(_ tv: FakeTV, find: @escaping @Sendable (String) async -> Address? = { _ in nil }) async throws -> Session {
        tv.accept(mac)
        let session = Session(identity: mac, find: find)
        session.connect(to: SavedTV(name: "t", address: tv.address, service: "t", pin: tv.fingerprint))
        try await until { session.status == .connected && !session.app.isEmpty }
        return session
    }

    @Test func pairsAndConnects() async throws {
        let tv = try FakeTV()
        let session = Session(identity: mac, find: { _ in nil })
        session.connect(to: SavedTV(name: "t", address: tv.address, service: nil, pin: tv.fingerprint))
        try await until { session.status == .failed(.refused) }

        let pairing = try await Pairing.start(with: tv.address, identity: mac, name: "Mac")
        let code = try #require(tv.code)
        let wrong = (code.first == "0" ? "1" : "0") + code.dropFirst()
        await #expect(throws: Pairing.Failure.wrongCode) { try await pairing.finish(code: wrong) }
        #expect(try await pairing.finish(code: code.lowercased()) == tv.fingerprint)

        session.connect(to: SavedTV(name: "t", address: tv.address, service: nil, pin: tv.fingerprint))
        try await until { session.status == .connected && session.app == "com.google.android.tvlauncher" }
        #expect(session.isOn)
        #expect(session.volume == Volume(level: 30, max: 100, muted: false))
    }

    @Test func sendsKeysTextAndLinks() async throws {
        let tv = try FakeTV()
        let session = try await connected(tv)
        tv.show(app: "fr.salon.tv")
        tv.show(field: "Search", value: "old")
        try await until { session.field?.label == "Search" }
        session.press(.right)
        session.hold(.down)
        session.hold(.down)
        session.release(.down)
        session.release(.down)
        session.type("été 🎬")
        session.type("")
        session.open("arte.tv")
        session.open("not a link")
        try await until { tv.log.contains("link https://arte.tv") }
        #expect(tv.log.filter { $0 != "pong" } == ["right short", "down down", "down up", "text été 🎬 7/9 6", "link https://arte.tv"])
        tv.show(app: "other")
        try await until { session.app == "other" }
        #expect(session.field == nil)
    }

    @Test func comesBackAfterALostConnection() async throws {
        let tv = try FakeTV()
        let session = try await connected(tv)
        session.hold(.up)
        tv.dropConnections()
        try await until { session.status != .connected }
        #expect(session.app.isEmpty)
        try await until { session.status == .connected }
        tv.clearLog()
        session.release(.up) // the old press is forgotten
        session.press(.ok)
        try await until { !tv.log.filter { $0 != "pong" }.isEmpty }
        #expect(tv.log.filter { $0 != "pong" } == ["ok short"])
    }

    @Test func remembersTheAppOverAShortGap() async throws {
        let tv = try FakeTV()
        let session = try await connected(tv)
        tv.show(app: "fr.salon.tv")
        try await until { session.app == "fr.salon.tv" }
        tv.hideApp()
        tv.dropConnections()
        try await until { session.status != .connected }
        #expect(session.app.isEmpty && session.likelyApp == "fr.salon.tv")
        try await until { session.status == .connected }
        #expect(session.app.isEmpty && session.likelyApp == "fr.salon.tv", "until the TV tells")
        tv.show(app: "other")
        try await until { session.app == "other" }
        #expect(session.likelyApp == "other")

        session.shortGap = .zero
        tv.dropConnections()
        try await until { session.status != .connected }
        try await until { session.status == .connected }
        #expect(session.likelyApp.isEmpty, "after a long gap it may be any app")

        tv.show(app: "other")
        try await until { session.app == "other" }
        session.disconnect()
        #expect(session.likelyApp.isEmpty, "the next TV has its own apps")
    }

    @Test func nonsenseFromTheTVEndsOnlyTheConnection() async throws {
        let tv = try FakeTV()
        let session = try await connected(tv)
        tv.sendRaw(Data(repeating: 0xff, count: 50))
        try await until { session.status != .connected }
        try await until { session.status == .connected }
    }

    @Test func anotherTVAtTheSameAddressGetsNothing() async throws {
        let stranger = try FakeTV()
        stranger.accept(mac)
        let session = Session(identity: mac, find: { _ in nil })
        session.connect(to: SavedTV(name: "t", address: stranger.address, service: nil, pin: Data(repeating: 1, count: 32)))
        try await until { session.status == .failed(.changed) }
        session.press(.ok)
        try await Task.sleep(for: .milliseconds(200))
        #expect(stranger.log.isEmpty)
    }

    @Test func findsTheTVAtItsNewAddress() async throws {
        let tv = try FakeTV()
        tv.accept(mac)
        let session = Session(identity: mac, find: { [address = tv.address] name in name == "Living room" ? address : nil })
        var moved: SavedTV?
        session.onChanged = { moved = $0 }
        session.connect(to: SavedTV(name: "t", address: Address(host: "127.0.0.1", port: 1), service: "Living room", pin: tv.fingerprint))
        try await until { session.status == .connected }
        #expect(moved?.address == tv.address)
        #expect(session.tv == moved)
    }

    @Test func disconnectingStopsEverything() async throws {
        let tv = try FakeTV()
        let session = try await connected(tv)
        session.disconnect()
        #expect(session.status == .off)
        session.press(.ok)
        try await until { tv.connections == 0 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(tv.connections == 0)
        #expect(!tv.log.contains("ok short"))
    }

    /// Messages arrive while the main thread is busy, and then the user leaves the TV.
    @Test func nothingIsReadAfterDisconnecting() async throws {
        let tv = try FakeTV()
        for count in [1, 1, 30, 30] { // The first message is handed over at once, the others wait.
            let session = try await connected(tv)
            try await Task.sleep(for: .milliseconds(50))
            for _ in 0..<count { tv.set(on: true) }
            usleep(50_000)
            session.disconnect()
            try await Task.sleep(for: .milliseconds(50))
            #expect(session.status == .off)
        }
    }

    @Test func aClosedLinkForgetsWhatHasArrived() async throws {
        let tv = try FakeTV()
        tv.accept(mac)
        for isLocal in [true, false] {
            let link = try await Link.open(tv.address, identity: mac, pin: tv.fingerprint)
            _ = try await link.next(within: 2)
            tv.set(volume: 1)
            try await Task.sleep(for: .milliseconds(200))
            if isLocal { link.close() } else { tv.dropConnections() }
            try await Task.sleep(for: .milliseconds(200))
            if isLocal {
                await #expect(throws: LinkError.closed) { try await link.next(within: 1) }
            } else {
                _ = try await link.next(within: 1) // The TV said this before it left.
            }
        }
    }

    @Test func tooManyMessagesEndTheConnection() async throws {
        let tv = try FakeTV()
        tv.accept(mac)
        let link = try await Link.open(tv.address, identity: mac, pin: tv.fingerprint)
        _ = try await link.next(within: 2)
        tv.sendRaw(Data(repeating: 0, count: 5000)) // empty messages
        try await Task.sleep(for: .milliseconds(200))
        var count = 0
        await #expect(throws: LinkError.badData) { while true { _ = try await link.next(within: 1); count += 1 } }
        #expect(count >= 1000 && count <= 1001)
    }

    /// The message of an error stays until the TV answers.
    @Test func anErrorDoesNotFlicker() async throws {
        let tv = try FakeTV()
        let session = Session(identity: mac, find: { _ in nil })
        var seen: [Session.Status] = []
        session.onStatus = { [unowned session] in seen.append(session.status) }
        let saved = SavedTV(name: "t", address: Address(host: "127.0.0.1", port: 1), service: nil, pin: tv.fingerprint)
        session.connect(to: saved)
        try await until { session.status == .failed(.unreachable) }
        try await Task.sleep(for: .seconds(1.5)) // the next try is after one second
        #expect(seen == [.connecting, .failed(.unreachable)])
        tv.accept(mac)
        session.connect(to: SavedTV(name: "t", address: tv.address, service: nil, pin: tv.fingerprint))
        try await until { session.status == .connected }
        #expect(seen.suffix(3) == [.off, .connecting, .connected])
    }

    @Test func aFieldThatWasLeftDoesNotComeBackByItself() async throws {
        let tv = try FakeTV()
        let session = try await connected(tv)
        var calls = 0
        session.onField = { calls += 1 }
        tv.show(field: "Search")
        try await until { calls == 1 }
        session.type("arte")
        session.closeField()
        #expect(calls == 2 && session.field == nil)
        tv.show(field: "Search", value: "arte")
        tv.set(volume: 50)
        try await until { session.volume?.level == 50 }
        #expect(calls == 2 && session.field == nil, "only an echo of the text")
        tv.show(field: "Search", number: 10)
        try await until { calls == 3 }
        session.closeField()
        session.press(.ok)
        tv.show(field: "Search", number: 10)
        try await until { calls == 5 }
        #expect(session.field != nil, "chosen again")
        tv.closeField()
        try await until { session.field == nil }
    }

    @Test func nobodyThere() async throws {
        await #expect(throws: LinkError.unreachable) {
            try await Link.open(Address(host: "127.0.0.1", port: 1), identity: mac, pin: nil)
        }
        await #expect(throws: LinkError.unreachable) { // an address that never answers
            try await Link.open(Address(host: "192.0.2.1"), identity: mac, pin: nil, within: 0.3)
        }
    }

    @Test func aSilentTVIsNoticed() async throws {
        let tv = try FakeTV()
        tv.accept(mac)
        tv.stopPings()
        let link = try await Link.open(tv.address, identity: mac, pin: tv.fingerprint)
        _ = try await link.next(within: 2)
        await #expect(throws: LinkError.silent) { try await link.next(within: 0.2) }
    }

    /// A TV does not ping while it gets keys. A finger that moves for a long time must not look like a TV that is gone.
    @Test func usingTheTVDoesNotEndTheConnection() async throws {
        let tv = try FakeTV()
        tv.accept(mac)
        tv.ping(after: 0.3)
        let session = Session(identity: mac, find: { _ in nil })
        session.patience = 1
        var seen: [Session.Status] = []
        session.onStatus = { [unowned session] in seen.append(session.status) }
        session.connect(to: SavedTV(name: "t", address: tv.address, service: nil, pin: tv.fingerprint))
        try await until { session.status == .connected && !session.app.isEmpty }
        tv.clearLog()
        let end = ContinuousClock.now + .seconds(3)
        var sent = 0
        while ContinuousClock.now < end {
            session.press(.nudgeRight)
            sent += 1
            try await Task.sleep(for: .milliseconds(20))
        }
        try await until { tv.log.count >= sent }
        #expect(tv.log == Array(repeating: "nudgeRight short", count: sent), "every key has arrived, and there was no ping to answer")
        try await until { tv.log.contains("pong") }
        try await Task.sleep(for: .seconds(1.5)) // Without keys the pings keep it alive.
        #expect(seen == [.connecting, .connected])
    }

    /// Keys put off the end, but when they stop, a TV that is gone is still noticed.
    @Test func aTVThatIsGoneIsNoticedAfterTheLastKey() async throws {
        let tv = try FakeTV()
        tv.accept(mac)
        tv.stopPings()
        let session = Session(identity: mac, find: { _ in nil })
        session.patience = 1
        session.connect(to: SavedTV(name: "t", address: tv.address, service: nil, pin: tv.fingerprint))
        try await until { session.status == .connected && !session.app.isEmpty }
        for _ in 0..<15 {
            session.press(.nudgeRight)
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(session.status == .connected)
        let last = ContinuousClock.now
        try await until { session.status == .failed(.silent) }
        let waited = last.duration(to: .now)
        #expect(waited > .seconds(0.7) && waited < .seconds(3), "\(waited)")
    }
}

@Test func aTVThatVanishesHasNotHungUp() {
    for code in [POSIXErrorCode.ETIMEDOUT, .EHOSTUNREACH, .EHOSTDOWN] { #expect(Link.isGone(.posix(code))) }
    for code in [POSIXErrorCode.ECONNRESET, .EPIPE, .ENOTCONN, .ECANCELED] { #expect(!Link.isGone(.posix(code))) }
}

struct TookTooLong: Error {}

@MainActor func until(_ seconds: Double = 8, _ condition: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        guard ContinuousClock.now < end else { throw TookTooLong() }
        try await Task.sleep(for: .milliseconds(10))
    }
}
