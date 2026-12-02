import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore
import RFBMockServer
import DuoVNCKit

@MainActor
final class RecordingDelegate: SessionControllerDelegate {
    var states: [SessionState] = []
    var updates = 0
    var lastFramebuffer: Framebuffer?
    var sizes: [String] = []
    var cursors = 0
    var bells = 0
    var modifierChanges = 0
    var confirmAnswer = true
    var confirmations: [String] = []
    var pinned: [SavedHost] = []
    var emptyUpdates = 0
    var pictures: [PictureStatus] = []

    func session(_ session: SessionController, didChangeState state: SessionState) { states.append(state) }
    func session(_ session: SessionController, didUpdate framebuffer: Framebuffer, rects: [RFBRect]) {
        updates += 1
        if rects.isEmpty { emptyUpdates += 1 }
        lastFramebuffer = framebuffer
    }
    func session(_ session: SessionController, didChangePicture picture: PictureStatus) { pictures.append(picture) }
    func session(_ session: SessionController, didResizeToWidth width: Int, height: Int) { sizes.append("\(width)x\(height)") }
    func session(_ session: SessionController, didChangeCursor cursor: RFBCursor) { cursors += 1 }
    func sessionDidRingBell(_ session: SessionController) { bells += 1 }
    func session(_ session: SessionController, didChangeModifiers latch: ModifierLatch) { modifierChanges += 1 }
    func session(_ session: SessionController, confirmNewHostKey fingerprint: String) async -> Bool {
        confirmations.append(fingerprint)
        return confirmAnswer
    }
    func session(_ session: SessionController, didPinHostKeyFor host: SavedHost) { pinned.append(host) }
}

@MainActor
func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

/// Mock server with recording on and a small screen so tests are fast.
func smallMock(security: MockSecurity = .none) -> MockServerConfiguration {
    MockServerConfiguration(width: 320, height: 200, versionLine: "RFB 003.889\n", security: security)
}

/// The in-process server a controller created (via its first connection's events).
@MainActor
func keyEvents(_ server: MockRFBServer) -> [KeyEvent] {
    server.receivedEvents.compactMap { e -> KeyEvent? in
        if case .key(let k, let d) = e { return KeyEvent(keysym: k, down: d) }
        return nil
    }
}

@MainActor
@Suite(.serialized) struct SessionControllerTests {
    /// Builds a controller around a server the test can inspect.
    func make(_ config: MockServerConfiguration, credential: RFBCredential = .none,
              policy: ReconnectPolicy = ReconnectPolicy(schedule: [0.05], maxAttempts: 5))
        -> (SessionController, RecordingDelegate) {
        let c = SessionController(endpoint: .inProcess(config, credential: credential), reconnectPolicy: policy)
        let d = RecordingDelegate()
        c.delegate = d
        return (c, d)
    }

    func server(of c: SessionController) -> MockRFBServer? { c.testInProcessServer }

    @Test func connectsAndDeliversFrames() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        #expect(c.state.isConnected)
        #expect(d.sizes.first == "320x200")
        #expect(d.lastFramebuffer?.width == 320)
        #expect(d.states.first == .connecting(attempt: 0))
        if case .connected(let info) = c.state { #expect(info.serverVersion.contains("003.889")) }
        c.close()
        #expect(c.state == .closed)
        #expect(c.client == nil)
    }

    @Test func statsAreRecordedOnlyWhileEnabled() async {
        let (c, d) = make(smallMock())
        #expect(c.statsSummary() == nil)
        c.setStatsEnabled(true)
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        #expect(await waitUntil { (c.statsSummary()?.bytesPerSecond ?? 0) > 0 })
        let s = c.statsSummary()
        #expect(s?.remoteWidth == 320 && s?.remoteHeight == 200)
        #expect((s?.bytesPerSecond ?? 0) > 0)
        #expect(s?.decode != nil && s?.encoding != nil)
        // The updates handed to the screen carry the same numbers as the client's timings: a frame
        // showing the latest one draws them.
        let shown = c.stats?.shown
        #expect(shown?.connection == c.connectionID && (shown?.sequence ?? 0) >= 1)
        let now = PerfClock.now()
        c.stats?.frameDrawn(completedAt: now + 0.001, shown: shown)
        #expect(c.statsSummary()?.draw != nil)
        c.setStatsEnabled(false)
        #expect(c.stats == nil && c.statsSummary() == nil)
        c.close()
    }

    @Test func demoEndpointIs4K() async {
        let c = SessionController(endpoint: .demo)
        let d = RecordingDelegate()
        c.delegate = d
        c.start()
        #expect(await waitUntil(20) { d.updates > 0 })
        #expect(d.sizes.first == "3840x2160")
        #expect(SessionEndpoint.demo.isDemo)
        c.close()
    }

    @Test func inputWaitsForTheWarmupThenArrivesInOrder() async {
        // macOS drops input sent in the first ~2 s after connect; the controller must hold it.
        let (c, d) = make(smallMock())
        c.inputWarmup = 0.6
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        #expect(!c.isInputReady)
        c.typeText("Ab")
        c.apply([.sendPointer(x: 7, y: 9, buttons: [])])
        let s = server(of: c)!
        try? await Task.sleep(nanoseconds: 250_000_000)
        #expect(keyEvents(s).isEmpty)                 // still inside the warm-up: nothing was sent
        #expect(c.pacer.pendingCount == 5)
        #expect(await waitUntil { c.isInputReady })
        #expect(await waitUntil { keyEvents(s).count == 4 })
        #expect(keyEvents(s) == [KeyEvent(keysym: 0x41, down: true), KeyEvent(keysym: 0x41, down: false),
                                 KeyEvent(keysym: 0x62, down: true), KeyEvent(keysym: 0x62, down: false)])
        c.close()
        #expect(!c.isInputReady)
    }

    @Test func queuedInputIsDroppedWhenTheConnectionGoesAway() async {
        let (c, d) = make(smallMock())
        c.inputWarmup = 30
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        #expect(c.typeEntry("hunter2", thenReturn: true))
        #expect(c.pacer.pendingCount == 16)
        c.suspend()
        #expect(c.pacer.pendingCount == 0)            // a password is never replayed into the next session
        c.close()
    }

    @Test func pointerActionsReachServer() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        c.apply([.sendPointer(x: 10, y: 20, buttons: [.left]), .sendPointer(x: 10, y: 20, buttons: []),
                 .loupe(visible: true), .sendScroll(x: 5, y: 6, deltaX: 0, deltaY: 2, buttons: [])])
        let s = server(of: c)!
        #expect(await waitUntil {
            s.receivedEvents.filter { if case .pointer = $0 { return true } else { return false } }.count >= 6
        })
        let pointers = s.receivedEvents.compactMap { e -> String? in
            if case .pointer(let x, let y, let b) = e { return "\(x),\(y),\(b.rawValue)" }
            return nil
        }
        #expect(pointers == ["10,20,1", "10,20,0", "5,6,16", "5,6,0", "5,6,16", "5,6,0"])
        c.close()
    }

    @Test func typingUsesLatchedModifiersOnce() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        c.tapModifier(.command)                       // one-shot ⌘
        #expect(c.modifiers.state(of: .command) == .oneShot)
        c.typeText("ca")
        #expect(c.modifiers.state(of: .command) == .off)
        c.press(.returnKey)
        let s = server(of: c)!
        #expect(await waitUntil { keyEvents(s).count >= 8 })
        let cmd: UInt32 = 0xffeb
        #expect(keyEvents(s) == [
            KeyEvent(keysym: cmd, down: true), KeyEvent(keysym: 0x63, down: true), KeyEvent(keysym: 0x63, down: false),
            KeyEvent(keysym: cmd, down: false),
            KeyEvent(keysym: 0x61, down: true), KeyEvent(keysym: 0x61, down: false),
            KeyEvent(keysym: 0xff0d, down: true), KeyEvent(keysym: 0xff0d, down: false),
        ])
        #expect(d.modifierChanges >= 2)
        c.close()
    }

    @Test func secretIgnoresModifiersAndAppendsReturn() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        c.tapModifier(.control)
        c.tapModifier(.control)                       // locked ⌃
        #expect(c.typeEntry("P1", thenReturn: true))
        let s = server(of: c)!
        #expect(await waitUntil { keyEvents(s).count >= 6 })
        #expect(keyEvents(s) == [
            KeyEvent(keysym: 0x50, down: true), KeyEvent(keysym: 0x50, down: false),
            KeyEvent(keysym: 0x31, down: true), KeyEvent(keysym: 0x31, down: false),
            KeyEvent(keysym: 0xff0d, down: true), KeyEvent(keysym: 0xff0d, down: false),
        ])
        #expect(c.modifiers.state(of: .control) == .locked)   // untouched by the secret
        // Nothing went to the clipboard.
        #expect(!s.receivedEvents.contains { if case .cutText = $0 { return true } else { return false } })
        c.close()
    }

    @Test func dictationArrivesInOrderAsKeys() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        #expect(c.typeEntry("a中\n😀", thenReturn: true))
        let s = server(of: c)!
        let expected: [KeyEvent] = [0x61, 0x0100_4e2d, 0xff0d, 0x0100_d83d, 0x0100_de00, 0xff0d].flatMap { k in
            [KeyEvent(keysym: k, down: true), KeyEvent(keysym: k, down: false)]
        }
        #expect(await waitUntil { keyEvents(s).count >= expected.count })
        #expect(keyEvents(s) == expected)
        #expect(!s.receivedEvents.contains { if case .cutText = $0 { return true } else { return false } })
        c.close()
    }

    @Test func inputDroppedWhileNotConnected() async {
        let (c, _) = make(smallMock())
        #expect(!c.typeEntry("x", thenReturn: false))
        c.tapModifier(.shift)
        c.typeText("abc")                              // not connected: one-shot not consumed
        #expect(c.modifiers.state(of: .shift) == .oneShot)
        c.apply([.sendPointer(x: 1, y: 1, buttons: [])])
        #expect(c.state == .idle)
    }

    @Test func wrongVNCPasswordFailsWithoutRetry() async {
        let (c, _) = make(smallMock(security: .vncPassword("secret")), credential: .vncPassword("not-it"))
        c.start()
        #expect(await waitUntil { if case .failed = c.state { return true } else { return false } })
        guard case .failed(let f) = c.state else { Issue.record("not failed"); return }
        #expect(f.kind == .authentication)
        #expect(f.message.contains("Login failed"))
        #expect(!f.message.contains("not-it"))
        c.close()
    }

    @Test func rightVNCPasswordConnects() async {
        let (c, d) = make(smallMock(security: .vncPassword("secret")), credential: .vncPassword("secret"))
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        c.close()
    }

    @Test func missingCredentialIsPermanent() async {
        let (c, _) = make(smallMock(security: .vncPassword("secret")), credential: .none)
        c.start()
        #expect(await waitUntil { if case .failed = c.state { return true } else { return false } })
        if case .failed(let f) = c.state {
            #expect(f.kind == .permanent)
            #expect(f.error == .noUsableSecurityType(offered: [2]))
        }
        c.close()
    }

    @Test func serverDropReconnectsAutomatically() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        let s = server(of: c)!
        let firstFramebuffer = d.lastFramebuffer
        s.disconnectAll()
        #expect(await waitUntil { d.states.contains { if case .waitingToReconnect = $0 { return true } else { return false } } })
        #expect(await waitUntil { c.state.isConnected && d.lastFramebuffer !== firstFramebuffer && d.updates >= 2 })
        #expect(d.states.contains(.connecting(attempt: 1)))
        #expect(s.connectionsServed >= 2)
        #expect(c.reconnectPolicy.attempts == 0)      // reset after the first frame
        c.close()
    }

    @Test func gaveUpAfterMaxAttempts() async {
        // A server that refuses everyone: version line garbage → protocol error is permanent; instead
        // use a policy with zero automatic attempts on a dropped session.
        let (c, d) = make(smallMock(), policy: ReconnectPolicy(schedule: [0.05], maxAttempts: 0))
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        server(of: c)!.disconnectAll()
        #expect(await waitUntil { if case .failed = c.state { return true } else { return false } })
        if case .failed(let f) = c.state {
            #expect(f.kind == .transient)
            #expect(f.message.contains("Retry"))
        }
        // The user retries; it works again.
        c.retryNow()
        #expect(await waitUntil { c.state.isConnected })
        c.close()
    }

    @Test func suspendAndResume() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        c.suspend()
        #expect(c.state == .suspended)
        #expect(c.client == nil)
        let updatesBefore = d.updates
        c.resume()
        #expect(await waitUntil { c.state.isConnected && d.updates > updatesBefore })
        c.close()
        c.resume()                                     // closed stays closed
        #expect(c.state == .closed)
        c.retryNow()
        #expect(c.state == .closed)
    }

    @Test func bell() async {
        let (c, d) = make(smallMock())
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        server(of: c)!.sendBell()
        #expect(await waitUntil { d.bells == 1 })
        c.close()
    }
}

@MainActor
@Suite struct HostKeyTrustFlowTests {
    let der = Data((0..<64).map { UInt8($0) })

    func remote(pinned: String?) -> (SessionController, RecordingDelegate) {
        let host = SavedHost(displayName: "mini", host: "100.100.20.30", username: "u", knownHostKeySHA256: pinned)
        let c = SessionController(endpoint: .remote(host: host, credential: .macAccount(username: "u", password: "p")))
        let d = RecordingDelegate()
        c.delegate = d
        return (c, d)
    }

    @Test func firstUseAsksAndPins() async {
        let (c, d) = remote(pinned: nil)
        let ok = await c.verifyHostKey(der, generation: c.testGeneration)
        #expect(ok)
        let fp = AppleRSASecurityHandler.sha256Fingerprint(of: der)
        #expect(d.confirmations == [fp])
        #expect(d.pinned.first?.knownHostKeySHA256 == fp)
        #expect(c.host?.knownHostKeySHA256 == fp)
        // Second time: trusted without asking.
        #expect(await c.verifyHostKey(der, generation: c.testGeneration))
        #expect(d.confirmations.count == 1)
    }

    @Test func declinedFirstUse() async {
        let (c, d) = remote(pinned: nil)
        d.confirmAnswer = false
        #expect(!(await c.verifyHostKey(der, generation: c.testGeneration)))
        #expect(d.pinned.isEmpty)
        #expect(c.testHostKeyEvent == .declined)
    }

    @Test func mismatchBlocksWithoutAsking() async {
        let (c, d) = remote(pinned: String(repeating: "0", count: 64))
        #expect(!(await c.verifyHostKey(der, generation: c.testGeneration)))
        #expect(d.confirmations.isEmpty)
        let fp = AppleRSASecurityHandler.sha256Fingerprint(of: der)
        #expect(c.testHostKeyEvent == .mismatch(presented: fp))
        let f = SessionErrorDescription.describe(.hostKeyRejected, hostKeyEvent: c.testHostKeyEvent)
        #expect(f.kind == .hostKey)
        #expect(f.message.contains(HostKeyTrust.formatted(fp)))
    }

    /// A host added from an `unfold://add` link with `fp`: the link's fingerprint is the pinned one.
    func fromLink(fp: String) -> (SessionController, RecordingDelegate) {
        let url = URL(string: "unfold://add?host=my-mac.example.ts.net&user=u&fp=\(fp.uppercased())")!
        guard case .addHost(let draft)? = AppLink(url: url) else { Issue.record("link not parsed"); return remote(pinned: nil) }
        let c = SessionController(endpoint: .remote(host: draft.savedHost, credential: .macAccount(username: "u", password: "p")))
        let d = RecordingDelegate()
        c.delegate = d
        return (c, d)
    }

    @Test func linkFingerprintThatMatchesConnectsWithoutAsking() async {
        let (c, d) = fromLink(fp: AppleRSASecurityHandler.sha256Fingerprint(of: der))
        #expect(await c.verifyHostKey(der, generation: c.testGeneration))
        #expect(d.confirmations.isEmpty)
    }

    @Test func linkFingerprintThatDiffersBlocksWithoutAsking() async {
        let (c, d) = fromLink(fp: String(repeating: "ab", count: 32))
        #expect(!(await c.verifyHostKey(der, generation: c.testGeneration)))
        #expect(d.confirmations.isEmpty)
        #expect(c.testHostKeyEvent == .mismatch(presented: AppleRSASecurityHandler.sha256Fingerprint(of: der)))
    }

    @Test func staleGenerationRejected() async {
        let (c, d) = remote(pinned: nil)
        #expect(!(await c.verifyHostKey(der, generation: c.testGeneration + 1)))
        #expect(d.confirmations.isEmpty)
    }

    @Test func remoteConnectFailureIsTransient() async {
        // Nothing listens on port 1 of loopback: connection refused → transient → waiting to reconnect.
        let host = SavedHost(displayName: "x", host: "127.0.0.1", port: 1, authKind: .vncPassword)
        let c = SessionController(endpoint: .remote(host: host, credential: .vncPassword("x")),
                                  reconnectPolicy: ReconnectPolicy(schedule: [5], maxAttempts: 1))
        c.start()
        #expect(await waitUntil { if case .waitingToReconnect = c.state { return true } else { return false } })
        c.close()
    }
}

@Suite struct ErrorDescriptionTests {
    @Test func kinds() {
        #expect(SessionErrorDescription.describe(.connectionClosed).kind == .transient)
        #expect(SessionErrorDescription.describe(.timeout).kind == .transient)
        #expect(SessionErrorDescription.describe(.connectionFailed("refused")).kind == .transient)
        // The system's English reason is not put on screen.
        #expect(!SessionErrorDescription.describe(.connectionFailed("connection refused")).message.contains("refused"))
        #expect(SessionErrorDescription.describe(.authenticationFailed(nil)).kind == .authentication)
        // Underlying reasons (the system's, the server's, the decoder's) stay in `error`, never on screen.
        let underlying: [(RFBError, String)] = [
            (.authenticationFailed("Authentication failure: bad"), "bad"),
            (.protocolViolation("unexpected message type 0x42"), "0x42"),
            (.unsupportedEncoding(1_464_686_185), "464"),
            (.decodeFailed("zlib stream error -3"), "zlib"),
            (.cryptoFailed("SecKeyCreateEncryptedData failed (-50)"), "SecKey"),
            (.connectionFailed("POSIXErrorCode: Connection refused"), "refused"),
        ]
        for (error, leak) in underlying {
            let f = SessionErrorDescription.describe(error)
            #expect(!f.message.contains(leak), "\(error)")
            #expect(f.error == error)
        }
        // The remembered fingerprint is cleared on the page called "Edit Mac".
        #expect(SessionErrorDescription.describe(.hostKeyRejected, hostKeyEvent: .mismatch(presented: "ab12")).message.contains("“Edit Mac”"))
        #expect(SessionErrorDescription.describe(.hostKeyRejected).kind == .hostKey)
        #expect(SessionErrorDescription.describe(.hostKeyRejected, hostKeyEvent: .declined).message.contains("didn't trust"))
        #expect(SessionErrorDescription.describe(.noUsableSecurityType(offered: [30, 33])).message.contains("30, 33"))
        #expect(SessionErrorDescription.describe(.protocolViolation("x")).kind == .permanent)
        #expect(SessionErrorDescription.describe(.unsupportedEncoding(99)).kind == .permanent)
        #expect(SessionErrorDescription.describe(.cryptoFailed("x")).kind == .permanent)
        #expect(SessionErrorDescription.describe(.decodeFailed("x")).kind == .transient)
        #expect(SessionErrorDescription.describe(.unsupportedProtocolVersion("x")).kind == .permanent)
    }
}

// MARK: - Input lock (view-only mode)

@MainActor
@Suite(.serialized) struct InputLockTests {
    func connected() async -> (SessionController, MockRFBServer) {
        let c = SessionController(endpoint: .inProcess(smallMock(), credential: .none),
                                  reconnectPolicy: ReconnectPolicy(schedule: [0.05], maxAttempts: 5))
        let d = RecordingDelegate()
        c.delegate = d
        c.start()
        _ = await waitUntil { d.updates > 0 && c.isInputReady }
        return (c, c.testInProcessServer!)
    }

    func pointers(_ s: MockRFBServer) -> [String] {
        s.receivedEvents.compactMap { e -> String? in
            if case .pointer(let x, let y, let b) = e { return "\(x),\(y),\(b.rawValue)" }
            return nil
        }
    }

    @Test func nothingLeavesWhileLocked() async {
        let (c, s) = await connected()
        c.setInputLocked(true)
        #expect(c.isInputLocked)
        c.apply([.sendPointer(x: 1, y: 2, buttons: [.left]), .sendScroll(x: 1, y: 2, deltaX: 0, deltaY: 1, buttons: []),
                 .sendKeys(TrackpadSwipe.up.keyCombo)])
        c.typeText("abc")
        c.press(.escape)
        c.sendKeyEvents([KeyEvent(keysym: 0x61, down: true)])
        #expect(!c.typeEntry("pw", thenReturn: true))
        c.tapModifier(.command)
        #expect(c.modifiers.state(of: .command) == .off)
        #expect(c.pacer.pendingCount == 0)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let input = s.receivedEvents.filter { e -> Bool in
            switch e {
            case .pointer, .key, .cutText: return true
            default: return false
            }
        }
        #expect(input.isEmpty)
        // Unlocked, input flows again.
        c.setInputLocked(false)
        c.press(.escape)
        #expect(await waitUntil { keyEvents(s).count == 2 })
        c.close()
    }

    @Test func swipeShortcutsArePressedAsOneCombination() async {
        let (c, s) = await connected()
        c.apply([.sendKeys(TrackpadSwipe.left.keyCombo), .feedback(.swipe)])
        #expect(await waitUntil { keyEvents(s).count == 4 })
        #expect(keyEvents(s) == TrackpadSwipe.left.keyCombo.keyEvents)
        c.close()
    }

    @Test func lockingReleasesWhatIsHeld() async {
        let (c, s) = await connected()
        c.tapModifier(.shift)
        c.apply([.sendPointer(x: 10, y: 20, buttons: [.left])])
        c.sendKeyEvents([KeyEvent(keysym: 0x61, down: true)])
        c.setInputLocked(true)
        #expect(c.modifiers.state(of: .shift) == .off)
        #expect(await waitUntil { pointers(s).count == 2 && keyEvents(s).count == 2 })
        #expect(pointers(s) == ["10,20,1", "10,20,0"])
        #expect(keyEvents(s) == [KeyEvent(keysym: 0x61, down: true), KeyEvent(keysym: 0x61, down: false)])
        c.close()
    }

    /// Index of the first event matching `match` and of the server's `.disconnected`, so a test can
    /// check that a release arrived before the connection closed.
    func indices(_ s: MockRFBServer, _ match: (MockEvent) -> Bool) -> (Int?, Int?) {
        let events = s.receivedEvents
        let gone = events.firstIndex { if case .disconnected = $0 { return true } else { return false } }
        return (events.firstIndex(where: match), gone)
    }

    @Test func suspendingMidDragReleasesTheButtonBeforeDisconnecting() async {
        let (c, s) = await connected()
        c.apply([.sendPointer(x: 10, y: 20, buttons: [.left]), .sendPointer(x: 30, y: 40, buttons: [.left])])
        #expect(await waitUntil { pointers(s).contains("30,40,1") })
        c.suspend()
        #expect(await waitUntil(3) { indices(s) { _ in false }.1 != nil })
        let (release, gone) = indices(s) { $0 == .pointer(x: 30, y: 40, buttons: []) }
        #expect(release != nil)
        #expect((release ?? .max) < (gone ?? -1))
        c.close()
    }

    @Test func retryingMidDragReleasesTheButtonBeforeDisconnecting() async {
        let (c, s) = await connected()
        let before: Int = c.connectionID
        c.apply([.sendPointer(x: 10, y: 20, buttons: [.left]), .sendPointer(x: 30, y: 40, buttons: [.left])])
        #expect(await waitUntil { pointers(s).contains("30,40,1") })
        c.retryNow()
        #expect(c.connectionID != before)                // the old connection's callbacks are now stale
        #expect(await waitUntil(3) { indices(s) { _ in false }.1 != nil })
        let (release, gone) = indices(s) { $0 == .pointer(x: 30, y: 40, buttons: []) }
        #expect(release != nil)
        #expect((release ?? .max) < (gone ?? -1))
        c.close()
    }

    @Test func closingWithKeysHeldReleasesThemBeforeDisconnecting() async {
        let (c, s) = await connected()
        #expect(c.hardwareKeyDown(usage: 0xE3, keysyms: [0xFFE9]))      // ⌘ held on a hardware keyboard
        c.sendKeyEvents([KeyEvent(keysym: 0x61, down: true)])
        #expect(c.isHardwareKeyDown(usage: 0xE3))
        #expect(await waitUntil { keyEvents(s).count == 2 })
        c.close()
        #expect(!c.isHardwareKeyDown(usage: 0xE3))
        #expect(await waitUntil(3) { indices(s) { _ in false }.1 != nil })
        #expect(keyEvents(s) == [KeyEvent(keysym: 0xFFE9, down: true), KeyEvent(keysym: 0x61, down: true),
                                 KeyEvent(keysym: 0x61, down: false), KeyEvent(keysym: 0xFFE9, down: false)])
        let (release, gone) = indices(s) { $0 == .key(keysym: 0xFFE9, down: false) }
        #expect((release ?? .max) < (gone ?? -1))
    }

    @Test func lockingThenClosingReleasesOnceBeforeDisconnecting() async {
        let (c, s) = await connected()
        c.apply([.sendPointer(x: 5, y: 6, buttons: [.left])])
        #expect(c.hardwareKeyDown(usage: 0x04, keysyms: [0x61]))
        #expect(await waitUntil { pointers(s).count == 1 && keyEvents(s).count == 1 })
        // Locked and closed in one go: the lock's releases are still queued when the queue is dropped.
        c.setInputLocked(true)
        #expect(!c.isHardwareKeyDown(usage: 0x04))
        #expect(c.hardwareKeyUp(usage: 0x04) == false)                 // its release already went out
        c.close()
        #expect(await waitUntil(3) { indices(s) { _ in false }.1 != nil })
        #expect(pointers(s) == ["5,6,1", "5,6,0"])
        #expect(keyEvents(s) == [KeyEvent(keysym: 0x61, down: true), KeyEvent(keysym: 0x61, down: false)])
        let (release, gone) = indices(s) { $0 == .key(keysym: 0x61, down: false) }
        #expect((release ?? .max) < (gone ?? -1))
    }

    @Test func hardwareKeysAreOnlyRecordedWhileInputFlows() async {
        let (c, _) = await connected()
        c.setInputLocked(true)
        #expect(!c.hardwareKeyDown(usage: 0x04, keysyms: [0x61]))
        #expect(!c.isHardwareKeyDown(usage: 0x04))
        c.setInputLocked(false)
        #expect(c.hardwareKeyDown(usage: 0x04, keysyms: [0x61]))
        c.suspend()
        #expect(!c.isHardwareKeyDown(usage: 0x04))
        #expect(!c.hardwareKeyDown(usage: 0x04, keysyms: [0x61]))
        c.close()
    }

    @Test func lockSurvivesReconnect() async {
        let (c, _) = await connected()
        c.setInputLocked(true)
        c.suspend()
        c.resume()
        #expect(c.isInputLocked)
        c.close()
        let fresh = SessionController(endpoint: .demo)
        #expect(!fresh.isInputLocked)
    }
}
