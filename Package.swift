// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DuoVNC",
    // Interface text is written in English; Chinese comes from the String Catalogs of DuoVNCKit and
    // DuoVNCSession (the only targets with interface text, spec/README.md).
    defaultLocalization: "en",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        // What the iOS app links: RFBCore (client + security + decoders, re-exported), the mock server
        // for demo mode, and the pure app logic.
        .library(name: "RFBCore", targets: ["RFBCore"]),
        .library(name: "RFBMockServer", targets: ["RFBMockServer"]),
        // macOS Screen Sharing's sound (offers, SRTP, AAC-ELD); used by DuoVNCSession and the spike tools.
        .library(name: "RFBMedia", targets: ["RFBMedia"]),
        .library(name: "DuoVNCKit", targets: ["DuoVNCKit"]),
        // UIKit-free session logic of the app (connection lifecycle, reconnect, TOFU, typing).
        .library(name: "DuoVNCSession", targets: ["DuoVNCSession"]),
        .executable(name: "rfbprobe", targets: ["rfbprobe"]),
        // Standalone demo-desktop mock server that logs client input as JSONL, plus checks over the log.
        .executable(name: "rfbmock", targets: ["rfbmock"]),
    ],
    targets: [
        .target(name: "RFBBase", linkerSettings: [.linkedLibrary("z")]),
        .target(name: "RFBSecurity", dependencies: ["RFBBase"]),
        .target(name: "RFBDecoders", dependencies: ["RFBBase"], linkerSettings: [.linkedLibrary("z")]),
        .target(name: "RFBClient", dependencies: ["RFBBase"]),
        .target(name: "RFBMockServer", dependencies: ["RFBBase", "RFBMedia"], linkerSettings: [.linkedLibrary("z")]),
        .target(name: "RFBCore", dependencies: ["RFBBase", "RFBSecurity", "RFBDecoders", "RFBClient"]),
        // macOS Screen Sharing's media path (High Performance mode): offers, SRTP, AAC-ELD. Sound only.
        .target(name: "RFBMedia", linkerSettings: [.linkedLibrary("z")]),
        .target(name: "DuoVNCKit", resources: [.process("Localizable.xcstrings")]),
        .target(name: "DuoVNCSession", dependencies: ["RFBCore", "RFBMedia", "RFBMockServer", "DuoVNCKit"],
                resources: [.process("Localizable.xcstrings")]),
        .executableTarget(name: "rfbprobe", dependencies: ["RFBCore", "RFBMockServer"], linkerSettings: [.linkedLibrary("z")]),
        .target(name: "RFBMockOracle", dependencies: ["RFBMockServer"]),
        .executableTarget(name: "rfbmock", dependencies: ["RFBMockServer", "RFBMockOracle"]),
        .testTarget(name: "RFBBaseTests", dependencies: ["RFBBase"]),
        .testTarget(name: "RFBSecurityTests", dependencies: ["RFBSecurity"]),
        .testTarget(name: "RFBDecodersTests", dependencies: ["RFBDecoders"]),
        .testTarget(name: "RFBClientTests", dependencies: ["RFBClient"]),
        .testTarget(name: "RFBMediaTests", dependencies: ["RFBMedia"]),
        .testTarget(name: "RFBMockServerTests", dependencies: ["RFBMockServer"]),
        .testTarget(name: "RFBMockOracleTests", dependencies: ["RFBMockOracle", "RFBMockServer", "RFBCore"]),
        .testTarget(name: "DuoVNCKitTests", dependencies: ["DuoVNCKit"]),
        .testTarget(name: "DuoVNCSessionTests", dependencies: ["DuoVNCSession", "RFBCore", "RFBMedia", "RFBMockServer", "DuoVNCKit"]),
        .testTarget(name: "RFBCoreTests", dependencies: ["RFBCore", "RFBMedia", "RFBMockServer"]),
    ],
    swiftLanguageModes: [.v5]
)
