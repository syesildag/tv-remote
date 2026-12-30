import Foundation
import Network
import Observation

/// Looks for TVs on the local network.
@MainActor @Observable
public final class Discovery {
    /// The names of the TVs that were found.
    public private(set) var names: [String] = []
    public private(set) var isAllowed = true
    @ObservationIgnored private var browser: NWBrowser?
    nonisolated static let type = "_androidtvremote2._tcp"

    public init() {}

    public func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: Self.type, domain: "local."), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { name } else { nil }
            }
            Task { @MainActor in self?.names = Array(Set(names)).sorted() }
        }
        browser.stateUpdateHandler = { [weak self] state in
            let denied = if case .waiting(.dns(let code)) = state { code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) } else { false }
            Task { @MainActor in self?.isAllowed = !denied }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        names = []
    }

    /// The present address of the TV with this name.
    public nonisolated static func find(_ name: String) async -> Address? {
        let connection = NWConnection(to: .service(name: name, type: type, domain: "local.", interface: nil), using: .tcp)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                let queue = DispatchQueue(label: "find")
                nonisolated(unsafe) var waiting: CheckedContinuation<Address?, Never>? = answer // only used on the queue
                @Sendable func finish(_ address: Address?) {
                    waiting?.resume(returning: address)
                    waiting = nil
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        guard case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint else { return finish(nil) }
                        // An IPv4 address comes as "192.168.1.20%en0", which fails when the TV is this Mac or after changing to a cable.
                        let isOld = if case .ipv4 = host { true } else { false }
                        finish(Address(host: isOld ? String("\(host)".prefix { $0 != "%" }) : "\(host)", port: port.rawValue))
                    case .failed, .cancelled: finish(nil)
                    default: break
                    }
                }
                queue.asyncAfter(deadline: .now() + 5) { finish(nil) }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }
}
