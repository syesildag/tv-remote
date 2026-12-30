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
}

/// Turns finger movements into arrow keys, because a TV remote has no mouse.
public struct Swipe: Sendable {
    public enum Style: Sendable {
        /// Menus: every bit of the way is one step.
        case steps
        /// Apps with a pointer: a quick finger holds the arrow down, a slow one moves in small steps.
        case pointer
    }

    public enum Output: Equatable, Sendable {
        case step(Direction)
        /// Exactly these arrows are held down now.
        case hold(Set<Direction>)
    }

    public var style: Style { didSet { if style != oldValue { x = 0; y = 0; recent = [] } } }
    private var x = 0.0
    private var y = 0.0
    private var last = -Double.infinity
    private var lastStep = -Double.infinity
    private var first = true
    private var recent: [(time: Double, x: Double, y: Double)] = []
    private var held: Set<Direction> = []

    public init(style: Style = .steps) { self.style = style }

    /// The finger moved by this many points; positive is right and down. [now] is in seconds.
    public mutating func move(_ dx: Double, _ dy: Double, at now: Double) -> [Output] {
        if now - last > 0.25 { x = 0; y = 0; first = true; recent = [] }
        last = now
        x += dx
        y += dy
        return style == .steps ? letGo() + steps(at: now, way: first ? 28 : 46, pause: 0.07) : point(dx, dy, at: now)
    }

    /// To be called when the finger may have stopped.
    public mutating func rest(at now: Double) -> [Output] { now - last >= Self.stillAfter ? letGo() : [] }
    public static let stillAfter = 0.1

    public mutating func letGo() -> [Output] {
        recent = []
        guard !held.isEmpty else { return [] }
        held = []
        return [.hold([])]
    }

    private mutating func steps(at now: Double, way: Double, pause: Double) -> [Output] {
        guard max(abs(x), abs(y)) >= way else { return [] }
        let direction: Direction = abs(x) > abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .down : .up)
        guard now - lastStep >= pause else {
            // Too quick for the TV: forget the rest instead of moving on after the finger has stopped.
            x = min(max(x, -way), way)
            y = min(max(y, -way), way)
            return []
        }
        // A new direction begins from here, so a slightly crooked swipe stays straight.
        x = 0
        y = 0
        first = false
        lastStep = now
        return [.step(direction)]
    }

    private mutating func point(_ dx: Double, _ dy: Double, at now: Double) -> [Output] {
        recent.append((now, dx, dy))
        recent.removeAll { now - $0.time > 0.08 }
        let speedX = recent.reduce(0) { $0 + $1.x } / 0.08
        let speedY = recent.reduce(0) { $0 + $1.y } / 0.08
        let speed = (speedX * speedX + speedY * speedY).squareRoot()
        guard speed >= (held.isEmpty ? 260 : 110) else {
            let ended = held.isEmpty ? [] : letGo()
            return ended + steps(at: now, way: 11, pause: 0.03)
        }
        x = 0
        y = 0
        var now: Set<Direction> = []
        if abs(speedX) >= speed * 0.38 { now.insert(speedX > 0 ? .right : .left) }
        if abs(speedY) >= speed * 0.38 { now.insert(speedY > 0 ? .down : .up) }
        guard now != held else { return [] }
        held = now
        return [.hold(now)]
    }
}
