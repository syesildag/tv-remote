// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SalonRemote",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SalonRemote", targets: ["SalonRemote"])],
    targets: [
        // The TV's protocol, pairing, connection and gestures. No windows.
        .target(name: "RemoteCore"),
        // The panel, the keyboard and the trackpad.
        .target(name: "RemoteUI", dependencies: ["RemoteCore"]),
        .executableTarget(name: "SalonRemote", dependencies: ["RemoteUI"]),
        // A simulated TV, for the tests and for trying the app without a TV.
        .target(name: "FakeTV", dependencies: ["RemoteCore"]),
        .executableTarget(name: "fake-tv", dependencies: ["FakeTV"]),
        // Draws the screens into pictures, for the README and to check translations.
        .executableTarget(name: "panel-shots", dependencies: ["RemoteUI", "FakeTV"]),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore", "FakeTV"]),
        .testTarget(name: "RemoteUITests", dependencies: ["RemoteUI", "FakeTV"]),
    ]
)
