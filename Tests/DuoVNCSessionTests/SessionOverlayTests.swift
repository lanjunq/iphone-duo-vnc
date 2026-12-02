import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore
import RFBMockServer
import DuoVNCKit

@Suite struct SessionOverlayTests {
    let info = ServerInfo(width: 320, height: 200, nativePixelFormat: .bgrx8888, name: "Example",
                          serverVersion: "003.889", securityType: 1, offeredSecurityTypes: [1])

    func overlay(_ state: SessionState, step: ConnectStep = .reaching, picture: PictureStatus = .shown,
                 onScreen: Bool = false, current: Bool = false, ready: Bool = false,
                 blankPending: Bool = false) -> SessionOverlay {
        SessionOverlay.make(state: state, step: step, picture: picture, pictureOnScreen: onScreen,
                            pictureCurrent: current, inputReady: ready, blankReconnectPending: blankPending)
    }

    @Test func firstConnectionCoversTheScreenStageByStage() {
        let reaching = overlay(.connecting(attempt: 0))
        #expect(reaching.placement == .cover)
        #expect(reaching.title == "Connecting")
        #expect(reaching.detail == nil)
        #expect(reaching.showsSpinner)
        #expect(reaching.offersClose && !reaching.offersRetry)
        #expect(!reaching.toolbarEnabled)
        #expect(reaching.appearanceDelay == SessionOverlay.quickConnectGrace)

        #expect(overlay(.idle).placement == .cover)
        #expect(overlay(.connecting(attempt: 0), step: .loggingIn).title == "Signing in")
        let loading = overlay(.connected(info))
        #expect(loading.placement == .cover)
        #expect(loading.title == "Loading the picture")
        #expect(!loading.toolbarEnabled)
    }

    @Test func preparingIsAHintOverTheLivePicture() {
        let preparing = overlay(.connected(info), onScreen: true, current: true, ready: false)
        #expect(preparing.placement == .hint)
        #expect(preparing.title == "Getting ready")
        #expect(preparing.toolbarEnabled)
        #expect(!preparing.offersClose)
        #expect(overlay(.connected(info), onScreen: true, current: true, ready: true) == .none)
    }

    @Test func reconnectKeepsTheLastPictureUnderACard() {
        let again = overlay(.connecting(attempt: 2), onScreen: true)
        #expect(again.placement == .card)
        #expect(again.title == "Connecting")
        #expect(again.detail == "Reconnect attempt 2")
        #expect(!again.toolbarEnabled)
        // Connected again but the new connection's frame is not drawn yet: still a card, not black.
        let reloading = overlay(.connected(info), onScreen: true, current: false)
        #expect(reloading.placement == .card)
        #expect(reloading.title == "Loading the picture")
        let waiting = overlay(.waitingToReconnect(attempt: 1, delay: 0.5, reason: "Connection lost"), onScreen: true)
        #expect(waiting.placement == .card)
        #expect(waiting.title == "Connection lost")
        #expect(waiting.detail == "Reconnecting in 1 s")
        #expect(waiting.offersRetry && waiting.offersClose)
        #expect(waiting.appearanceDelay == 0)
        #expect(overlay(.suspended, onScreen: true).title == "Paused")
    }

    @Test func connectedWithoutAPictureIsNeverSilent() {
        // Waiting for the first pixels: loading, as on any connection.
        let waiting = overlay(.connected(info), picture: .awaiting, onScreen: true)
        #expect(waiting.placement == .card && waiting.title == "Loading the picture" && !waiting.offersRetry)
        // Past the deadline: says so at once and offers a reconnect, over the last picture or not.
        let late = overlay(.connected(info), picture: .overdue, onScreen: true)
        #expect(late.placement == .card)
        #expect(late.title == "The picture hasn't appeared")
        #expect(late.offersRetry && late.offersClose && late.showsSpinner)
        #expect(late.appearanceDelay == 0)
        #expect(!late.toolbarEnabled)
        #expect(overlay(.connected(info), picture: .overdue).placement == .cover)
    }

    @Test func allBlackPictureSaysSoAndOffersAReload() {
        // While the session still opens a fresh connection by itself: it says it is fetching the picture.
        let pending = overlay(.connected(info), picture: .blank, onScreen: true, current: true, ready: true, blankPending: true)
        #expect(pending.placement == .hint)
        #expect(pending.title == "The Mac's screen is black")
        #expect(pending.detail == "Getting the picture again")
        #expect(pending.showsSpinner && !pending.offersReload)
        #expect(pending.toolbarEnabled)
        #expect(pending.appearanceDelay == SessionOverlay.blankPictureGrace)
        // After that: a tap on the hint reloads.
        let stuck = overlay(.connected(info), picture: .blank, onScreen: true, current: true, ready: true)
        #expect(stuck.placement == .hint)
        #expect(stuck.detail == "Tap here to reload the picture")
        #expect(stuck.offersReload && !stuck.showsSpinner)
        #expect(stuck.toolbarEnabled)
        // A black picture is reported before 准备中; a picture that is not black needs nothing.
        #expect(overlay(.connected(info), picture: .blank, onScreen: true, current: true, ready: false).title == "The Mac's screen is black")
        #expect(overlay(.connected(info), picture: .shown, onScreen: true, current: true, ready: false).title == "Getting ready")
        #expect(overlay(.connected(info), picture: .shown, onScreen: true, current: true, ready: true) == .none)
    }

    @Test func failureIsShownAtOnceWithRetryAndBack() {
        let failure = SessionFailure(kind: .authentication, message: "Login failed", error: nil)
        let cover = overlay(.failed(failure))
        #expect(cover.placement == .cover)
        #expect(cover.title == "Login failed")
        #expect(!cover.showsSpinner)
        #expect(cover.offersRetry && cover.offersClose)
        #expect(cover.appearanceDelay == 0)
        #expect(overlay(.failed(failure), onScreen: true).placement == .card)
        #expect(overlay(.waitingToReconnect(attempt: 1, delay: 3, reason: "The connection timed out")).placement == .cover)
    }
}

@MainActor
final class StepRecorder: SessionControllerDelegate {
    var log: [String] = []
    func session(_ session: SessionController, didChangeState state: SessionState) {
        switch state {
        case .connecting: log.append("connecting")
        case .connected: log.append("connected")
        default: log.append("other")
        }
    }
    func session(_ session: SessionController, didChangeConnectStep step: ConnectStep) {
        log.append(step == .loggingIn ? "loggingIn" : "reaching")
    }
    func session(_ session: SessionController, didUpdate framebuffer: Framebuffer, rects: [RFBRect]) {}
    func session(_ session: SessionController, didResizeToWidth width: Int, height: Int) {}
    func session(_ session: SessionController, didChangeCursor cursor: RFBCursor) {}
    func sessionDidRingBell(_ session: SessionController) {}
    func session(_ session: SessionController, didChangeModifiers latch: ModifierLatch) {}
    func session(_ session: SessionController, confirmNewHostKey fingerprint: String) async -> Bool { true }
    func session(_ session: SessionController, didPinHostKeyFor host: SavedHost) {}
}

@MainActor
@Suite(.serialized) struct ConnectStepTests {
    @Test func stepMovesToLoggingInOnceTheServerGreets() async {
        var config = smallMock(security: .vncPassword("secret"))
        config.stalls = MockStalls(beforeVersion: 0.2, beforeSecurityResult: 0.2)
        let c = SessionController(endpoint: .inProcess(config, credential: .vncPassword("secret")))
        let d = StepRecorder()
        c.delegate = d
        c.start()
        #expect(c.connectStep == .reaching)
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(c.connectStep == .reaching)
        #expect(await waitUntil { c.connectStep == .loggingIn })
        if case .connecting = c.state {} else { Issue.record("still connecting while logging in, got \(c.state)") }
        #expect(await waitUntil { c.state.isConnected })
        #expect(d.log == ["connecting", "loggingIn", "connected"])
        c.close()
    }

    @Test func eachAttemptStartsAtReaching() async {
        let c = SessionController(endpoint: .inProcess(smallMock(), credential: .none),
                                  reconnectPolicy: ReconnectPolicy(schedule: [0.05], maxAttempts: 5))
        let d = StepRecorder()
        c.delegate = d
        c.start()
        #expect(await waitUntil { c.state.isConnected })
        #expect(c.connectStep == .loggingIn)
        c.testInProcessServer?.disconnectAll()
        #expect(await waitUntil { d.log.filter { $0 == "connected" }.count == 2 })
        #expect(d.log.filter { $0 == "reaching" }.count == 1)
        #expect(d.log.filter { $0 == "loggingIn" }.count == 2)
        c.close()
    }
}

@Suite struct MockStallTests {
    @Test func stallsDelayTheGreetingAndTheFirstPicture() async throws {
        var config = MockServerConfiguration(width: 64, height: 48)
        config.stalls = MockStalls(beforeVersion: 0.15, beforeFirstUpdate: 0.25)
        let server = MockRFBServer(configuration: config)
        let (serverEnd, clientEnd) = PipeByteStream.makePair()
        Task.detached { await server.serve(stream: serverEnd) }
        let client = RFBClient(configuration: .standard(host: "example", credential: .none), stream: clientEnd)
        let started = Date()
        _ = try await client.connect()
        #expect(Date().timeIntervalSince(started) >= 0.14)
        let initAt = Date()
        for await event in client.events {
            if case .framebufferUpdated = event { break }
        }
        #expect(Date().timeIntervalSince(initAt) >= 0.2)
        client.disconnect()
    }
}

@Suite struct PictureDrawingTests {
    let info = ServerInfo(width: 320, height: 200, nativePixelFormat: .bgrx8888, name: "Example",
                          serverVersion: "003.889", securityType: 1, offeredSecurityTypes: [1])

    @Test func firstFrameIsAskedAboutOnceAndCountsAsFirst() {
        var d = PictureDrawing()
        d.stateChanged(.connecting(attempt: 0), connection: 1)
        d.stateChanged(.connected(info), connection: 1)
        let connection = d.frameArrived()
        #expect(connection != nil)
        #expect(d.frameArrived() == nil)                 // already asked
        #expect(!d.current && !d.onScreen)
        #expect(d.drawn(connection: connection!, isConnected: true) == .first)
        #expect(d.current && d.onScreen)
        #expect(d.frameArrived() == nil)                 // drawn: nothing more to learn
        #expect(d.drawn(connection: connection!, isConnected: true) == .ignored)
    }

    @Test func reconnectKeepsThePictureOnScreenButNotCurrent() {
        var d = PictureDrawing()
        d.stateChanged(.connecting(attempt: 0), connection: 1)
        d.stateChanged(.connected(info), connection: 1)
        _ = d.drawn(connection: d.frameArrived()!, isConnected: true)
        d.stateChanged(.suspended, connection: 2)        // suspending cancels connection 1
        #expect(d.onScreen && !d.current)
        d.stateChanged(.connecting(attempt: 0), connection: 3)
        d.stateChanged(.connected(info), connection: 3)
        #expect(d.drawn(connection: d.frameArrived()!, isConnected: true) == .again)
        #expect(d.onScreen && d.current)
    }

    @Test func lateReportOfAnEarlierConnectionIsIgnored() {
        var d = PictureDrawing()
        d.stateChanged(.connecting(attempt: 0), connection: 1)
        d.stateChanged(.connected(info), connection: 1)
        let old = d.frameArrived()!
        d.stateChanged(.connecting(attempt: 1), connection: 2)
        d.stateChanged(.connected(info), connection: 2)
        #expect(d.drawn(connection: old, isConnected: true) == .ignored)
        #expect(!d.current)
        // The new connection asks again.
        #expect(d.frameArrived() != nil)
    }

    @Test func drawnAfterTheConnectionDroppedIsIgnored() {
        var d = PictureDrawing()
        d.stateChanged(.connecting(attempt: 0), connection: 1)
        d.stateChanged(.connected(info), connection: 1)
        let connection = d.frameArrived()!
        #expect(d.drawn(connection: connection, isConnected: false) == .ignored)
        #expect(!d.onScreen)
    }
}

@Suite struct SessionFailureTextTests {
    @Test func aTransientFailureSaysTheReconnectsGaveUp() {
        let lost = SessionErrorDescription.describe(.connectionClosed)
        #expect(lost.afterReconnectsGaveUp().message == "Connection lost. Several reconnects failed. Tap “Retry” later.")
        #expect(lost.afterReconnectsGaveUp().kind == .transient)
    }

    @Test func otherFailuresAreUnchanged() {
        let refused = SessionErrorDescription.describe(.authenticationFailed(nil))
        #expect(refused.kind != .transient)
        #expect(refused.afterReconnectsGaveUp() == refused)
    }
}
