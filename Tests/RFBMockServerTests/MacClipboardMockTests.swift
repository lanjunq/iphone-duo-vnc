import Foundation
import Testing
@testable import RFBMockServer
import RFBBase

private func appleConfig() -> MockServerConfiguration {
    var c = MockServerConfiguration(width: 16, height: 16)
    c.versionLine = "RFB 003.889\n"
    return c
}

/// Reads one Apple Clipboard message and returns (request id, text).
private func readClipboard(_ c: TestClient) async throws -> (UInt32, String?) {
    let header = try await c.reader.bytes(16)
    #expect(header[0] == AppleClipboard.clipboardType)
    let id = UInt32(header[4]) << 24 | UInt32(header[5]) << 16 | UInt32(header[6]) << 8 | UInt32(header[7])
    let n = Int(header[12]) << 24 | Int(header[13]) << 16 | Int(header[14]) << 8 | Int(header[15])
    return (id, AppleClipboard.text(fromCompressed: Data(try await c.reader.bytes(n))))
}

@Suite struct MacClipboardMockTests {
    @Test func requestReturnsTheMacClipboardWithTheSameID() async throws {
        let h = Harness.start(appleConfig())
        let c = h.client
        try await withTimeout { try await c.handshake() }
        h.server.copyOnMac("from the mac 你好")
        try await c.stream.write(AppleClipboard.clipboardRequest(id: 42))
        let (id, text) = try await withTimeout { try await readClipboard(c) }
        #expect(id == 42)
        #expect(text == "from the mac 你好")
        #expect(h.server.receivedEvents.contains(.macClipboardRequest))
        await h.finish()
    }

    @Test func copyNotifiesOnlyAClientThatDeclaredAndWatches() async throws {
        let h = Harness.start(appleConfig())
        let c = h.client
        try await withTimeout { try await c.handshake() }
        try await c.stream.write(AppleClipboard.autoPasteboard(watch: true))
        #expect(await h.server.waitForEvents { $0.contains(.macClipboardWatch(true)) })
        #expect(h.server.copyOnMac("a") == 0)       // watching, but status 20 not declared
        try await c.stream.write(AppleClipboard.viewerInfo(understoodServerTypes: [20, 31]))
        try await c.stream.write(AppleClipboard.clipboardRequest(id: 1))   // a fence: answered after the info
        _ = try await withTimeout { try await readClipboard(c) }
        #expect(h.server.copyOnMac("b") == 1)
        #expect(try await withTimeout { try await c.reader.bytes(8) } == [20, 0, 0, 4, 0, 1, 0, 2])
        try await c.stream.write(AppleClipboard.autoPasteboard(watch: false))
        #expect(await h.server.waitForEvents { $0.contains(.macClipboardWatch(false)) })
        #expect(h.server.copyOnMac("c") == 0)
        await h.finish()
    }

    @Test func clientWriteReplacesTheMacClipboard() async throws {
        let h = Harness.start(appleConfig())
        let c = h.client
        try await withTimeout { try await c.handshake() }
        try await c.stream.write(AppleClipboard.clipboardMessage(text: "to the mac ✓"))
        #expect(await h.server.waitForEvents { $0.contains(.macClipboard("to the mac ✓")) })
        #expect(h.server.macClipboard == "to the mac ✓")
        await h.finish()
    }

    @Test func otherVersionsDoNotKnowTheseMessages() async throws {
        let h = Harness.start(MockServerConfiguration(width: 16, height: 16))
        let c = h.client
        try await withTimeout { try await c.handshake() }
        try await c.stream.write(AppleClipboard.clipboardRequest(id: 1))
        #expect(await h.server.waitForEvents { $0.contains { if case .disconnected(let r) = $0 { return r?.contains("unknown client message type 11") == true }; return false } })
        await h.finish()
    }
}
