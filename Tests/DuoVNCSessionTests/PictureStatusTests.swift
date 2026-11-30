import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore
import RFBMockServer
import DuoVNCKit

/// The full update requests (non-incremental) the server received.
func fullRequests(_ server: MockRFBServer?) -> Int {
    (server?.receivedEvents ?? []).filter { e in
        if case .updateRequest(incremental: false, _) = e { return true }
        return false
    }.count
}

/// A server that does not greet as macOS Screen Sharing, so the client writes SetPixelFormat and
/// SetEncodings after ServerInit; with `blackAfterIdle` its cold connections stay black, as a macOS
/// server's do when it reads the setup too late.
let lateSetupServer = "RFB 003.008\n"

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

    @Test func blackPictureThatStaysBlackGetsOneFreshConnectionThenAFullRequest() async {
        // A display that really is black (asleep): one fresh connection, then only full requests.
        var config = smallMock()
        config.sceneFactory = { _, _ in BlackMockScene() }
        let (c, d) = make(config)
        c.blankDeadline = 0.15
        c.start()
        #expect(await waitUntil { c.picture == .blank })
        #expect(d.updates > 0)
        #expect(await waitUntil { c.testInProcessServer?.connectionsServed == 2 })
        #expect(!c.blankReconnectAvailable)
        #expect(await waitUntil { c.state.isConnected && c.picture == .blank })
        #expect(await waitUntil { fullRequests(c.testInProcessServer) >= 3 })   // one per connection, then the repeat
        #expect(await waitUntil { c.isInputReady })    // a black screen is still a picture
        try? await Task.sleep(nanoseconds: 400_000_000)
        #expect(c.testInProcessServer?.connectionsServed == 2)    // no reconnect loop
        #expect(c.picture == .blank)
        c.close()
    }

    /// The root cause on macOS Screen Sharing: a freshly started server only captures the screen for a
    /// connection whose SetEncodings it already read; this client writes it together with ClientInit,
    /// so the first connection after a quiet spell shows the real picture, with no second connection.
    @Test func appleServerShowsTheRealPictureOnTheFirstConnection() async {
        var config = smallMock()                        // greets as macOS Screen Sharing
        config.blackAfterIdle = 60
        let (c, d) = make(config)
        c.blankDeadline = 0.15
        c.start()
        #expect(await waitUntil { c.picture == .shown })
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(c.picture == .shown)
        #expect(c.testInProcessServer?.connectionsServed == 1)
        #expect(d.lastFramebuffer.map { !$0.looksBlack() } == true)
        c.close()
    }

    /// The black screen seen on the phone: the server hands the first connection a black picture and
    /// never sends the real one on it, not even for a full request; a new connection gets it. Failed
    /// before the session opened a fresh connection for a picture that stays black.
    @Test func blackFirstConnectionRecoversWithAFreshConnection() async {
        var config = smallMock()
        config.blackAfterIdle = 60
        config.versionLine = lateSetupServer          // the fallback: the setup still comes after ServerInit
        let (c, d) = make(config)
        c.blankDeadline = 0.15
        c.start()
        #expect(await waitUntil { c.picture == .blank })
        #expect(await waitUntil { c.picture == .shown })
        #expect(c.testInProcessServer?.connectionsServed == 2)
        #expect(d.lastFramebuffer.map { !$0.looksBlack() } == true)
        c.close()
    }

    /// The same after a return from the background: the server has been quiet for a while.
    @Test func blackPictureAfterTheBackgroundRecoversToo() async {
        var config = smallMock()
        config.blackAfterIdle = 0.3
        config.versionLine = lateSetupServer
        let (c, _) = make(config)
        c.blankDeadline = 0.15
        c.start()
        #expect(await waitUntil { c.picture == .shown })     // after one fresh connection
        #expect(c.testInProcessServer?.connectionsServed == 2)
        c.suspend()
        try? await Task.sleep(nanoseconds: 500_000_000)
        c.resume()
        #expect(c.blankReconnectAvailable)
        #expect(await waitUntil { c.picture == .blank })
        #expect(await waitUntil { c.picture == .shown })
        #expect(c.testInProcessServer?.connectionsServed == 4)
        c.close()
    }

    @Test func reloadOpensAFreshConnectionForABlackPicture() async {
        var config = smallMock()
        config.blackAfterIdle = 60
        config.versionLine = lateSetupServer          // the fallback: the setup still comes after ServerInit
        let (c, _) = make(config)
        c.blankDeadline = 60                           // only the user's reload helps
        c.start()
        #expect(await waitUntil { c.state.isConnected && c.picture == .blank })
        c.reloadPicture()
        #expect(await waitUntil { c.picture == .shown })
        #expect(c.testInProcessServer?.connectionsServed == 2)
        // A shown picture is only asked for again, on the same connection.
        let before = fullRequests(c.testInProcessServer)
        c.reloadPicture()
        #expect(await waitUntil { fullRequests(c.testInProcessServer) > before })
        #expect(c.testInProcessServer?.connectionsServed == 2)
        c.close()
    }

    @Test func diagnosticsTraceTheBlackFirstConnection() async {
        var config = smallMock()
        config.blackAfterIdle = 60
        config.versionLine = lateSetupServer          // the fallback: the setup still comes after ServerInit
        let (c, _) = make(config)
        let log = DiagnosticsLog(url: nil)
        c.diagnostics = log
        c.blankDeadline = 0.15
        c.start()
        #expect(await waitUntil { c.picture == .shown })
        c.close()
        log.flush()
        let text = log.contents.joined(separator: "\n")
        #expect(text.contains("c1 connecting attempt=0 cause=start"))
        #expect(text.contains("c1 picture blank"))
        #expect(text.contains("c1 ended cause=replaced"))
        #expect(text.contains("c2 connecting attempt=0 cause=blank-picture"))
        #expect(text.contains("c2 picture shown"))
        #expect(text.contains("c2 ended cause=closed"))
        #expect(text.contains("c1 update #1 pixels="))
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
