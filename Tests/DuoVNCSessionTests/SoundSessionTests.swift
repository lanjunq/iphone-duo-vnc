import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore
import RFBMedia
import RFBMockServer
import DuoVNCKit

@MainActor
final class SoundDelegate: SessionControllerDelegate {
    var sounds: [SoundStatus] = []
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
    func session(_ session: SessionController, didChangeSound status: SoundStatus) { sounds.append(status) }
}

final class PCMSink: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    func add(_ s: [Float]) { lock.withLock { samples += s } }
    var all: [Float] { lock.withLock { samples } }
}

/// Two free UDP ports (the real ones, 5900/5901, may be taken on a test machine).
func freeUDPPorts() -> (UInt16, UInt16) {
    func one() -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return (fd, UInt16(bigEndian: a.sin_port))
    }
    let (a, pa) = one(), (b, pb) = one()
    close(a); close(b)
    return (pa, pb)
}

@MainActor
@Suite(.serialized) struct SoundSessionTests {
    static let credential = RFBCredential.macAccount(username: "user", password: "secret")

    @MainActor struct Setup {
        let controller: SessionController
        let delegate: SoundDelegate
        let store: SoundStartStore
        let sink: PCMSink
        var server: MockRFBServer? { controller.testInProcessServer }
    }

    func make(sound: (UInt16) -> MockSound? = { MockSound(audioPort: $0) }, enabled: Bool = true,
              store: SoundStartStore? = nil) throws -> Setup {
        let (audio, video) = freeUDPPorts()
        var config = MockServerConfiguration(width: 160, height: 100, versionLine: "RFB 003.889\n",
                                             security: .macAccountRSA(username: "user", password: "secret"))
        config.sound = sound(audio)
        let c = SessionController(endpoint: .inProcess(config, credential: Self.credential),
                                  reconnectPolicy: ReconnectPolicy(schedule: [0.05], maxAttempts: 5))
        let d = SoundDelegate()
        c.delegate = d
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/sound-test-tmp/\(UUID().uuidString)")
        let s = store ?? SoundStartStore(fileURL: dir.appendingPathComponent("starts.json"))
        let sink = PCMSink()
        c.soundEnabled = enabled
        c.soundStarts = s
        c.soundPorts = (audio, video)
        c.soundOutput = { sink.add($0) }
        return Setup(controller: c, delegate: d, store: s, sink: sink)
    }

    @Test func soundPlaysAlongsideThePicture() async throws {
        let t = try make()
        let log = DiagnosticsLog(url: nil)
        t.controller.diagnostics = log
        t.controller.start()
        #expect(await waitUntil(15) { t.controller.soundStatus == .playing })
        #expect(await waitUntil(5) { t.sink.all.count >= 48000 })        // half a second of stereo
        let events = t.server?.receivedEvents ?? []
        #expect(events.contains(.encryptedSession))
        #expect(events.contains { if case .mediaOffer(let a, let v) = $0 { return a > 0 && v > 0 } else { return false } })
        // The tone arrives: zero crossings of a 440 Hz sine over the last 0.25 s of the left channel.
        let left = Array(t.sink.all.suffix(24000)).enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        var crossings = 0
        for i in 1..<left.count where (left[i - 1] < 0) != (left[i] < 0) { crossings += 1 }
        #expect(abs(crossings - 220) < 15)       // 440 Hz over 0.25 s
        #expect(t.delegate.updates > 0)
        #expect(t.store.record(host: t.controller.soundHostID).starts.count == 1)
        // The app plays from the playout buffer.
        #expect(t.controller.soundBuffer.stats.depthFrames > 0)
        t.controller.close()
        #expect(t.store.record(host: t.controller.soundHostID).lastEnd != nil)
        let lines = log.contents.map { $0.split(separator: " ", maxSplits: 1).last.map(String.init) ?? "" }
        for expected in ["sound requested", "sound offered", "sound answered after=", "sound first-audio after=", "sound ended reason=connection-ended"] {
            #expect(lines.contains { $0.contains(expected) }, "missing \(expected)")
        }
    }

    @Test func offMeansNoEncryptedSession() async throws {
        let t = try make(enabled: false)
        t.controller.start()
        #expect(await waitUntil(10) { t.delegate.updates > 0 })
        try await Task.sleep(nanoseconds: 300_000_000)
        let events = t.server?.receivedEvents ?? []
        #expect(!events.contains(.encryptedSession))
        #expect(!events.contains { if case .clientInitFlags = $0 { return true } else { return false } })
        #expect(t.controller.soundStatus == .off && t.delegate.sounds.isEmpty)
        t.controller.close()
    }

    @Test func limitKeepsTheConnectionPlain() async throws {
        let t = try make()
        let store = t.store
        let now = Date()
        for i in 0..<3 { store.recordStart(host: t.controller.soundHostID, now: now.addingTimeInterval(Double(-i))) }
        t.controller.start()
        #expect(await waitUntil(10) { t.delegate.updates > 0 })
        guard case .limited(.tooMany) = t.controller.soundStatus else {
            Issue.record("expected the start limit, got \(t.controller.soundStatus)")
            t.controller.close()
            return
        }
        let encrypted = (t.server?.receivedEvents ?? []).contains(.encryptedSession)
        #expect(!encrypted)
        t.controller.close()
    }

    @Test func quickReconnectGetsNoSound() async throws {
        let t = try make()
        let log = DiagnosticsLog(url: nil)
        t.controller.diagnostics = log
        t.store.recordEnd(host: t.controller.soundHostID, now: Date())
        t.controller.start()
        #expect(await waitUntil(10) { t.delegate.updates > 0 })
        #expect(t.controller.soundStatus == .limited(.quickReconnect))
        #expect(log.contents.contains { $0.hasSuffix("sound limited reason=quick-reconnect wait=15s") })
        t.controller.close()
    }

    @Test func refusedOfferLeavesThePicture() async throws {
        let t = try make(sound: { MockSound(audioPort: $0, refuses: true) })
        t.controller.start()
        #expect(await waitUntil(10) { t.controller.soundStatus == .failed(.refused(type: 2, subCode: 0)) })
        // Input still reaches the Mac through the encrypted session.
        t.controller.typeText("a")
        #expect(await waitUntil(5) { (t.server?.receivedEvents ?? []).contains(.key(keysym: 0x61, down: true)) })
        #expect(t.controller.state.isConnected)
        t.controller.close()
    }

    @Test func answerWithoutAudioGivesUp() async throws {
        let t = try make(sound: { MockSound(audioPort: $0, silentAfterAnswer: true) })
        t.controller.start()
        #expect(await waitUntil(10) { t.controller.soundStatus == .failed(.noAudio) })
        #expect(t.controller.state.isConnected)
        t.controller.close()
    }

    /// The Mac stops sending anything after the offer: the session reconnects without sound.
    @Test func stalledMacReconnectsWithoutSound() async throws {
        let t = try make(sound: { MockSound(audioPort: $0, stallsAfterOffer: true) })
        t.controller.soundStallLimit = 1
        t.controller.start()
        #expect(await waitUntil(15) { t.delegate.sounds.contains(.stalled) })
        #expect(await waitUntil(10) { (t.server?.receivedEvents ?? []).filter { $0 == .clientInit(shared: true) }.count >= 2 })
        let events = t.server?.receivedEvents ?? []
        // Only the first connection asked for the encrypted session.
        #expect(events.filter { $0 == .encryptedSession }.count == 1)
        t.controller.close()
    }
}
