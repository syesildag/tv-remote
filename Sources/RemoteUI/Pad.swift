import AppKit
import RemoteCore
import SwiftUI

/// Sends finger movements to the TV as arrow keys.
@MainActor
final class PadGestures {
    /// Apps that show a pointer.
    private static let styles: [String: Swipe.Style] = ["fr.salon.tv": .nudges, "fr.salon.tv.debug": .nudges, "com.phlox.tvwebbrowser": .pointer]

    private let session: Session
    private var swipe = Swipe()
    private var held: Set<Direction> = []
    private var ticking: Task<Void, Never>?
    private var lastShown = (direction: Direction.up, time: 0.0)
    /// How far the finger has slipped since the trackpad was pressed.
    private var slip: Double?
    /// Told about the arrows, to show them.
    var onMove: ((Direction) -> Void)?

    init(_ session: Session) { self.session = session }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func begin() { swipe.begin() }

    func move(_ dx: Double, _ dy: Double) {
        guard dx != 0 || dy != 0 else { return }
        if let slipped = slip { // Pressing always moves the finger a little, and the click would miss.
            slip = slipped + abs(dx) + abs(dy)
            guard slipped > 16 else { return }
        }
        swipe.style = Self.styles[session.likelyApp] ?? .steps
        send(swipe.move(dx, dy, at: now))
        guard ticking == nil, swipe.isBusy else { return }
        ticking = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(Swipe.pause))) != nil, let self {
                send(swipe.tick(at: now))
                guard swipe.isBusy else { ticking = nil; return }
            }
        }
    }

    /// The fingers have left the trackpad.
    func lift() { send(swipe.letGo()) }

    /// The trackpad is pressed: the pointer stays where it is seen.
    func press() { send(swipe.stop()); slip = 0 }
    func release() { slip = nil }

    /// Stops at once, for when the panel closes or loses the keyboard.
    func end() {
        ticking?.cancel()
        ticking = nil
        slip = nil
        send(swipe.stop())
    }

    private func send(_ outputs: [Swipe.Output]) {
        for output in outputs {
            switch output {
            case .step(let direction):
                session.press(direction.key)
                show(direction)
            case .nudge(let direction, let wide):
                session.press(direction.nudge(wide: wide))
                show(direction)
            case .hold(let now):
                for direction in held.subtracting(now) { session.release(direction.key) }
                for direction in now.subtracting(held) { session.hold(direction.key); show(direction) }
                held = now
            }
        }
    }

    /// Not more often than the eye can see.
    private func show(_ direction: Direction) {
        guard direction != lastShown.direction || now - lastShown.time > 0.12 else { return }
        lastShown = (direction, now)
        onMove?(direction)
    }
}

/// What happens to the pointer of the Mac. The tests put something else here, so that they never take the real one.
@MainActor
struct Pointer {
    var take: (_ from: CGPoint?) -> Void = { point in
        // Only the active app may hide the pointer.
        NSApp.activate()
        if let point { CGWarpMouseCursorPosition(point) }
        CGAssociateMouseAndMouseCursorPosition(0)
        NSCursor.hide()
    }
    var giveBack: () -> Void = {
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
    }
}

/// The touch surface. Two fingers work as soon as the pointer is over it. A click gives the whole trackpad to the TV.
struct Pad: NSViewRepresentable {
    let model: Model
    func makeNSView(context: Context) -> PadView { PadView(model) }
    func updateNSView(_ view: PadView, context: Context) {}
}

final class PadView: NSView {
    private let model: Model
    private var monitor: Any?
    private var isClicked = false
    private var hasTrackpad: Bool { monitor != nil }

    init(_ model: Model) {
        self.model = model
        super.init(frame: .zero)
        model.onTrackpad = { [weak self] in self?.setTrackpad($0) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "Touchpad"))
        setAccessibilityHelp(String(localized: "Click to use the whole trackpad"))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { model.useTrackpad(true); return true }

    override func mouseDown(with event: NSEvent) { isClicked = true }

    override func mouseUp(with event: NSEvent) {
        // The end of a click that was for the TV, which ⌘ has cut short, must not take the trackpad again.
        guard isClicked else { return }
        isClicked = false
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        model.useTrackpad(true)
    }

    override func scrollWheel(with event: NSEvent) { scroll(event) }

    private func scroll(_ event: NSEvent) {
        // After the fingers have left, macOS goes on scrolling for a while. The TV should not.
        guard event.momentumPhase.isEmpty else { return }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { return model.gestures.lift() }
        if event.phase.contains(.began) { model.gestures.begin() }
        // "Natural" scrolling follows the fingers; otherwise it is the other way round.
        let sign = event.isDirectionInvertedFromDevice ? 1.0 : -1.0
        let scale = event.hasPreciseScrollingDeltas ? 1.0 : 30.0 // A mouse wheel counts lines.
        model.gestures.move(event.scrollingDeltaX * sign * scale, event.scrollingDeltaY * sign * scale * (model.reversesUpDown ? -1 : 1))
    }

    // The whole trackpad

    func setTrackpad(_ on: Bool) {
        guard on != hasTrackpad else { return }
        if on { take() } else { giveBack() }
    }

    private func take() {
        guard let window else { return } // viewDidMoveToWindow follows.
        guard window.isKeyWindow else { return model.useTrackpad(false) }
        window.acceptsMouseMovedEvents = true
        var start: CGPoint?
        if !bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)), let main = NSScreen.screens.first {
            // The movements arrive only while the pointer is over the panel.
            let middle = window.convertPoint(toScreen: convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil))
            start = CGPoint(x: middle.x, y: main.frame.maxY - middle.y)
        }
        model.pointer.take(start)
        let kinds: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .scrollWheel, .flagsChanged,
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: kinds) { [weak self] event in
            MainActor.assumeIsolated { self?.take(event) } == true ? nil : event
        }
    }

    private func giveBack() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        model.pointer.giveBack()
        model.gestures.end()
        model.presser.releaseAll() // A click that is not over yet does not count.
    }

    /// Returns true if the event was for the TV.
    func take(_ event: NSEvent) -> Bool {
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged: model.gestures.move(event.deltaX, event.deltaY)
        case .scrollWheel: scroll(event)
        case .leftMouseDown: model.gestures.press(); model.presser.press(.ok)
        case .leftMouseUp: model.gestures.release(); model.presser.release(.ok)
        case .rightMouseDown: model.gestures.press(); model.presser.press(.back)
        case .rightMouseUp: model.gestures.release(); model.presser.release(.back)
        case .flagsChanged:
            if event.modifierFlags.contains(.command) { model.useTrackpad(false) }
            return false
        default: return false
        }
        return true
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        guard new == nil, hasTrackpad else { return }
        setTrackpad(false)
        Task { @MainActor [model] in model.useTrackpad(false) } // Not while SwiftUI is drawing.
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { setTrackpad(model.hasTrackpad) }
    }
}
