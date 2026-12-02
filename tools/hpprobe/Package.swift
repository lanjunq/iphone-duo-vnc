// swift-tools-version: 6.0
// High Performance screen sharing spike: SRP login, the AES-CBC record layer, MediaStreamOptions,
// SRTP and AAC-ELD, checked against a real macOS server over loopback. Not part of the app.
import PackageDescription
let package = Package(
    name: "hpprobe",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "DuoVNC", path: "../..")],
    targets: [
        .target(name: "HPCore"),
        .executableTarget(name: "hpprobe", dependencies: ["HPCore"]),
        // The app's own sound code (RFBClient's encrypted session, RFBMedia) against a real Mac.
        .executableTarget(name: "soundcheck", dependencies: [
            .product(name: "RFBCore", package: "DuoVNC"),
            .product(name: "RFBMedia", package: "DuoVNC"),
        ]),
        .testTarget(name: "HPCoreTests", dependencies: ["HPCore"]),
    ],
    swiftLanguageModes: [.v5]
)
