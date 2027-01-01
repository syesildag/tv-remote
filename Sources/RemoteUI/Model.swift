import AppKit
import Observation
import RemoteCore
import ServiceManagement

/// A tile that opens an app or a page on the TV.
struct Shortcut: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var link: String
    static let usual = [
        Shortcut(name: "YouTube", link: "https://www.youtube.com"),
        Shortcut(name: "Netflix", link: "https://www.netflix.com/title"),
        Shortcut(name: "Prime Video", link: "https://app.primevideo.com"),
        Shortcut(name: "Disney+", link: "https://www.disneyplus.com"),
    ]
}

/// Everything the panel shows and does.
@MainActor @Observable
public final class Model {
    enum Screen { case remote, pairing, shortcuts, help }
    enum PairingStep: Equatable {
        case choose
        case starting(String)
        case code(String, wrong: Bool)
        case failed(String)
    }

    public let session: Session
    let discovery = Discovery()
    @ObservationIgnored let presser: Presser
    @ObservationIgnored let gestures: PadGestures

    var screen = Screen.remote { didSet { if screen != oldValue { presser.releaseAll(); checkTrackpad(); discoverIfNeeded() } } }
    private(set) var pairingStep = PairingStep.choose
    private(set) var tvs: [SavedTV] { didSet { save(tvs, "tvs") } }
    var shortcuts: [Shortcut] { didSet { save(shortcuts, "shortcuts") } }
    /// The arrow ring instead of the touchpad.
    var showsArrows: Bool { didSet { settings.set(showsArrows, forKey: "arrows"); checkTrackpad() } }
    /// Two fingers that move up go down on the TV, like a page that is pushed up. One finger moves like a mouse and is never reversed.
    var reversesUpDown: Bool { didSet { settings.set(reversesUpDown, forKey: "reverseUpDown") } }
    var staysOnTop: Bool { didSet { settings.set(staysOnTop, forKey: "onTop") } }
    var usesHotKey: Bool { didSet { settings.set(usesHotKey, forKey: "hotKey") } }
    /// The text box has the keyboard. Keys that were held for the TV are let go, because they mean something else now.
    var isTyping = false { didSet { if isTyping != oldValue { presser.releaseAll() } } }
    var text = ""
    /// The whole trackpad belongs to the TV.
    private(set) var hasTrackpad = false
    /// When a lost connection took the trackpad from the TV. Nil if the user did not want it there any more.
    @ObservationIgnored private var trackpadLost: ContinuousClock.Instant?
    /// Set by the touchpad. Not left to SwiftUI, which stops drawing when the panel is closed.
    @ObservationIgnored var onTrackpad: ((Bool) -> Void)?
    @ObservationIgnored var pointer = Pointer()
    private(set) var opensAtLogin = false

    @ObservationIgnored private let identity: Identity
    @ObservationIgnored private let settings: UserDefaults
    @ObservationIgnored private var pairing: Pairing?
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var isChecking = false
    /// The TV that is being paired, still without its fingerprint.
    @ObservationIgnored private var candidate: SavedTV?
    /// The keys of the Mac that are down, and what they meant when they were pressed.
    @ObservationIgnored private var down: [UInt16: Command] = [:]

    public init(folder: URL, settings: UserDefaults) throws {
        identity = try Identity.stored(in: folder)
        self.settings = settings
        let session = Session(identity: identity)
        self.session = session
        presser = Presser(session)
        gestures = PadGestures(session)
        tvs = Self.load("tvs", settings) ?? []
        shortcuts = Self.load("shortcuts", settings) ?? Shortcut.usual
        showsArrows = settings.bool(forKey: "arrows")
        reversesUpDown = settings.bool(forKey: "reverseUpDown")
        staysOnTop = settings.object(forKey: "onTop") as? Bool ?? true
        usesHotKey = settings.object(forKey: "hotKey") as? Bool ?? true
        session.onChanged = { [weak self] tv in
            guard let self, let i = tvs.firstIndex(where: { $0.id == tv.id }) else { return }
            tvs[i] = tv
        }
        session.onStatus = { [weak self] in self?.statusChanged() }
        // The TV shows a text field: the keyboard of the Mac is ready for it.
        session.onField = { [weak self] in
            guard let self else { return }
            if session.field != nil { isTyping = true } else if text.isEmpty { isTyping = false }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak session] _ in
            MainActor.assumeIsolated { session?.reconnect() }
        }
        let last = settings.string(forKey: "current").flatMap(UUID.init)
        if let tv = tvs.first(where: { $0.id == last }) ?? tvs.first { session.connect(to: tv) } else { addTV() }
    }

    private static func load<T: Decodable>(_ name: String, _ settings: UserDefaults) -> T? {
        settings.data(forKey: name).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save(_ value: some Encodable, _ name: String) {
        settings.set(try? JSONEncoder().encode(value), forKey: name)
    }

    // TVs

    func choose(_ tv: SavedTV) {
        stopPairing()
        settings.set(tv.id.uuidString, forKey: "current")
        presser.releaseAll()
        session.connect(to: tv)
        screen = .remote
    }

    func forget(_ tv: SavedTV) {
        stopPairing()
        tvs.removeAll { $0.id == tv.id }
        guard session.tv?.id == tv.id else { return }
        session.disconnect()
        if let next = tvs.first { choose(next) } else { addTV() }
    }

    func addTV() {
        stopPairing()
        screen = .pairing
        discoverIfNeeded()
    }

    private func discoverIfNeeded() {
        if screen == .pairing { discovery.start() } else { discovery.stop() }
    }

    func pair(service: String) {
        startPairing(service) {
            guard let address = await Discovery.find(service) else { throw LinkError.unreachable }
            return SavedTV(name: service, address: address, service: service, pin: Data())
        }
    }

    func pair(host: String) {
        guard !host.allSatisfy(\.isWhitespace) else { return }
        guard let address = Address(host) else {
            stopPairing()
            pairingStep = .failed(String(localized: "This is not an address. It should look like 192.168.1.20."))
            return
        }
        startPairing(address.host) { SavedTV(name: SavedTV.noName, address: address, service: nil, pin: Data()) }
    }

    /// The TV was reset, or has forgotten this Mac.
    func pairAgain() {
        guard let tv = session.tv else { return addTV() }
        screen = .pairing
        startPairing(tv.name) {
            var tv = tv
            if let service = tv.service, let now = await Discovery.find(service) { tv.address = now }
            return tv
        }
    }

    func startPairing(_ name: String, find: @escaping () async throws -> SavedTV) {
        stopPairing()
        pairingStep = .starting(name)
        pairingTask = Task {
            do {
                let found = try await find()
                try Task.checkCancellation()
                let new = try await Pairing.start(with: found.address, identity: identity, name: Host.current().localizedName ?? "Mac")
                guard !Task.isCancelled else { return new.cancel() }
                pairing = new
                candidate = found
                pairingStep = .code(name, wrong: false)
            } catch {
                guard !Task.isCancelled else { return }
                pairingStep = .failed(Self.explain(error, whilePairing: true))
            }
        }
    }

    func enter(code: String) {
        guard let pairing, var tv = candidate, !isChecking, case .code(let name, _) = pairingStep else { return }
        isChecking = true
        pairingTask = Task {
            do {
                tv.pin = try await pairing.finish(code: code)
                guard !Task.isCancelled else { return }
                // The same TV again keeps its place; a reset one has a new certificate but the same name on the network.
                if let i = tvs.firstIndex(where: { $0.id == tv.id || $0.pin == tv.pin || $0.service != nil && $0.service == tv.service }) {
                    // An address alone says less than what is known already.
                    if tv.service == nil { tv.name = tvs[i].name; tv.service = tvs[i].service }
                    tv.id = tvs[i].id
                    tvs[i] = tv
                } else {
                    tvs.append(tv)
                }
                choose(tv)
            } catch {
                guard !Task.isCancelled else { return }
                isChecking = false
                pairingStep = error as? Pairing.Failure == .wrongCode ? .code(name, wrong: true) : .failed(Self.explain(error, whilePairing: true))
            }
        }
    }

    func stopPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        pairing?.cancel()
        pairing = nil
        candidate = nil
        isChecking = false
        pairingStep = .choose
    }

    static func explain(_ error: any Error, whilePairing: Bool = false) -> String {
        switch error as? LinkError {
        case .unreachable, .silent: String(localized: "The TV does not answer. Is it on, and on the same network?")
        case .notAllowed: String(localized: "macOS does not let this app use the local network. Allow it in System Settings, Privacy & Security, Local Network.")
        case .refused where !whilePairing: String(localized: "The TV does not know this Mac any more.")
        case .changed: String(localized: "This is not the TV that you paired, or it was reset.")
        case .closed: String(localized: "The TV ended the connection. Please try again.")
        default: String(localized: "The TV did not accept this. Please try again.")
        }
    }

    // Keys and text

    /// Returns true if the key was used. [isEditing]: a text box has the keyboard.
    func handle(_ event: NSEvent, isEditing: Bool = false) -> Bool {
        let code = event.keyCode
        // First let go of what this key was pressed for. The modifiers, the text box and the screen may be others by now.
        if !event.isARepeat, case .key(let key)? = down.removeValue(forKey: code) { presser.release(key) }
        guard event.type == .keyDown else { return false }
        // A key that is still held after the box has opened is not meant for the box.
        if event.isARepeat, down[code] != nil { return true }
        guard screen == .remote else {
            guard !isEditing, !event.isARepeat, code == 53, !tvs.isEmpty else { return false }
            stopPairing()
            screen = .remote
            return true
        }
        guard let command = command(event, isEditing) else {
            return isEditing && event.isARepeat && (code == 36 || code == 76) // A held Return sends the text only once.
        }
        guard !event.isARepeat else { return true }
        down[code] = command
        switch command {
        case .key(.power): session.press(.power) // Command keeps the "let go" from arriving.
        case .key(let key): presser.press(key)
        case .type: isTyping = true
        case .paste: paste(NSPasteboard.general.string(forType: .string) ?? "")
        case .touchpad:
            guard session.status == .connected else { session.retry(); break }
            showsArrows = false
            useTrackpad(!hasTrackpad)
        case .help: screen = .help
        }
        return true
    }

    private func command(_ event: NSEvent, _ isEditing: Bool) -> Command? {
        let command = Keyboard.command(
            code: event.keyCode, characters: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags
        )
        guard isEditing, command != .key(.power) else { return command }
        // The box needs all other keys, but when it is empty, delete on the TV.
        return command == .key(.back) && event.keyCode == 51 && text.isEmpty ? .key(.delete) : nil
    }

    /// Escape gives the keys back to the remote.
    func stopTyping() {
        isTyping = false
        if screen == .remote { session.closeField() }
    }

    /// Only while the touchpad is there and the TV listens. Otherwise the Mac would lose its pointer for nothing.
    func useTrackpad(_ on: Bool) {
        if !on { trackpadLost = nil }
        let on = on && session.status == .connected && screen == .remote && !showsArrows
        guard on != hasTrackpad else { return }
        hasTrackpad = on
        onTrackpad?(on)
    }

    private func checkTrackpad() { useTrackpad(hasTrackpad) }

    /// Without a connection the Mac has its pointer. After a short gap the TV gets the trackpad back, so that the finger can go on.
    private func statusChanged() {
        switch session.status {
        case .connected:
            if let lost = trackpadLost, lost.duration(to: .now) <= session.shortGap { useTrackpad(true) }
            trackpadLost = nil
        case .failed:
            guard hasTrackpad else { break }
            useTrackpad(false)
            trackpadLost = .now
        case .off, .connecting: useTrackpad(false) // The user has chosen a TV, or the Mac has slept.
        }
    }

    /// A link opens on the TV; other text waits in the box, so that it can be checked first.
    func paste(_ pasted: String) {
        if session.field == nil, TVLink.make(pasted) != nil {
            if session.status == .connected { return session.open(pasted) }
            session.retry() // The link waits in the box too.
        }
        text = pasted.split(whereSeparator: \.isNewline).joined(separator: " ")
        isTyping = true
    }

    var textIsLink: Bool { session.field == nil && TVLink.make(text) != nil }

    /// Return in the text box. With an empty box, Return goes to the TV and starts the search there.
    func sendText() {
        if text.isEmpty {
            session.press(.enter)
            return session.closeField()
        }
        guard session.status == .connected else { return session.retry() }
        if textIsLink { session.open(text) } else { session.type(text) }
        text = ""
    }

    func setOpensAtLogin(_ on: Bool) {
        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        refresh()
    }

    /// The panel was opened.
    func refresh() {
        opensAtLogin = SMAppService.mainApp.status == .enabled
        session.retry()
    }
}
