// swift-tools-version: 6.0
// High Performance screen sharing probes for macOS only (not part of the app). hpprobe drives the
// protocol by hand (SRP login, raw messages) and compares the app's offers with the ones the Mac's own
// AVConference (a private framework, loaded only in this macOS probe) makes; soundcheck runs the
// app's sound code against a real Mac. The record layer, SRTP, AAC-ELD and the offers come from the
// main package (RFBBase, RFBMedia); HPCore keeps only what the app does not use (SRP).
import PackageDescription
let package = Package(
    name: "hpprobe",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "DuoVNC", path: "../..")],
    targets: [
        .target(name: "HPCore"),
        .executableTarget(name: "hpprobe", dependencies: [
            "HPCore",
            .product(name: "RFBCore", package: "DuoVNC"),
            .product(name: "RFBMedia", package: "DuoVNC"),
        ]),
        // The app's own sound code (RFBClient's encrypted session, RFBMedia) against a real Mac.
        .executableTarget(name: "soundcheck", dependencies: [
            .product(name: "RFBCore", package: "DuoVNC"),
            .product(name: "RFBMedia", package: "DuoVNC"),
        ]),
        .testTarget(name: "HPCoreTests", dependencies: ["HPCore"]),
    ],
    swiftLanguageModes: [.v5]
)
