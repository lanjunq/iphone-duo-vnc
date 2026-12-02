import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore
import RFBMockServer
import DuoVNCKit

@MainActor
final class RecordingPasteboard: PhonePasteboard {
    var texts: [String] = []
    func setText(_ text: String) { texts.append(text) }
}

@Suite struct MacClipboardSyncTests {
    @Test func oneRequestInFlightAndCopiesMeanwhileFoldIntoOne() {
        var s = MacClipboardSync()
        var sends: [Bool] = []
        sends.append(s.macCopied(at: 0))
        sends.append(s.macCopied(at: 0.1))
        sends.append(s.macCopied(at: 0.2))
        sends.append(s.answered(at: 0.3))          // one more for the two copies meanwhile
        sends.append(s.macCopied(at: 0.4))
        sends.append(s.answered(at: 0.5))
        sends.append(s.answered(at: 0.6))
        sends.append(s.macCopied(at: 0.7))
        #expect(sends == [true, false, false, true, false, true, false, true])
    }

    @Test func anUnansweredRequestStopsBlockingAfterTheTimeout() {
        var s = MacClipboardSync()
        let t = MacClipboardSync.replyTimeout
        let sends = [s.macCopied(at: 0), s.macCopied(at: t - 0.1), s.macCopied(at: t + 0.1), s.answered(at: t + 0.2)]
        #expect(sends == [true, false, true, false])
    }
}

@MainActor
@Suite(.serialized) struct MacClipboardToPhoneTests {
    func connected(_ on: Bool = true, config: MockServerConfiguration = smallMock())
        async -> (SessionController, MockRFBServer, RecordingPasteboard) {
        let c = SessionController(endpoint: .inProcess(config, credential: .none),
                                  reconnectPolicy: ReconnectPolicy(schedule: [0.05], maxAttempts: 5))
        let d = RecordingDelegate()
        let p = RecordingPasteboard()
        c.delegate = d
        c.copiesMacClipboardToPhone = on
        c.phonePasteboard = p
        c.start()
        _ = await waitUntil { d.updates > 0 && c.isInputReady }
        return (c, c.testInProcessServer!, p)
    }

    @Test func copiesOnTheMacReachThePhone() async {
        let (c, s, p) = await connected()
        #expect(await waitUntil { s.receivedEvents.contains(.macClipboardWatch(true)) })
        #expect(s.macClipboard == "")
        #expect(p.texts.isEmpty)                         // nothing fetched at connect
        s.copyOnMac("验证码 123456")
        #expect(await waitUntil { p.texts == ["验证码 123456"] })
        s.copyOnMac("验证码 123456")                     // the same text again is written again
        #expect(await waitUntil { p.texts.count == 2 })
        c.close()
    }

    @Test func viewOnlyModeStillReceives() async {
        let (c, s, p) = await connected()
        #expect(await waitUntil { s.receivedEvents.contains(.macClipboardWatch(true)) })
        c.setInputLocked(true)
        s.copyOnMac("while locked")
        #expect(await waitUntil { p.texts == ["while locked"] })
        c.close()
    }

    @Test func offMeansNoWatchingAndNoWrites() async {
        let (c, s, p) = await connected(false)
        s.copyOnMac("ignored")
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(!s.receivedEvents.contains(.macClipboardWatch(true)))
        #expect(!s.receivedEvents.contains(.macClipboardRequest))
        #expect(p.texts.isEmpty)
        c.close()
    }

    @Test func otherServersAreNotAsked() async {
        var config = smallMock()
        config.versionLine = "RFB 003.008\n"
        let (c, s, p) = await connected(config: config)
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(!s.receivedEvents.contains(.macClipboardWatch(true)))
        #expect(s.copyOnMac("x") == 0)
        #expect(p.texts.isEmpty)
        #expect(c.state.isConnected)
        c.close()
    }

    @Test func aReconnectWatchesAgain() async {
        let (c, s, p) = await connected()
        #expect(await waitUntil { s.receivedEvents.contains(.macClipboardWatch(true)) })
        c.suspend()
        c.resume()
        #expect(await waitUntil { s.receivedEvents.filter { $0 == .macClipboardWatch(true) }.count == 2 && c.isInputReady })
        s.copyOnMac("after reconnect")
        #expect(await waitUntil { p.texts == ["after reconnect"] })
        c.close()
    }
}
