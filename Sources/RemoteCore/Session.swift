import Foundation
import Network
import Observation

/// A TV that this Mac was paired with.
public struct SavedTV: Codable, Equatable, Identifiable, Sendable {
    /// The name of a TV that was added by its address, until it has told us its model.
    public static let noName = "TV"

    public var id = UUID()
    public var name: String
    public var address: Address
    /// Its name on the network, which stays the same when the address changes.
    public var service: String?
    /// The fingerprint of its certificate.
    public var pin: Data

    public init(name: String, address: Address, service: String?, pin: Data) {
        self.name = name
        self.address = address
        self.service = service
        self.pin = pin
    }
}

/// Stays connected to one TV and knows how it is doing.
@MainActor @Observable
public final class Session {
    public enum Status: Equatable, Sendable { case off, connecting, connected, failed(LinkError) }

    public private(set) var status = Status.off { didSet { if status != oldValue { onStatus?() } } }
    public private(set) var isOn = false
    public private(set) var app = ""
    /// The app. After a short gap, and until the TV tells, the one from before the gap.
    public var likelyApp: String { app.isEmpty ? appBefore : app }
    public private(set) var volume: Volume?
    /// The text field that is open on the TV.
    public private(set) var field: TextField?
    public private(set) var tv: SavedTV?

    /// The TV was found at another address, or has told its name.
    @ObservationIgnored public var onChanged: ((SavedTV) -> Void)?
    @ObservationIgnored public var onStatus: (() -> Void)?
    /// A text field was opened or closed. Also called when another one follows, or the same one again.
    @ObservationIgnored public var onField: (() -> Void)?

    @ObservationIgnored private let identity: Identity
    @ObservationIgnored private let find: @Sendable (String) async -> Address?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var link: Link?
    @ObservationIgnored private var features = 0
    @ObservationIgnored private var counter = 0
    @ObservationIgnored private var fieldCounter = 0
    /// The field that the user has left, until the next key could have opened it again.
    @ObservationIgnored private var leftField: TextField?
    @ObservationIgnored private var held: Set<Key> = []
    /// What was open when the connection was lost, and when that was.
    private var appBefore = ""
    @ObservationIgnored private var lostAt: ContinuousClock.Instant?
    @ObservationIgnored private let monitor = NWPathMonitor()
    /// After a longer time without a connection, the user may have moved on.
    @ObservationIgnored public var shortGap = Duration.seconds(5)
    /// After this many seconds without a message in either direction, the TV counts as gone.
    @ObservationIgnored var patience = 16.0

    /// [find] looks up the present address of a TV by its name on the network.
    public init(identity: Identity, find: @escaping @Sendable (String) async -> Address? = Discovery.find) {
        self.identity = identity
        self.find = find
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.retry() }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel(); work?.cancel(); link?.close() }

    // Staying connected

    public func connect(to tv: SavedTV) {
        disconnect()
        self.tv = tv
        status = .connecting
        work = Task { [weak self] in await self?.run(tv) }
    }

    public func disconnect() {
        work?.cancel()
        work = nil
        lost()
        appBefore = ""
        tv = nil
        status = .off
    }

    /// After the Mac has slept the connection only looks alive.
    public func reconnect() { if let tv { connect(to: tv) } }

    /// Does not wait any longer for the next try.
    public func retry() { pause?.cancel() }

    private func run(_ saved: SavedTV) async {
        var tv = saved
        var wait = 1.0
        while !Task.isCancelled {
            var failure: LinkError
            do {
                let link = try await open(&tv)
                guard !Task.isCancelled else { return link.close() }
                self.link = link
                defer { link.close() }
                while true { // The TV sends a ping every five seconds, but only while it hears nothing from us.
                    let message = try await link.next(within: patience)
                    guard !Task.isCancelled else { return }
                    if try receive(Incoming(message)) { wait = 1 }
                }
            } catch let error as LinkError { failure = error } catch { failure = .badData }
            guard !Task.isCancelled else { return }
            lost()
            // The TV answers "refused" also while it starts, so this goes on trying, but slowly.
            if failure == .refused || failure == .changed { wait = 10 }
            status = .failed(failure) // Stays until the TV answers, so that the message does not come and go.
            let nap = Task { [wait] in _ = try? await Task.sleep(for: .seconds(wait)) }
            pause = nap
            await withTaskCancellationHandler { await nap.value } onCancel: { nap.cancel() }
            guard !Task.isCancelled else { return }
            wait = min(wait * 2, 10)
        }
    }

    private func open(_ tv: inout SavedTV) async throws -> Link {
        do {
            return try await Link.open(tv.address, identity: identity, pin: tv.pin)
        } catch let error as LinkError where error == .unreachable || error == .changed {
            // The router may have given the TV another address, or its old address to something else.
            guard let service = tv.service, let address = await find(service), address != tv.address else { throw error }
            let link = try await Link.open(address, identity: identity, pin: tv.pin)
            tv.address = address
            if !Task.isCancelled, self.tv?.id == tv.id { self.tv = tv; onChanged?(tv) }
            return link
        }
    }

    private func lost() {
        link?.close()
        link = nil
        held = []
        leftField = nil
        show(nil)
        if status == .connected { appBefore = likelyApp; lostAt = .now }
        app = ""
        volume = nil
        isOn = false
        counter = 0
        fieldCounter = 0
    }

    private func show(_ new: TextField?) {
        let hadField = field != nil
        field = new
        if new != nil || hadField { onField?() }
    }

    /// Returns true once the TV is ready for keys.
    private func receive(_ message: Incoming) throws -> Bool {
        switch message {
        case .configure(let theirs, let model, _):
            if var named = tv, named.service == nil, named.name == SavedTV.noName, !model.isEmpty {
                named.name = model
                tv = named
                onChanged?(named)
            }
            features = Outgoing.features & theirs
            link?.send(Outgoing.configure(features: features))
        case .setActive: link?.send(Outgoing.active(features: features))
        case .ping(let value): link?.send(Outgoing.pong(value))
        case .started(let on):
            isOn = on
            if let lostAt, lostAt.duration(to: .now) > shortGap { appBefore = "" }
            lostAt = nil
            status = .connected
            return true
        case .volume(let new): volume = new
        case .app(let package, let counter, let field):
            if package != app { leftField = nil; show(nil) }
            app = package
            appBefore = ""
            self.counter = counter
            fieldCounter = field?.counter ?? 0
        case .keyboard(let field):
            if let field { fieldCounter = field.counter }
            // The TV repeats this message, for example after our own text. That must not call the user back to a field that was
            // just left with Esc. Another field does, and so does the same one after a key that may have opened it again.
            if let field, let leftField, field.counter == leftField.counter, field.label == leftField.label { break }
            leftField = nil
            show(field)
        case .edit(let counter, let field):
            if self.counter == 0 { self.counter = counter }
            if fieldCounter == 0 { fieldCounter = field }
        case .other: break
        }
        return false
    }

    // Commands. Without a connection they do nothing, except to hurry the next try.

    private func send(_ message: Data) {
        guard status == .connected, let link else { return retry() }
        link.send(message)
    }

    public func press(_ key: Key) {
        if key != .enter { leftField = nil } // Enter belongs to the text.
        send(Outgoing.key(key, .short))
    }

    /// Holds a key down until `release`.
    public func hold(_ key: Key) {
        guard status == .connected, held.insert(key).inserted else { return }
        leftField = nil
        send(Outgoing.key(key, .down))
    }

    public func release(_ key: Key) {
        guard held.remove(key) != nil else { return }
        send(Outgoing.key(key, .up))
    }

    public func releaseAll() { for key in held { release(key) } }

    public func type(_ text: String) {
        guard !text.isEmpty else { return }
        send(Outgoing.text(text, counter: counter, field: fieldCounter))
    }

    /// Opens a web address, or an app by the name of its package.
    public func open(_ link: String) {
        guard let link = TVLink.make(link) else { return }
        send(Outgoing.link(link))
    }

    /// The user has finished with the text field.
    public func closeField() {
        leftField = field ?? leftField
        show(nil)
    }
}

/// What can be opened on a TV.
public enum TVLink {
    /// `arte.tv` becomes `https://arte.tv`, and `app:fr.salon.tv` opens the app with this package. Without `app:` only names
    /// that no website has are packages: three parts or more that begin with `com`, `org` or `net`, such as `com.netflix.ninja`.
    public static func make(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if text.contains("://") { return URL(string: text)?.scheme.map { _ in text } }
        if let app = text.wholeMatch(of: /app:([A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+)/) { return "market://launch?id=\(app.1)" }
        if text.wholeMatch(of: /(com|org|net)(\.[A-Za-z][A-Za-z0-9_]*){2,}/) != nil { return "market://launch?id=\(text)" }
        guard text.wholeMatch(of: /([\p{L}\p{N}_-]+\.)+\p{L}{2,}(:\d+)?([\/?#].*)?/) != nil else { return nil }
        return "https://\(text)"
    }
}
