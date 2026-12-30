import Foundation
import RemoteCore

/// Turns "pressed" and "let go" of a key or button into what a TV remote would send.
@MainActor
final class Presser {
    private enum Kind {
        /// One press at once, then held: arrows and volume react immediately and go on.
        case atOnce
        /// Short or long, which mean different things: decided when it is let go.
        case shortOrLong
        /// Just one press, however long it takes.
        case single
    }

    private let session: Session
    private let delay: Duration
    private var waiting: [Key: Task<Void, Never>] = [:]
    private var down: Set<Key> = []

    init(_ session: Session, delay: Duration = .milliseconds(350)) {
        self.session = session
        self.delay = delay
    }

    private func kind(_ key: Key) -> Kind {
        switch key {
        case .up, .down, .left, .right, .volumeUp, .volumeDown, .delete, .rewind, .forward: .atOnce
        case .ok, .back, .home, .menu: .shortOrLong
        default: .single
        }
    }

    func press(_ key: Key) {
        guard down.insert(key).inserted else { return }
        let kind = kind(key)
        if kind != .shortOrLong { session.press(key) }
        guard kind != .single else { return }
        waiting[key] = Task { [weak self, delay] in
            guard (try? await Task.sleep(for: delay)) != nil, let self, !Task.isCancelled else { return }
            waiting[key] = nil
            session.hold(key)
        }
    }

    func release(_ key: Key) {
        guard down.remove(key) != nil else { return }
        if let task = waiting.removeValue(forKey: key) {
            task.cancel()
            if kind(key) == .shortOrLong { session.press(key) }
        } else {
            session.release(key)
        }
    }

    /// Lets go of everything, for when the panel loses the keyboard. An undecided press is dropped.
    func releaseAll() {
        for task in waiting.values { task.cancel() }
        waiting = [:]
        for key in down { session.release(key) }
        down = []
    }
}
