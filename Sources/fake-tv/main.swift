import FakeTV
import Foundation

// A TV to try the app with: `swift run fake-tv`, then choose "Fake TV" in the app.
let folder = FileManager.default.temporaryDirectory.appending(path: "salon-fake-tv")
let tv = try FakeTV(port: 7466, name: "Fake TV", folder: folder)
print("The simulated TV listens on port \(tv.port). Type: app NAME, field LABEL, volume N, on, off, drop")
DispatchQueue.global().async {
    while let line = readLine() {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "app": tv.show(app: parts.last ?? "")
        case "field": tv.show(field: parts.last ?? "")
        case "volume": tv.set(volume: Int(parts.last ?? "") ?? 0)
        case "on": tv.set(on: true)
        case "off": tv.set(on: false)
        case "drop": tv.dropConnections()
        default: break
        }
    }
}
dispatchMain()
