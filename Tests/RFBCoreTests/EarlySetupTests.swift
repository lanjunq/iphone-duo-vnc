import Foundation
import Testing
@testable import RFBCore
import RFBMockServer

/// SetPixelFormat and SetEncodings written together with ClientInit (`RFBClientConfiguration.earlySetup`).
/// macOS Screen Sharing, freshly started, only starts screen capture for a connection whose
/// SetEncodings it has already read when the screen buffer becomes ready; the mock's
/// `blackAfterIdle` models that as "black unless the setup came with ClientInit".
@Suite struct EarlySetupTests {
    static let apple = "RFB 003.889\n"

    func coldServer(version: String) -> MockServerConfiguration {
        var config = MockServerConfiguration(width: 96, height: 64, versionLine: version)
        config.blackAfterIdle = 60                      // the server's first connection is cold
        return config
    }

    func firstPictureLooksBlack(_ s: PipeSession) async throws -> Bool {
        _ = try await s.connectAndWaitForFirstFrame()
        return s.client.framebuffer.looksBlack()
    }

    @Test func appleServerGetsTheSetupWithClientInit() async throws {
        let s = PipeSession.make(server: coldServer(version: Self.apple))
        #expect(try await firstPictureLooksBlack(s) == false)
        await s.close()
    }

    @Test func otherServersGetItAfterServerInitByDefault() async throws {
        let s = PipeSession.make(server: coldServer(version: "RFB 003.008\n"))
        #expect(try await firstPictureLooksBlack(s) == true)
        await s.close()
    }

    @Test func neverReproducesTheBlackFirstPicture() async throws {
        let s = PipeSession.make(server: coldServer(version: Self.apple)) { $0.earlySetup = .never }
        #expect(try await firstPictureLooksBlack(s) == true)
        await s.close()
    }

    @Test func alwaysSendsItEarlyToAnyServer() async throws {
        let s = PipeSession.make(server: coldServer(version: "RFB 003.008\n")) { $0.earlySetup = .always }
        #expect(try await firstPictureLooksBlack(s) == false)
        await s.close()
    }

    /// The server still sees the usual order: ClientInit, SetPixelFormat, SetEncodings, then the
    /// first (full) update request, and the session works as before.
    @Test func earlySetupKeepsTheMessageOrder() async throws {
        let s = PipeSession.make(server: MockServerConfiguration(width: 96, height: 64, versionLine: Self.apple))
        _ = try await s.connectAndWaitForFirstFrame()
        let kinds: [String] = s.server.receivedEvents.compactMap { e in
            switch e {
            case .clientInit: return "init"
            case .setPixelFormat: return "format"
            case .setEncodings(let list): return list.isEmpty ? "no encodings" : "encodings"
            case .updateRequest(let incremental, _): return incremental ? "incremental" : "full"
            default: return nil
            }
        }
        #expect(Array(kinds.prefix(4)) == ["init", "format", "encodings", "full"])
        await s.close()
    }
}
