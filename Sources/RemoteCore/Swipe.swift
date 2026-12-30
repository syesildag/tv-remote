import Foundation

public enum Direction: Sendable, CaseIterable {
    case up, down, left, right
    public var key: Key {
        switch self {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        }
    }
    public func nudge(wide: Bool) -> Key {
        switch self {
        case .up: wide ? .wideUp : .nudgeUp
        case .down: wide ? .wideDown : .nudgeDown
        case .left: wide ? .wideLeft : .nudgeLeft
        case .right: wide ? .wideRight : .nudgeRight
        }
    }
}

/// Turns finger movements into arrow keys, because a TV remote has no mouse.
public struct Swipe: Sendable {
    public enum Style: Sendable {
        /// Menus: every bit of the way is one step.
        case steps
        /// Apps with a pointer. One short press moves it by a fixed distance, so a distance of the finger becomes a number of
        /// presses. That is exact, whatever the network does; a held arrow would start slowly and stop too late.
        case pointer
        /// Salon understands small and wide movements. It knows its pointer, the edges and its menus, so nothing is guessed here.
        case nudges
    }

    public enum Output: Equatable, Sendable {
        case step(Direction)
        case nudge(Direction, wide: Bool)
        /// Exactly these arrows are held down now.
        case hold(Set<Direction>)
    }

    public var style: Style { didSet { if style != oldValue { begin(); x = Self.width / 2; y = Self.height / 2 } } }
    /// The way of the finger that has not been turned into presses yet.
    private var dx = 0.0
    private var dy = 0.0
    private var lastMove = -Double.infinity
    private var lastStep = -Double.infinity
    private var axis: Axis?
    private var speed = 0.0
    private var held: Set<Direction> = []
    /// Where the pointer of the TV probably is. It only matters at the edges.
    private var x = Swipe.width / 2
    private var y = Swipe.height / 2

    private enum Axis { case across, along }
    private static let width = 960.0, height = 540.0
    /// How far Salon's pointer moves with one press, on a screen of 960 × 540. TV Bro is similar.
    static let press = 7.0
    static let small = 2.0, wide = 16.0
    /// Often enough to look smooth. A Xiaomi TV kept up with 240 presses a second; this sends 180 at most.
    public static let pause = 0.0165
    static let stillAfter = 0.08

    public init(style: Style = .steps) { self.style = style }

    /// `tick` has something to do.
    public var isBusy: Bool {
        let far = max(abs(dx), abs(dy))
        return !held.isEmpty || (style == .steps ? wantsStep : far >= (style == .pointer ? Self.press : Self.small) * 0.7)
    }

    /// Fingers were put down: what is left of the last movement does not count.
    public mutating func begin() { dx = 0; dy = 0; axis = nil; speed = 0 }

    /// The finger moved by this many points; positive is right and down. [now] is in seconds.
    public mutating func move(_ mx: Double, _ my: Double, at now: Double) -> [Output] {
        let gap = now - lastMove
        if gap > 0.35 { begin() }
        let quick = max(abs(mx), abs(my)) / max(gap, 0.004)
        speed = gap > 0.1 ? 0 : speed * 0.7 + quick * 0.3
        lastMove = now
        // Turning back counts at once. Less than one press is only the rounding, which has to stay.
        if mx * dx < 0, abs(dx) > (style == .nudges ? Self.small : Self.press) { dx = 0 }
        if my * dy < 0, abs(dy) > (style == .nudges ? Self.small : Self.press) { dy = 0 }
        // More than this would still be moving long after the finger.
        let limit = style == .steps ? 60.0 : 420.0
        dx = min(max(dx + mx, -limit), limit)
        dy = min(max(dy + my, -limit), limit)
        return tick(at: now)
    }

    /// To be called again and again while `isBusy`.
    public mutating func tick(at now: Double) -> [Output] {
        if style != .pointer, !held.isEmpty { return letGo() } // The app has changed.
        guard now - lastStep >= (style == .steps ? 0.055 : Self.pause * 0.9) else { return [] }
        return switch style {
        case .steps: steps(at: now)
        case .pointer: point(at: now)
        case .nudges: nudges(at: now)
        }
    }

    /// The fingers are gone. The rest of the way is still made, but nothing stays pressed.
    public mutating func letGo() -> [Output] {
        guard !held.isEmpty else { return [] }
        held = []
        return [.hold([])]
    }

    /// Nothing may move any more.
    @discardableResult public mutating func stop() -> [Output] {
        begin()
        return letGo()
    }

    // Menus

    /// The first step comes early. Changing between across and along needs a clear movement, so a crooked swipe stays straight.
    private var way: Double { axis == nil ? 20 : speed > 900 ? 30 : 44 }
    private var next: Axis { abs(dx) > abs(dy) ? .across : .along }
    private var wantsStep: Bool { max(abs(dx), abs(dy)) >= (axis == nil || axis == next ? way : 56) }

    private mutating func steps(at now: Double) -> [Output] {
        guard wantsStep else { return [] }
        let way = way, direction: Direction
        axis = next
        if axis == .across {
            direction = dx > 0 ? .right : .left
            dx -= dx > 0 ? min(way, dx) : max(-way, dx)
            dy = 0
        } else {
            direction = dy > 0 ? .down : .up
            dy -= dy > 0 ? min(way, dy) : max(-way, dy)
            dx = 0
        }
        lastStep = now
        return [.step(direction)]
    }

    // Salon

    private mutating func nudges(at now: Double) -> [Output] {
        var outputs: [Output] = []
        while outputs.count < 3, max(abs(dx), abs(dy)) >= Self.small * 0.7 {
            let across = abs(dx) > abs(dy), far = across ? dx : dy
            let wide = abs(far) >= Self.wide, one = (wide ? Self.wide : Self.small) * (far > 0 ? 1 : -1)
            if across { dx -= one } else { dy -= one }
            outputs.append(.nudge(across ? (one > 0 ? .right : .left) : (one > 0 ? .down : .up), wide: wide))
        }
        if !outputs.isEmpty { lastStep = now }
        return outputs
    }

    // Pointer

    private mutating func point(at now: Double) -> [Output] {
        var outputs: [Output] = []
        // A held arrow at the edge scrolls the page, for as long as the finger pushes.
        var pushed: Set<Direction> = [], waits = (x: false, y: false)
        if now - lastMove < Self.stillAfter {
            waits = (dx < 0 && x <= 0 || dx > 0 && x >= Self.width, dy < 0 && y <= 0 || dy > 0 && y >= Self.height)
            if let d = push(dx, x, Self.width, .left, .right) { pushed.insert(d); dx = 0 }
            if let d = push(dy, y, Self.height, .up, .down) { pushed.insert(d); dy = 0 }
        }
        if pushed != held {
            held = pushed
            outputs.append(.hold(pushed))
        }
        // The longer way first, which draws a straight line.
        for _ in 0..<(max(abs(dx), abs(dy)) > 60 ? 3 : 2) {
            let wayX = waits.x ? 0 : abs(dx), wayY = waits.y ? 0 : abs(dy)
            guard max(wayX, wayY) >= Self.press * 0.7 else { break }
            if wayX > wayY {
                let one = dx > 0 ? Self.press : -Self.press
                dx -= one
                x = min(max(x + one, 0), Self.width)
                outputs.append(.step(one > 0 ? .right : .left))
            } else {
                let one = dy > 0 ? Self.press : -Self.press
                dy -= one
                y = min(max(y + one, 0), Self.height)
                outputs.append(.step(one > 0 ? .down : .up))
            }
        }
        if !outputs.isEmpty { lastStep = now }
        return outputs
    }

    private func push(_ way: Double, _ place: Double, _ end: Double, _ back: Direction, _ on: Direction) -> Direction? {
        if place <= 0, way < 0 || way == 0 && held.contains(back) { return way < -12 || held.contains(back) ? back : nil }
        if place >= end, way > 0 || way == 0 && held.contains(on) { return way > 12 || held.contains(on) ? on : nil }
        return nil
    }
}
