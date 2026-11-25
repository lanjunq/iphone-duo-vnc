import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore
import RFBMockServer
import DuoVNCKit

/// A desktop that is entirely black (a sleeping display).
final class BlackScene: MockScene {
    func render(into framebuffer: Framebuffer) {}
}

/// The full update requests (non-incremental) the server received.
func fullRequests(_ server: MockRFBServer?) -> Int {
    (server?.receivedEvents ?? []).filter { e in
        if case .updateRequest(incremental: false, _) = e { return true }
        return false
    }.count
}

/// The black-screen bug: a connection must not count as showing a picture until pixels arrived,
/// and must not stay silently without one.
@MainActor
@Suite(.serialized) struct PictureStatusTests {
    func make(_ config: MockServerConfiguration, deadline: TimeInterval = 5) -> (SessionController, RecordingDelegate) {
        let c = SessionController(endpoint: .inProcess(config, credential: .none),
                                  reconnectPolicy: ReconnectPolicy(schedule: [0.05], maxAttempts: 5))
        c.pictureDeadline = deadline
        let d = RecordingDelegate()
        c.delegate = d
        return (c, d)
    }

    @Test func cursorOnlyAnswerIsNotAPicture() async {
        var config = smallMock()
        config.cursorBeforePicture = true
        let (c, d) = make(config, deadline: 60)        // the client alone must recover, not the deadline
        c.start()
        #expect(await waitUntil { c.picture == .shown })
        #expect(d.cursors > 0)
        #expect(d.updates > 0 && d.emptyUpdates == 0)  // the cursor-only update never reached the screen
        #expect(fullRequests(c.testInProcessServer) >= 2)  // the full request was repeated
        #expect(d.lastFramebuffer.map { !$0.looksBlack() } == true)
        #expect(c.isInputReady)
        c.close()
    }

    @Test func noPictureInTimeIsOverdueAndAsksAgain() async {
        var config = smallMock()
        config.stalls = MockStalls(beforeFirstUpdate: 0.6)
        let (c, d) = make(config, deadline: 0.15)
        c.start()
        #expect(await waitUntil { c.picture == .overdue })
        #expect(c.state.isConnected)
        #expect(!c.isInputReady)                       // input still waits for a picture
        #expect(await waitUntil { c.picture == .shown })
        #expect(d.pictures == [.overdue, .shown])
        #expect(fullRequests(c.testInProcessServer) >= 2)
        c.close()
    }

    @Test func allBlackPictureIsBlankAndAskedForAgain() async {
        var config = smallMock()
        config.sceneFactory = { _, _ in BlackScene() }
        let (c, d) = make(config, deadline: 0.15)
        c.start()
        #expect(await waitUntil { c.picture == .blank })
        #expect(d.updates > 0)
        #expect(await waitUntil { c.isInputReady })    // a black screen is still a picture
        #expect(await waitUntil { fullRequests(c.testInProcessServer) >= 2 })
        #expect(c.picture == .blank)
        c.close()
    }

    @Test func eachConnectionStartsWithoutAPicture() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { c.picture == .shown })
        c.suspend()
        c.resume()
        #expect(c.picture == .awaiting)
        #expect(await waitUntil { c.state.isConnected && c.picture == .shown })
        #expect(d.pictures == [.shown, .awaiting, .shown])
        c.close()
    }
}
