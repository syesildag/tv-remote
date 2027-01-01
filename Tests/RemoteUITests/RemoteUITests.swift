import AppKit
import FakeTV
import Foundation
import Testing
@testable import RemoteCore
@testable import RemoteUI

@MainActor private func until(_ seconds: Double = 5, _ done: () -> Bool, _ place: SourceLocation = #_sourceLocation) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while !done() {
        guard ContinuousClock.now < end else { Issue.record("waited too long", sourceLocation: place); return }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// The app does not have the keyboard while the tests run.
final class TestPanel: Panel {
    var pretendsToBeKey = false
    override var isKeyWindow: Bool { pretendsToBeKey || super.isKeyWindow }
}

/// The panel with real events, but never on the screen, connected to a simulated TV.
@MainActor @Suite(.serialized) final class PanelTests {
    let name = "salon-test-\(UUID())"
    let folder: URL
    let settings: UserDefaults
    let tv: FakeTV
    let model: Model
    let panel: TestPanel
    /// What would have happened to the real pointer.
    var pointer: [String] = []

    init() async throws {
        _ = NSApplication.shared
        folder = FileManager.default.temporaryDirectory.appending(path: name)
        settings = UserDefaults(suiteName: name)!
        tv = try FakeTV()
        tv.accept(try Identity.stored(in: folder))
        let saved = SavedTV(name: "Test", address: tv.address, service: nil, pin: tv.fingerprint)
        settings.set(try JSONEncoder().encode([saved]), forKey: "tvs")
        model = try Model(folder: folder, settings: settings)
        panel = TestPanel(model)
        model.pointer = Pointer(take: { [weak self] _ in self?.pointer.append("take") }, giveBack: { [weak self] in self?.pointer.append("give back") })
        let model = model
        try await until { model.session.status == .connected && !model.session.app.isEmpty }
        tv.clearLog()
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }

    private var log: [String] { tv.log.filter { $0 != "pong" } }

    private func key(_ type: NSEvent.EventType, _ code: UInt16, _ text: String = "", _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) {
        let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: isRepeat, keyCode: code
        )!
        if flags.contains(.command), type == .keyDown, panel.performKeyEquivalent(with: event) { return }
        panel.sendEvent(event)
    }

    private func tap(_ code: UInt16, _ text: String = "", _ flags: NSEvent.ModifierFlags = []) {
        key(.keyDown, code, text, flags)
        key(.keyUp, code, text, flags)
    }

    @Test func keysOfTheMacReachTheTV() async throws {
        for code: UInt16 in [123, 124, 125, 126, 36, 53, 51, 49] { tap(code) }
        for (code, text) in [(4, "h"), (31, "O"), (46, "m"), (24, "+"), (27, "-"), (38, "j"), (37, "l"), (1, "s")] as [(UInt16, String)] { tap(code, text) }
        tap(35, "p", .command)
        try await until { self.log.count >= 17 }
        #expect(log == ["left", "right", "down", "up", "ok", "back", "back", "playPause", "home", "menu", "mute", "volumeUp", "volumeDown",
                        "rewind", "forward", "settings", "power"].map { "\($0) short" })
    }

    @Test func otherKeysAreLeftAlone() {
        #expect(Keyboard.command(code: 7, characters: "x", modifiers: []) == nil)
        #expect(Keyboard.command(code: 4, characters: "h", modifiers: .command) == nil)
        #expect(Keyboard.command(code: 123, characters: "", modifiers: .control) == nil)
        #expect(Keyboard.command(code: 123, characters: "", modifiers: [.numericPad, .function]) == .key(.left))
    }

    @Test func heldKeysAreHeldOnTheTV() async throws {
        key(.keyDown, 124)
        key(.keyDown, 124, isRepeat: true)
        key(.keyDown, 36)
        try await until { self.log.count >= 3 }
        #expect(Set(log) == ["right short", "right down", "ok down"], "OK is only long, never short and long")
        key(.keyUp, 124)
        key(.keyUp, 36)
        try await until { self.log.count >= 5 }
        #expect(log.suffix(2) == ["right up", "ok up"])
    }

    @Test func losingTheKeyboardLetsGo() async throws {
        key(.keyDown, 125)
        try await until { self.log.contains("down down") }
        key(.keyDown, 36)
        panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        try await until { self.log.contains("down up") }
        try await Task.sleep(for: .milliseconds(450))
        #expect(log == ["down short", "down down", "down up"], "OK was undecided and must not arrive later")
        key(.keyUp, 125)
        tap(126)
        try await until { self.log.contains("up short") }
    }

    /// The TV shows a text field, and the box in the panel has the keyboard.
    private func openField(_ label: String = "Search", number: Int = 9) async throws {
        tv.show(field: label, number: number)
        try await until { self.panel.firstResponder is NSText }
    }

    private func command(_ isDown: Bool) -> NSEvent {
        NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: isDown ? .command : [], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55
        )!
    }

    @Test func anotherModifierDoesNotKeepAKeyDown() async throws {
        key(.keyDown, 124)
        key(.keyDown, 27, "-")
        try await until { self.log.count == 4 }
        key(.keyUp, 124, "", .option)
        key(.keyUp, 27, "_", .shift)
        try await until { self.log.count == 6 }
        #expect(log.suffix(2) == ["right up", "volumeDown up"])
    }

    /// macOS says nothing when a key is let go while Command is down.
    @Test func commandLetsGo() async throws {
        key(.keyDown, 124)
        try await until { self.log.count == 2 }
        key(.keyDown, 36)
        panel.sendEvent(command(true))
        try await until { self.log.contains("right up") }
        key(.keyDown, 124, "", .command, isRepeat: true)
        panel.sendEvent(command(false))
        key(.keyDown, 124, isRepeat: true)
        tap(126)
        try await until { self.log.contains("up short") }
        #expect(log == ["right short", "right down", "right up", "up short"])
    }

    @Test func keysHeldWhileAFieldOpensAreLetGo() async throws {
        key(.keyDown, 36, "\r")
        key(.keyDown, 125)
        try await until { self.log.count == 3 }
        try await openField()
        try await until { self.log.count == 5 } // before the keys go up
        for _ in 0..<4 {
            key(.keyDown, 36, "\r", isRepeat: true)
            key(.keyDown, 125, isRepeat: true)
        }
        key(.keyUp, 36, "\r")
        key(.keyUp, 125)
        tap(0, "a")
        try await until { self.model.text == "a" && self.log.count >= 5 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(Set(log) == ["down short", "down down", "down up", "ok down", "ok up"] && log.count == 5)
    }

    @Test func keysHeldWhileTypingEndsAreLetGo() async throws {
        try await openField()
        key(.keyDown, 51, "\u{7f}")
        try await until { self.log.count == 2 }
        tv.closeField()
        try await until { !self.model.isTyping && self.log.count == 3 }
        key(.keyDown, 51, "\u{7f}", isRepeat: true)
        key(.keyUp, 51, "\u{7f}")
        try await Task.sleep(for: .milliseconds(100))
        #expect(log == ["delete short", "delete down", "delete up"])
    }

    @Test func deleteInTheEmptyBoxIsLetGoAfterALetter() async throws {
        try await openField()
        key(.keyDown, 51, "\u{7f}")
        key(.keyDown, 0, "a")
        key(.keyDown, 51, "\u{7f}", isRepeat: true)
        key(.keyUp, 51, "\u{7f}")
        key(.keyUp, 0, "a")
        try await Task.sleep(for: .milliseconds(450))
        #expect(model.text == "a" && log == ["delete short"], "never held")
        tap(51, "\u{7f}")
        #expect(model.text.isEmpty)
        key(.keyDown, 51, "\u{7f}")
        try await until { self.log.count == 3 }
        key(.keyDown, 0, "a")
        key(.keyUp, 51, "\u{7f}")
        try await until { self.log.count == 4 }
        #expect(log.suffix(2) == ["delete down", "delete up"])
    }

    @Test func heldKeysDoNotWriteOrSendTwice() async throws {
        key(.keyDown, 17, "t")
        try await until { self.panel.firstResponder is NSText }
        for _ in 0..<3 { key(.keyDown, 17, "t", isRepeat: true) }
        key(.keyUp, 17, "t")
        #expect(model.text.isEmpty)
        tap(0, "a")
        try await until { self.model.text == "a" }
        key(.keyDown, 36, "\r")
        for _ in 0..<3 { key(.keyDown, 36, "\r", isRepeat: true) }
        key(.keyUp, 36, "\r")
        try await until { !self.log.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(log == ["text a 7/0 1"])
    }

    @Test func thePowerKeyWorksWhileTyping() async throws {
        try await openField()
        tap(35, "p", .command)
        try await until { !self.log.isEmpty }
        #expect(log == ["power short"] && model.isTyping && model.text.isEmpty)
    }

    @Test func aSecondFieldTakesTheKeyboardAgain() async throws {
        try await openField()
        tap(53)
        #expect(!model.isTyping && model.session.field == nil && !(panel.firstResponder is NSText))
        model.paste("https://arte.tv")
        try await until { self.log == ["link https://arte.tv"] }
        try await openField("Password", number: 10)
        #expect(model.isTyping)
        key(.keyDown, 36, "\r") // An empty box: Return is for the TV, and the field is done.
        try await until { self.log.last == "enter short" }
        #expect(model.session.field == nil && !model.isTyping)
        model.paste("arte.tv")
        try await until { self.log.last == "link https://arte.tv" }
    }

    private func pad() async throws -> PadView {
        func find(_ view: NSView) -> PadView? { view as? PadView ?? view.subviews.lazy.compactMap(find).first }
        var found: PadView?
        try await until { found = self.panel.contentView.flatMap(find); return found?.window != nil }
        return try #require(found)
    }

    @Test func theTrackpadIsTakenAndGivenBack() async throws {
        panel.pretendsToBeKey = true
        let pad = try await pad()
        for end in [
            { self.tap(35, "p") }, { _ = pad.take(self.command(true)) }, { self.model.showsArrows = true }, { self.model.screen = .help },
            { self.panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification)) }, { self.panel.close() },
            { self.model.addTV() }, { self.model.session.reconnect() },
        ] {
            model.screen = .remote
            model.showsArrows = false
            try await until { self.model.session.status == .connected }
            _ = try await self.pad()
            pointer = []
            tap(35, "p")
            #expect(model.hasTrackpad && pointer == ["take"])
            end()
            #expect(!model.hasTrackpad && pointer == ["take", "give back"])
        }
        try await until { self.model.session.status == .connected }
        tap(35, "p")
        tv.stop()
        try await until { self.model.session.status != .connected }
        #expect(!model.hasTrackpad && pointer == ["take", "give back", "take", "give back"])
    }

    /// Takes the trackpad and loses the connection.
    private func loseTheTrackpad() async throws {
        try await until { self.model.session.status == .connected }
        _ = try await pad()
        pointer = []
        tap(35, "p")
        #expect(model.hasTrackpad)
        tv.dropConnections()
        try await until { self.model.session.status != .connected }
        #expect(!model.hasTrackpad && pointer == ["take", "give back"], "the Mac has its pointer in the meantime")
    }

    @Test func theTrackpadComesBackAfterAShortGap() async throws {
        panel.pretendsToBeKey = true
        for _ in 0..<2 {
            try await loseTheTrackpad()
            try await until { self.model.hasTrackpad && self.pointer.count == 3 } // The new touchpad has to be in the window first.
            #expect(pointer == ["take", "give back", "take"])
            tap(35, "p")
            #expect(!model.hasTrackpad)
        }
    }

    @Test func theTrackpadDoesNotComeBackAgainstTheUser() async throws {
        panel.pretendsToBeKey = true
        for stop in [
            { self.panel.sendEvent(self.command(true)) }, { self.model.showsArrows = true }, { self.model.screen = .help },
            { self.panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification)) }, { self.model.session.reconnect() },
        ] {
            try await loseTheTrackpad()
            stop()
            model.showsArrows = false
            model.screen = .remote
            try await until { self.model.session.status == .connected }
            _ = try await pad()
            try await Task.sleep(for: .milliseconds(50))
            #expect(!model.hasTrackpad && pointer == ["take", "give back"])
        }
    }

    @Test func theTrackpadDoesNotComeBackAfterALongGap() async throws {
        panel.pretendsToBeKey = true
        model.session.shortGap = .zero
        try await loseTheTrackpad()
        try await until { self.model.session.status == .connected }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.hasTrackpad && pointer == ["take", "give back"])
    }

    @Test func salonIsNotForgottenInAShortGap() async throws {
        panel.pretendsToBeKey = true
        tv.show(app: "fr.salon.tv")
        try await until { self.model.session.app == "fr.salon.tv" }
        tv.hideApp()
        try await loseTheTrackpad()
        try await until { self.model.session.status == .connected }
        tv.clearLog()
        model.gestures.move(40, 0)
        try await until { !self.log.isEmpty }
        #expect(log.allSatisfy { $0.hasPrefix("nudge") || $0.hasPrefix("wide") }, "\(log)")
    }

    @Test func theTrackpadIsTakenFromTheArrows() async throws {
        panel.pretendsToBeKey = true
        model.showsArrows = true
        try await Task.sleep(for: .milliseconds(200))
        model.useTrackpad(true)
        #expect(!model.hasTrackpad, "there is no touchpad")
        tap(35, "p")
        #expect(!model.showsArrows && model.hasTrackpad)
        try await until { self.pointer == ["take"] }
    }

    @Test func theTrackpadIsOnlyTakenWhenItIsOfUse() async throws {
        _ = try await pad()
        tap(35, "p")
        #expect(!model.hasTrackpad, "the panel does not have the keyboard")
        panel.pretendsToBeKey = true
        model.showsArrows = true
        tv.stop()
        try await until { self.model.session.status != .connected }
        tap(35, "p")
        #expect(!model.hasTrackpad && model.showsArrows)
        model.showsArrows = false
        model.useTrackpad(true)
        #expect(!model.hasTrackpad && pointer.isEmpty)
    }

    @Test func aClickThatIsNotOverIsForgotten() async throws {
        panel.pretendsToBeKey = true
        let pad = try await pad()
        func click(_ type: NSEvent.EventType) -> NSEvent {
            let middle = pad.convert(NSPoint(x: pad.bounds.midX, y: pad.bounds.midY), to: nil)
            return NSEvent.mouseEvent(with: type, location: middle, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        pad.mouseDown(with: click(.leftMouseDown))
        pad.mouseUp(with: click(.leftMouseUp))
        #expect(model.hasTrackpad)
        _ = pad.take(mouse(.leftMouseDown))
        model.useTrackpad(false)
        pad.mouseUp(with: click(.leftMouseUp))
        #expect(!model.hasTrackpad, "the end of the same click does not take it again")
        model.useTrackpad(true)
        _ = pad.take(mouse(.rightMouseDown))
        try await until { self.log == ["back down"] }
        model.useTrackpad(false)
        try await until { self.log.count == 2 }
        #expect(log == ["back down", "back up"])
    }

    @Test func theFirstClickWorksEverywhere() async throws {
        _ = try await pad()
        let content = try #require(panel.contentView)
        for y in stride(from: 10.0, to: content.bounds.height, by: 10) {
            for x in [30.0, 100, 250, 280] {
                #expect(content.hitTest(NSPoint(x: x, y: y))?.acceptsFirstMouse(for: nil) == true, "\(x) \(y)")
            }
        }
    }

    @Test func thePanelFollowsItsContent() async throws {
        _ = try await pad()
        try await until { self.panel.frame.width == 300 && self.panel.frame.height > 500 }
        let (top, height) = (panel.frame.maxY, panel.frame.height)
        model.shortcuts = []
        try await until { self.panel.frame.height < height - 50 }
        #expect(panel.frame.maxY == top)
    }

    @Test func connectsAgainAfterSleep() async throws {
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(model.session.status == .connecting)
        try await until { self.model.session.status == .connected }
    }

    private func scroll(_ dx: Int32, _ dy: Int32, phase: Int64 = 2, momentum: Int64 = 0, natural: Bool = true) -> NSEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.setIntegerValueField(CGEventField(rawValue: 137)!, value: natural ? 1 : 0) // "inverted from device"
        return NSEvent(cgEvent: event)!
    }

    @Test func twoFingersMoveAndMomentumDoesNot() async throws {
        let pad = PadView(model)
        let sample = scroll(30, 0)
        try #require(sample.phase == .changed && sample.isDirectionInvertedFromDevice)
        pad.scrollWheel(with: scroll(32, 2))
        pad.scrollWheel(with: scroll(0, 0, phase: 4))
        for _ in 0..<10 { pad.scrollWheel(with: scroll(60, 0, phase: 0, momentum: 2)) }
        try await until { !self.log.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(log == ["right short"])
        pad.scrollWheel(with: scroll(0, 40, phase: 1, natural: false))
        try await until { self.log.count == 2 }
        #expect(log.last == "up short", "without natural scrolling the content moves the other way")
    }

    private func mouse(_ type: CGEventType, _ dx: Int64 = 0, _ dy: Int64 = 0) -> NSEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left)!
        event.setIntegerValueField(.mouseEventDeltaX, value: dx)
        event.setIntegerValueField(.mouseEventDeltaY, value: dy)
        return NSEvent(cgEvent: event)!
    }

    @Test func theWholeTrackpadMovesAndClicks() async throws {
        let pad = PadView(model)
        #expect(pad.take(mouse(.mouseMoved, 0, 30)))
        #expect(pad.take(mouse(.leftMouseDown)))
        #expect(pad.take(mouse(.leftMouseUp)))
        #expect(pad.take(mouse(.rightMouseDown)))
        #expect(pad.take(mouse(.rightMouseUp)))
        try await until { self.log.count >= 3 }
        #expect(log == ["down short", "ok short", "back short"])
    }

    @Test func upAndDownCanBeReversed() async throws {
        model.reversesUpDown = true
        let pad = PadView(model)
        _ = pad.take(mouse(.mouseMoved, 0, 30))
        try await until { self.log.count == 1 }
        try await Task.sleep(for: .milliseconds(300)) // The next one is a new swipe.
        pad.scrollWheel(with: scroll(0, -40, phase: 1))
        try await until { self.log.count == 2 }
        try await Task.sleep(for: .milliseconds(300))
        pad.scrollWheel(with: scroll(40, 0, phase: 1))
        try await until { self.log.count == 3 }
        #expect(log == ["down short", "down short", "right short"], "one finger is like a mouse; two fingers are reversed, but not left and right")
        tap(126)
        try await until { self.log.count == 4 }
        #expect(log.last == "up short", "the arrow keys too")
        #expect(try Model(folder: folder, settings: settings).reversesUpDown, "remembered")
    }

    @Test func thePointerInSalonFollowsTheFinger() async throws {
        tv.show(app: "fr.salon.tv")
        try await until { self.model.session.app == "fr.salon.tv" }
        let pad = PadView(model)
        for _ in 0..<20 {
            _ = pad.take(mouse(.mouseMoved, 14, 7))
            try await Task.sleep(for: .milliseconds(5))
        }
        func way(_ small: String, _ wide: String) -> Int {
            log.reduce(0) { $0 + ($1 == "\(small) short" ? 2 : $1 == "\(wide) short" ? 16 : 0) }
        }
        try await until { way("nudgeRight", "wideRight") >= 280 && way("nudgeDown", "wideDown") >= 140 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(way("nudgeRight", "wideRight") == 280 && way("nudgeDown", "wideDown") == 140)
    }

    @Test func aClickDoesNotMoveThePointer() async throws {
        tv.show(app: "fr.salon.tv")
        try await until { self.model.session.app == "fr.salon.tv" }
        let pad = PadView(model)
        _ = pad.take(mouse(.leftMouseDown))
        _ = pad.take(mouse(.leftMouseDragged, 5, 6)) // The finger slips.
        _ = pad.take(mouse(.leftMouseUp))
        _ = pad.take(mouse(.mouseMoved, 16, 0))
        try await until { self.log.count >= 2 }
        #expect(log == ["ok short", "wideRight short"])
    }

    @Test func typing() async throws {
        tv.show(field: "Search")
        try await until { self.model.isTyping }
        model.text = "été arte.tv"
        #expect(!model.textIsLink)
        model.sendText()
        model.text = "arte.tv"
        #expect(!model.textIsLink, "the TV is waiting for text")
        model.sendText()
        model.sendText()
        try await until { self.log.count >= 3 }
        #expect(log == ["text été arte.tv 7/9 11", "text arte.tv 7/9 7", "enter short"])
        #expect(model.text.isEmpty)
    }

    @Test func pastingOpensLinksOnly() async throws {
        model.paste(" https://www.arte.tv/fr/ \n")
        try await until { self.log == ["link https://www.arte.tv/fr/"] }
        model.paste("two\nlines")
        #expect(model.text == "two lines" && model.isTyping)
        #expect(log.count == 1)
    }

    @Test func textIsNotLostWithoutConnection() async throws {
        tv.stop()
        try await until { self.model.session.status != .connected }
        model.text = "hello"
        model.sendText()
        #expect(model.text == "hello")
        model.isTyping = false
        model.paste("https://arte.tv")
        #expect(model.text == "https://arte.tv" && model.isTyping, "a link is not lost either")
    }

    @Test func pairsByAddressAndRemembers() async throws {
        tv.forgetEverybody()
        model.forget(try #require(model.tvs.first))
        #expect(model.tvs.isEmpty && model.screen == .pairing && model.session.status == .off)
        model.pair(host: " 127.0.0.1:\(tv.port) ")
        try await until { self.model.pairingStep == .code("127.0.0.1", wrong: false) }
        let code = try #require(tv.code)
        model.enter(code: (code.first == "0" ? "1" : "0") + code.dropFirst())
        try await until { self.model.pairingStep == .code("127.0.0.1", wrong: true) }
        model.enter(code: code)
        model.enter(code: code) // The first one is still being checked.
        try await until { self.model.session.status == .connected }
        #expect(model.screen == .remote && model.tvs.count == 1 && model.pairingStep == .choose)
        #expect(log == ["code"], "sent once")
        #expect(model.tvs.first?.name == "Fake TV", "an address has no name, so the TV gives its own")

        let next = try Model(folder: folder, settings: settings)
        try await until { next.session.status == .connected }
        #expect(next.tvs == model.tvs)

        model.pairAgain()
        try await until { if case .code = self.model.pairingStep { true } else { false } }
        model.enter(code: try #require(tv.code))
        try await until { self.model.screen == .remote && self.model.session.status == .connected }
        #expect(model.tvs.count == 1, "the same TV is not added twice")
    }

    @Test func aKnownTVKeepsItsNameWhenPairedByAddress() async throws {
        var known = try #require(model.tvs.first)
        known.service = "Living room"
        settings.set(try JSONEncoder().encode([known]), forKey: "tvs")
        let model = try Model(folder: folder, settings: settings)
        model.addTV()
        model.pair(host: "127.0.0.1:\(tv.port)")
        try await until { if case .code = model.pairingStep { true } else { false } }
        model.enter(code: try #require(tv.code))
        try await until { model.screen == .remote && model.session.status == .connected }
        #expect(model.tvs == [known])
    }

    @Test func choosingATVStopsPairing() async throws {
        let unused = SavedTV(name: "Old", address: tv.address, service: nil, pin: Data())
        for leave in [{ self.model.choose(self.model.tvs[0]) }, { self.model.forget(unused) }, { self.model.forget(self.model.tvs[0]) }] {
            let other = try FakeTV()
            model.addTV()
            model.pair(host: "127.0.0.1:\(other.port)")
            leave()
            try await Task.sleep(for: .milliseconds(500))
            #expect(model.pairingStep == .choose && other.code == nil)
        }
    }

    @Test func errorsWhilePairing() {
        #expect(Model.explain(LinkError.refused, whilePairing: true) == Model.explain(LinkError.badData))
        #expect(Model.explain(LinkError.refused) != Model.explain(LinkError.badData))
    }

    @Test func badAddressesDoNotCrash() async throws {
        for host in [":", "a:b", "a:99999", "a:65535", "1:2:3"] {
            model.addTV()
            model.pair(host: host)
            guard case .failed = model.pairingStep else { Issue.record("no message for \(host)"); continue }
        }
        model.addTV()
        model.pair(host: " ")
        #expect(model.pairingStep == .choose)
        model.pair(host: "127.0.0.1:1")
        try await until(12) { if case .failed = self.model.pairingStep { true } else { false } }
    }

    @Test func escapeLeavesTheOtherScreens() {
        tap(44, "?")
        #expect(model.screen == .help)
        tap(53)
        #expect(model.screen == .remote)
        #expect(log.isEmpty)
    }

    @Test func settingsAreRemembered() throws {
        model.shortcuts = [Shortcut(name: "Arte", link: "arte.tv")]
        model.showsArrows = true
        model.staysOnTop = false
        let next = try Model(folder: folder, settings: settings)
        #expect(next.shortcuts == model.shortcuts && next.showsArrows && !next.staysOnTop && next.usesHotKey)
    }

    /// The guide calls everything as the app does, in both languages, and its pictures and links are there.
    @Test func theGuideFitsTheApp() throws {
        let resources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources")
        let table = try #require(NSDictionary(contentsOf: resources.appending(path: "fr.lproj/Localizable.strings")) as? [String: String])
        for (language, names) in [("en", Set(table.keys)), ("fr", Set(table.values))] {
            let folder = resources.appending(path: "\(language).lproj")
            let guide = try String(contentsOf: folder.appending(path: "Guide.html"), encoding: .utf8)
            let used = guide.matches(of: /<b class="ui">(.+?)<\/b>/).map { String($0.1) }
            #expect(used.count > 6)
            for name in used { #expect(names.contains(name), "not in the app: \(name)") }
            for picture in guide.matches(of: /src="(.+?)"/) { #expect(FileManager.default.fileExists(atPath: folder.appending(path: String(picture.1)).path)) }
            for link in guide.matches(of: /href="#(.+?)"/) { #expect(guide.contains("id=\"\(link.1)\"")) }
        }
    }

    /// Every text of the code has a French one, and no French text is left over.
    @Test func everyTextIsTranslated() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let table = try #require(NSDictionary(contentsOf: root.appending(path: "Resources/fr.lproj/Localizable.strings")) as? [String: String])
        var code = ""
        for file in try FileManager.default.contentsOfDirectory(at: root.appending(path: "Sources/RemoteUI"), includingPropertiesForKeys: nil) {
            code += try String(contentsOf: file, encoding: .utf8)
        }
        code = code.replacing(/\\\((tv\.)?name\)/, with: "%@")
        for text in table.keys { #expect(code.contains("\"\(text)\""), "not used: \(text)") }
        let calls = /(?:Text|Button|Toggle|Title\(text:|help|accessibilityLabel|localized:|Label)\(?\s*"([^"]+)"/
        for found in code.matches(of: calls) { #expect(table[String(found.1)] != nil, "not translated: \(found.1)") }
        for found in code.matches(of: /", "([A-Z][^"\\]+)"/) where !Shortcut.usual.contains(where: { found.1 == $0.name }) {
            #expect(table[String(found.1)] != nil, "not translated: \(found.1)")
        }
    }
}
