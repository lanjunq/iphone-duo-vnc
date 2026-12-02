import Foundation
import Testing
@testable import RFBCore
import RFBMockServer

/// Records every write a client makes (in order), passing it on.
final class WireTap: ByteStream, @unchecked Sendable {
    let inner: ByteStream
    private let lock = NSLock()
    private var _writes: [Data] = []
    init(_ inner: ByteStream) { self.inner = inner }
    var writes: [Data] { lock.withLock { _writes } }
    func read(maxLength: Int) async throws -> Data { try await inner.read(maxLength: maxLength) }
    func write(_ data: Data) async throws { lock.withLock { _writes.append(data) }; try await inner.write(data) }
    func close() { inner.close() }
}

/// macOS Screen Sharing's encrypted session (`RFBClientConfiguration.appleEncryptedSession`) against
/// the mock, which implements the type 33 login and the record layer like macOS.
@Suite struct EncryptedSessionTests {
    static let credential = RFBCredential.macAccount(username: "user", password: "secret")

    func appleServer(cold: Bool = false) -> MockServerConfiguration {
        var c = MockServerConfiguration(width: 96, height: 64, versionLine: "RFB 003.889\n",
                                        security: .macAccountRSA(username: "user", password: "secret"))
        if cold { c.blackAfterIdle = 60 }
        return c
    }

    func session(_ config: MockServerConfiguration, credential: RFBCredential = credential, encrypted: Bool)
        -> (PipeSession, WireTap) {
        let server = MockRFBServer(configuration: config)
        let (a, b) = PipeByteStream.makePair()
        let serveTask = Task { await server.serve(stream: a) }
        var cfg = RFBClientConfiguration.standard(host: "mock", credential: credential)
        cfg.appleEncryptedSession = encrypted
        let tap = WireTap(b)
        let client = RFBClient(configuration: cfg, stream: tap)
        return (PipeSession(server: server, client: client, collector: EventCollector(client), serveTask: serveTask), tap)
    }

    @Test func picturesAndInputTravelEncrypted() async throws {
        let (s, tap) = session(appleServer(), encrypted: true)
        let info = try await s.connectAndWaitForFirstFrame()
        #expect(s.client.isAppleEncryptedSession)
        #expect(info.name == "Duo VNC Mock")     // without the binary block macOS puts before it
        s.client.sendPointer(x: 10, y: 20, buttons: [])
        s.client.sendKey(keysym: 0x61, down: true)
        #expect(await s.server.waitForEvents { $0.contains(.key(keysym: 0x61, down: true)) })
        let events = s.server.receivedEvents
        #expect(events.contains(.clientInitFlags(0x81)) && events.contains(.encryptedSession))
        #expect(events.contains(.pointer(x: 10, y: 20, buttons: [])))
        #expect(events.contains { if case .setEncodings(let l) = $0 { return l.contains(1010) } else { return false } })
        // After the request for encryption the client wrote nothing in the clear: every later write is
        // a sequence of records, none of which shows the pointer message's bytes.
        let writes = tap.writes
        let prelude = try #require(writes.firstIndex { $0.count > 1 && $0.first == 0x81 })
        for w in writes[(prelude + 1)...] {
            #expect(!w.elementsEqual([5, 0, 0, 10, 0, 20]))
            #expect(w.count % 16 == 2 || w.count > 18)
        }
        await s.close()
    }

    /// ClientInit with the Apple flag, the setup and the request for encryption go out as one write,
    /// so the black-first-picture fix still holds on a cold server.
    @Test func setupStillGoesWithClientInit() async throws {
        let (s, tap) = session(appleServer(cold: true), encrypted: true)
        _ = try await s.connectAndWaitForFirstFrame()
        #expect(!s.client.framebuffer.looksBlack())
        let first = try #require(tap.writes.first { $0.first == 0x81 })
        let setPixelFormat = Data([0, 0, 0, 0]) + PixelFormat.bgrx8888.encoded()
        #expect(first.dropFirst().prefix(20) == setPixelFormat)
        #expect(first.suffix(20 + 66) == AppleMessages.viewerInfo(understoodServerTypes: [])
                + AppleMessages.startEncryption + AppleMessages.confirmEncryption)
        let kinds: [String] = s.server.receivedEvents.compactMap { e in
            switch e {
            case .clientInit: return "init"
            case .setPixelFormat: return "format"
            case .setEncodings: return "encodings"
            case .encryptedSession: return "encrypted"
            case .updateRequest(let incremental, _): return incremental ? "incremental" : "full"
            default: return nil
            }
        }
        #expect(Array(kinds.prefix(5)) == ["init", "format", "encodings", "encrypted", "full"])
        await s.close()
    }

    /// With the option off, nothing of the encrypted session goes out (type 33, Apple server).
    @Test func offChangesNothing() async throws {
        let (s, tap) = session(appleServer(), encrypted: false)
        _ = try await s.connectAndWaitForFirstFrame()
        #expect(!s.client.isAppleEncryptedSession)
        #expect(s.client.sendAppleMedia([0x1c, 0, 0, 0]) == false)
        let events = s.server.receivedEvents
        #expect(!events.contains(.encryptedSession))
        #expect(!events.contains { if case .clientInitFlags = $0 { return true } else { return false } })
        #expect(!events.contains { if case .setEncodings(let l) = $0 { return l.contains(1010) } else { return false } })
        #expect(tap.writes.contains { $0.first == 1 })               // ClientInit is the plain shared flag
        #expect(!tap.writes.contains { $0.contains(AppleMessages.startEncryption) })
        await s.close()
    }

    /// Where the encrypted session cannot apply (here: no type 33 login), turning the option on changes
    /// no byte on the wire.
    @Test func optionWithoutType33IsByteIdentical() async throws {
        var config = appleServer()
        config.security = .none
        var wires: [[Data]] = []
        for encrypted in [false, true] {
            let (s, tap) = session(config, credential: .none, encrypted: encrypted)
            _ = try await s.connectAndWaitForFirstFrame()
            s.client.sendPointer(x: 1, y: 2, buttons: [])
            #expect(await s.server.waitForEvents { $0.contains(.pointer(x: 1, y: 2, buttons: [])) })
            await s.close()
            // Update requests depend on timing; compare everything else.
            wires.append(tap.writes.filter { $0.first != 3 })
        }
        #expect(wires[0] == wires[1])
    }

    @Test func wrongPasswordStillFailsCleanly() async throws {
        let (s, _) = session(appleServer(), credential: .macAccount(username: "user", password: "wrong"), encrypted: true)
        await #expect(throws: RFBError.self) { _ = try await s.client.connect() }
        await s.close()
    }
}
