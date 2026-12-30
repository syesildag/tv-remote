import AppKit
import FakeTV
@testable import RemoteCore
@testable import RemoteUI

// `tools/shots.sh` puts the translations next to this program. The window is never shown.
let folder = URL(filePath: CommandLine.arguments[1])
let data = FileManager.default.temporaryDirectory.appending(path: "salon-shots-\(getpid())")
let settings = UserDefaults(suiteName: "salon-shots-\(getpid())")!
defer {
    settings.removePersistentDomain(forName: "salon-shots-\(getpid())")
    try? FileManager.default.removeItem(at: data)
}
_ = NSApplication.shared
let tv = try FakeTV()
let model = try Model(folder: data, settings: settings)
let panel = Panel(model)

@MainActor func wait(_ done: () -> Bool) async throws {
    for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(25)) }
    precondition(done(), "the simulated TV did not answer")
}

@MainActor func shot(_ name: String) async throws {
    try await Task.sleep(for: .milliseconds(250))
    let view = panel.contentView!
    panel.setContentSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let size = view.bounds.size
    let picture = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    picture.size = size
    view.cacheDisplay(in: view.bounds, to: picture)
    try picture.representation(using: .png, properties: [:])!.write(to: folder.appending(path: "\(name).png"))
}

try await shot("choose")
model.pair(host: "127.0.0.1:\(tv.port)")
try await wait { tv.code != nil && model.pairingStep == .code("127.0.0.1", wrong: false) }
model.enter(code: tv.code!.first == "0" ? "111111" : "000000")
try await wait { model.pairingStep == .code("127.0.0.1", wrong: true) }
try await shot("code")
model.enter(code: tv.code!)
try await wait { model.session.status == .connected && model.session.volume != nil }
try await shot("touchpad")
model.showsArrows = true
model.text = "arte.tv"
try await shot("arrows")
model.text = ""
model.screen = .shortcuts
try await shot("shortcuts")
model.screen = .help
try await shot("help")
model.screen = .remote
model.showsArrows = false
tv.forgetEverybody()
tv.dropConnections()
try await wait { model.session.status == .failed(.refused) }
try await shot("refused")
