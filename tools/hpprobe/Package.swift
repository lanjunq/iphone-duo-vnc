// swift-tools-version: 6.0
// High Performance screen sharing spike: SRP login, the AES-CBC record layer, MediaStreamOptions,
// SRTP and AAC-ELD, checked against a real macOS server over loopback. Not part of the app.
import PackageDescription
let package = Package(
    name: "hpprobe",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "HPCore"),
        .executableTarget(name: "hpprobe", dependencies: ["HPCore"]),
        .testTarget(name: "HPCoreTests", dependencies: ["HPCore"]),
    ],
    swiftLanguageModes: [.v5]
)
