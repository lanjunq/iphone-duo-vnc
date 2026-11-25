import Foundation
import Testing
@testable import RFBClient
import RFBBase

/// Collects what the update observer reports.
final class TimingBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [RFBUpdateTiming] = []
    var items: [RFBUpdateTiming] { lock.withLock { _items } }
    func add(_ t: RFBUpdateTiming) { lock.withLock { _items.append(t) } }

    func waitForCount(_ n: Int) async -> Bool {
        for _ in 0..<1000 {
            if items.count >= n { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return items.count >= n
    }
}

@Suite struct UpdateTimingTests {
    @Test func observerGetsTimingOfEachUpdate() async throws {
        let sess = try await Session.start()
        let box = TimingBox()
        sess.client.setUpdateObserver { box.add($0) }
        var head = ByteBuilder()
        head.u8(0); head.u8(0); head.u16(2)
        rectHeader(&head, 0, 0, 2, 1, RFBEncoding.raw)
        try await sess.server.send(head)
        // The rest of the message arrives later: that wait is transfer, not decoding.
        try await Task.sleep(nanoseconds: 80_000_000)
        var rest = ByteBuilder()
        rest.bytes([1, 2, 3, 0, 4, 5, 6, 0])
        rectHeader(&rest, 0, 1, 1, 1, RFBEncoding.raw)
        rest.bytes([7, 8, 9, 0])
        try await sess.server.send(rest)
        #expect(await box.waitForCount(1))
        let t = try #require(box.items.first)
        #expect(t.pixels == 3)
        #expect(t.encoding == RFBEncoding.raw)
        #expect(t.bytes == 4 + 12 + 8 + 12 + 4)
        let requested = try #require(t.requestedAt)
        #expect(requested <= t.firstByteAt && t.firstByteAt <= t.decodedAt)
        #expect(t.transferTime >= 0.06)
        #expect(t.decodeTime < t.transferTime)
        sess.client.disconnect()
    }

    @Test func cursorOnlyUpdateHasNoPixelsAndObserverCanBeRemoved() async throws {
        let sess = try await Session.start()
        let box = TimingBox()
        sess.client.setUpdateObserver { box.add($0) }
        var b = ByteBuilder()
        b.u8(0); b.u8(0); b.u16(1)
        rectHeader(&b, 0, 0, 0, 0, RFBEncoding.cursor)
        try await sess.server.send(b)
        #expect(await box.waitForCount(1))
        #expect(box.items.first?.pixels == 0)
        #expect(box.items.first?.encoding == nil)
        sess.client.setUpdateObserver(nil)
        try await sess.server.send(b)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(box.items.count == 1)
        sess.client.disconnect()
    }
}
