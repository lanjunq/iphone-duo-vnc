import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore
import RFBMockServer
import DuoVNCKit

@MainActor
final class PreviewRecorder: SessionControllerDelegate {
    var previews: [DesktopPreview] = []
    var updates = 0
    func session(_ session: SessionController, didChangeState state: SessionState) {}
    func session(_ session: SessionController, didUpdate framebuffer: Framebuffer, rects: [RFBRect]) { updates += 1 }
    func session(_ session: SessionController, didResizeToWidth width: Int, height: Int) {}
    func session(_ session: SessionController, didChangeCursor cursor: RFBCursor) {}
    func sessionDidRingBell(_ session: SessionController) {}
    func session(_ session: SessionController, didReceiveClipboard text: String) {}
    func session(_ session: SessionController, didChangeModifiers latch: ModifierLatch) {}
    func session(_ session: SessionController, confirmNewHostKey fingerprint: String) async -> Bool { true }
    func session(_ session: SessionController, didPinHostKeyFor host: SavedHost) {}
    func session(_ session: SessionController, didCapturePreview preview: DesktopPreview) { previews.append(preview) }
}

/// The preview is the last real picture of a connection that ends: closed, suspended or lost.
@MainActor
@Suite(.serialized) struct PreviewCaptureTests {
    func make(_ config: MockServerConfiguration = smallMock(), captures: Bool = true) -> (SessionController, PreviewRecorder) {
        let c = SessionController(endpoint: .inProcess(config, credential: .none),
                                  reconnectPolicy: ReconnectPolicy(schedule: [0.05], maxAttempts: 5))
        c.capturesPreview = captures
        let d = PreviewRecorder()
        c.delegate = d
        return (c, d)
    }

    @Test func closingHandsOverTheShrunkPicture() async throws {
        let (c, d) = make()
        c.start()
        #expect(await waitUntil { c.picture == .shown })
        #expect(d.previews.isEmpty)                    // nothing while the connection lives
        c.close()
        #expect(d.previews.count == 1)
        let p = try #require(d.previews.first)
        #expect(p.width == 320 && p.height == 200)     // the 320 x 200 mock screen is not enlarged
        c.close()
        #expect(d.previews.count == 1)                 // closing again offers nothing new
    }

    @Test func suspendingAndLosingTheConnectionCapture() async {
        let (c, d) = make()
        c.start()
        #expect(await waitUntil { c.picture == .shown })
        c.suspend()
        #expect(d.previews.count == 1)
        c.resume()
        #expect(await waitUntil { c.state.isConnected && c.picture == .shown })
        c.testInProcessServer?.disconnectAll()
        #expect(await waitUntil { d.previews.count == 2 })
        #expect(await waitUntil { c.state.isConnected && c.picture == .shown })
        c.close()
        #expect(d.previews.count == 3)
    }

    @Test func nothingWhenTurnedOffOrBlack() async {
        let (off, d1) = make(captures: false)
        off.start()
        #expect(await waitUntil { off.picture == .shown })
        off.close()
        #expect(d1.previews.isEmpty)

        var black = smallMock()
        black.sceneFactory = { _, _ in BlackMockScene() }
        let (c, d2) = make(black)
        c.start()
        #expect(await waitUntil { c.picture == .blank })
        c.close()
        #expect(d2.previews.isEmpty)
    }
}
