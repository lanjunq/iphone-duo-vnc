import Foundation
import Testing
@testable import RFBClient
import RFBBase

extension FakeServer {
    /// Handshake as macOS Screen Sharing greets (`RFB 003.889`), security None.
    func handshakeApple(width: Int = 64, height: Int = 32) async throws {
        try await send("RFB 003.889\n")
        _ = try await readString(12)
        try await send([1, 1])
        _ = try await read(1)
        try await send([0, 0, 0, 0])
        _ = try await read(1)
        try await sendServerInit(width: width, height: height, name: "Mac")
        _ = try await readInitMessages()
    }
}

private func appleSession() async throws -> Session {
    let (c, s) = PipeByteStream.makePair()
    let server = FakeServer(s)
    let client = RFBClient(configuration: makeConfig(), stream: c)
    let collector = EventCollector(client.events)
    let serverTask = Task { try await server.handshakeApple() }
    let info = try await client.connect()
    try await serverTask.value
    return Session(client: client, server: server, collector: collector, info: info)
}

/// A Clipboard message with an arbitrary (possibly broken) compressed payload.
private func clipboardMessage(payload: Data, uncompressed: Int = 0) -> Data {
    AppleClipboard.clipboardHeader(requestID: 7, uncompressedLength: uncompressed, payloadLength: payload.count) + payload
}

@Suite struct MacClipboardTests {
    @Test func appleServerIsDetectedFromTheVersionLine() async throws {
        let sess = try await appleSession()
        #expect(sess.info.isAppleScreenSharing)
        sess.client.disconnect()
        let plain = try await Session.start()
        #expect(!plain.info.isAppleScreenSharing)
        plain.client.disconnect()
    }

    @Test func requestAndWatchMessagesOnTheWire() async throws {
        let sess = try await appleSession()
        #expect(sess.client.requestMacClipboard())
        #expect(try await sess.server.read(8) == [11, 0, 0, 0, 0, 0, 0, 1])
        #expect(sess.client.requestMacClipboard())
        #expect(try await sess.server.read(8) == [11, 0, 0, 0, 0, 0, 0, 2])
        sess.client.setMacClipboardWatching(true)
        let info = try await sess.server.read(66)
        #expect(info[0] == 33 && info[5] == 1)
        #expect(info[34 + 2] == 0x08)     // type 20
        #expect(info[34 + 3] == 0x01)     // type 31
        #expect(try await sess.server.read(8) == [21, 0, 0, 1, 0, 0, 0, 0])
        sess.client.setMacClipboardWatching(false)
        #expect(try await sess.server.read(8) == [21, 0, 0, 2, 0, 0, 0, 0])
        sess.client.disconnect()
    }

    @Test func sendPutsOneCompressedUTF8Flavor() async throws {
        let sess = try await appleSession()
        #expect(sess.client.sendMacClipboard("hi 你好"))
        let header = try await sess.server.read(16)
        #expect(header[0] == 31)
        let length = Int(header[12]) << 24 | Int(header[13]) << 16 | Int(header[14]) << 8 | Int(header[15])
        let payload = Data(try await sess.server.read(length))
        #expect(AppleClipboard.text(fromCompressed: payload) == "hi 你好")
        sess.client.disconnect()
    }

    @Test func nothingIsSentToOtherServers() async throws {
        let sess = try await Session.start()
        #expect(!sess.client.requestMacClipboard())
        #expect(!sess.client.sendMacClipboard("x"))
        sess.client.setMacClipboardWatching(true)
        sess.client.sendKey(keysym: 0x61, down: true)
        #expect(try await sess.server.read(8) == [4, 1, 0, 0, 0, 0, 0, 0x61])
        sess.client.disconnect()
    }

    @Test func statusAndClipboardBecomeEvents() async throws {
        let sess = try await appleSession()
        try await sess.server.send([UInt8](AppleClipboard.statusMessage(command: 11)))
        try await sess.server.send([UInt8](AppleClipboard.statusMessage(command: 2)))
        try await sess.server.send([UInt8](AppleClipboard.clipboardMessage(text: "copied ü", requestID: 3)))
        try await sess.server.send([0x02])
        #expect(await sess.collector.waitFor { $0.contains(.bell) })
        #expect(sess.collector.events == [.macClipboardChanged, .clipboard("copied ü"), .bell])
        #expect(sess.client.statistics.macClipboardReceived == 1)
        sess.client.disconnect()
    }

    @Test func undecodablePayloadsAreDroppedAndTheStreamStaysInStep() async throws {
        let sess = try await appleSession()
        try await sess.server.send([UInt8](clipboardMessage(payload: Data([1, 2, 3, 4, 5]))))         // not zlib
        let noText = AppleClipboard.deflateSyncFlush(Data([0, 0, 0, 0]))                                // no flavors
        try await sess.server.send([UInt8](clipboardMessage(payload: noText)))
        let truncated = AppleClipboard.deflateSyncFlush(AppleClipboard.packText("abc").dropLast(2))
        try await sess.server.send([UInt8](clipboardMessage(payload: truncated)))
        try await sess.server.send([0x02])
        #expect(await sess.collector.waitFor { $0.contains(.bell) })
        #expect(sess.collector.events == [.bell])
        #expect(sess.client.statistics.macClipboardDropped == 3)
        sess.client.disconnect()
    }

    @Test func oversizedPayloadIsSkipped() async throws {
        let sess = try await appleSession()
        let big = Data(count: AppleClipboard.maxPayloadLength + 1)
        try await sess.server.send([UInt8](clipboardMessage(payload: big)))
        try await sess.server.send([0x02])
        #expect(await sess.collector.waitFor(seconds: 20) { $0.contains(.bell) })
        #expect(sess.collector.events == [.bell])
        #expect(sess.client.statistics.macClipboardDropped == 1)
        sess.client.disconnect()
    }

    @Test func impossibleLengthEndsTheConnection() async throws {
        let sess = try await appleSession()
        var b = ByteBuilder()
        b.u8(31); b.zeros(11); b.u32(UInt32(AppleClipboard.impossiblePayloadLength))
        try await sess.server.send(b)
        #expect(await sess.collector.waitForEnd())
        #expect(sess.collector.events == [.closed(.protocolViolation("Apple clipboard length 100000000 out of range"))])
    }
}
