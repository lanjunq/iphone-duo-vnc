import Foundation
import Testing
@testable import RFBMockOracle
import RFBMockServer
import RFBCore

/// Builds a log from compact pointer / key tuples (seq and t assigned in order).
private func log(_ items: [(String, Int, Int, Int)]) -> [OracleEvent] {
    items.enumerated().map { i, item in
        let (type, a, b, c) = item
        switch type {
        case "key": return OracleEvent(seq: i + 1, t: Double(i), type: "key", keysym: a, down: b != 0)
        case "version": return OracleEvent(seq: i + 1, t: Double(i), type: "version", text: "RFB 003.889")
        default: return OracleEvent(seq: i + 1, t: Double(i), type: "pointer", x: a, y: b, buttons: c)
        }
    }
}

private func p(_ x: Int, _ y: Int, _ b: Int = 0) -> (String, Int, Int, Int) { ("pointer", x, y, b) }

private func passes(_ t: OracleTimeline, _ name: String, _ args: [String] = []) -> Bool {
    (try? t.check(name, arguments: args)) != nil
}

@Suite struct EventLogTests {
    @Test func linesCarryInputAndSkipProtocolNoise() throws {
        let pointer = try #require(OracleEvent(.pointer(x: 10, y: 20, buttons: .left), seq: 3, t: 1.5))
        #expect(try pointer.jsonLine() == #"{"buttons":1,"seq":3,"t":1.5,"type":"pointer","x":10,"y":20}"#)
        let key = try #require(OracleEvent(.key(keysym: 0xffe1, down: false), seq: 4, t: 2))
        #expect(try key.jsonLine() == #"{"down":false,"keysym":65505,"seq":4,"t":2,"type":"key"}"#)
        #expect(OracleEvent(.updateRequest(incremental: true, rect: RFBRect(x: 0, y: 0, width: 1, height: 1)), seq: 1, t: 0) == nil)
        #expect(OracleEvent(.setEncodings([0]), seq: 1, t: 0) == nil)
        #expect(OracleEvent(.disconnected(nil), seq: 9, t: 3)?.text == nil)
        #expect(OracleEvent(.cutText("hi"), seq: 9, t: 3)?.text == "hi")
    }

    @Test func parseRoundTripsAndRejectsGarbage() throws {
        let events: [OracleEvent] = log([("version", 0, 0, 0), p(1, 2), ("key", 0x61, 1, 0)])
        let text: String = try events.map { try $0.jsonLine() }.joined(separator: "\n") + "\n\n"
        #expect(try OracleEvent.parseLog(text) == events)
        #expect(throws: OracleError.self) { try OracleEvent.parseLog("{\"seq\":1}\nnot json\n") }
    }

    @Test func writerAppendsNumberedLinesWithMonotonicTime() throws {
        let path: String = NSTemporaryDirectory() + "oracle-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let writer = try EventLogWriter(path: path)
        writer.record(.clientVersion("RFB 003.889"))
        writer.record(.updateRequest(incremental: false, rect: RFBRect(x: 0, y: 0, width: 1, height: 1)))
        writer.record(.pointer(x: 5, y: 6, buttons: []))
        // Readable before the writer goes away (no buffering).
        let events: [OracleEvent] = try OracleEvent.parseLog(try String(contentsOfFile: path, encoding: .utf8))
        #expect(events.map(\.seq) == [1, 2])
        #expect(events.map(\.type) == ["version", "pointer"])
        #expect(events[0].t <= events[1].t)
    }
}

@Suite struct OracleTimelineTests {
    @Test func mergesMovesAndSplitsButtonChanges() {
        let t = OracleTimeline(events: log([p(0, 0), p(5, 0), p(9, 1), p(9, 1, 1), p(12, 1, 1), p(15, 3, 1), p(15, 3, 0)]))
        #expect(t.steps == [
            .move(count: 3, from: OraclePoint(0, 0), to: OraclePoint(9, 1), held: 0),
            .press(.left, OraclePoint(9, 1)),
            .move(count: 2, from: OraclePoint(9, 1), to: OraclePoint(15, 3), held: 1),
            .release(.left, OraclePoint(15, 3)),
        ])
    }

    @Test func wheelBitsBecomeScroll() {
        let t = OracleTimeline(events: log([p(4, 4), p(4, 4, 16), p(4, 4), p(4, 4, 16), p(4, 4)]))
        #expect(t.steps.contains(.scroll(direction: "down", at: OraclePoint(4, 4), count: 2)))
        #expect(!passes(t, "no-buttons"))
    }

    @Test func movesOnly() {
        #expect(passes(OracleTimeline(events: log([p(0, 0), p(3, 4), p(8, 8)])), "moves-only"))
        // A click or a key fails it; so does a "move" that goes nowhere.
        #expect(!passes(OracleTimeline(events: log([p(0, 0), p(3, 4), p(3, 4, 1), p(3, 4)])), "moves-only"))
        #expect(!passes(OracleTimeline(events: log([p(0, 0), p(3, 4), ("key", 0x61, 1, 0)])), "moves-only"))
        #expect(!passes(OracleTimeline(events: log([p(3, 4)])), "moves-only"))
    }

    @Test func singleAndDoubleClickAtTheCursor() throws {
        // Cursor left at (50,60) by earlier lines; the window starts after line 2.
        let events: [OracleEvent] = log([p(10, 10), p(50, 60), p(50, 60, 1), p(50, 60), p(50, 60, 1), p(50, 60)])
        let one = OracleTimeline(events: Array(events.prefix(4)), from: 2)
        #expect(one.cursorBefore == OraclePoint(50, 60))
        #expect(try one.check("clicks") == "1 left click(s) at (50,60)")
        #expect(!passes(one, "clicks", ["2"]))
        #expect(!passes(one, "right-click"))
        let two = OracleTimeline(events: events, from: 2)
        #expect(passes(two, "clicks", ["2"]))
        #expect(!passes(two, "clicks"))
        #expect(!passes(two, "drag"))
    }

    @Test func clickThatMovesTheCursorFails() {
        let t = OracleTimeline(events: log([p(50, 60), p(52, 60), p(52, 60, 1), p(52, 60)]), from: 1)
        #expect(!passes(t, "clicks"))
        let jitter = OracleTimeline(events: log([p(50, 60), p(50, 60, 1), p(51, 60, 1), p(51, 60)]), from: 1)
        #expect(!passes(jitter, "clicks"))
    }

    @Test func rightClick() {
        let t = OracleTimeline(events: log([p(7, 7), p(7, 7, 4), p(7, 7)]), from: 1)
        #expect(passes(t, "right-click"))
        #expect(passes(t, "clicks", ["1", "right"]))
        #expect(!passes(t, "clicks"))
    }

    @Test func dragStartsAtTheCursorAndReleasesWhereItEnded() throws {
        let good = OracleTimeline(events: log([p(20, 20), p(20, 20, 1), p(25, 22, 1), p(40, 30, 1), p(40, 30)]), from: 1)
        #expect(try good.check("drag") == "drag (20,20)->(40,30) with 2 move events")
        #expect(!passes(good, "clicks"))
        // Tap-and-a-half: the first tap clicks at the cursor, then the drag (as the app sends it).
        let tapDrag = OracleTimeline(events: log([p(20, 20), p(20, 20, 1), p(20, 20), p(20, 20, 1), p(40, 30, 1), p(40, 30)]), from: 1)
        #expect(try tapDrag.check("drag") == "drag (20,20)->(40,30) with 1 move events after 1 click(s) at the cursor")
        // A right click before it is not part of a drag.
        #expect(!passes(OracleTimeline(events: log([p(20, 20), p(20, 20, 4), p(20, 20), p(20, 20, 1), p(40, 30, 1), p(40, 30)]), from: 1), "drag"))
        // Cursor jumps before the press.
        #expect(!passes(OracleTimeline(events: log([p(20, 20), p(30, 30), p(30, 30, 1), p(40, 30, 1), p(40, 30)]), from: 1), "drag"))
        // No movement while held = a click, not a drag.
        #expect(!passes(OracleTimeline(events: log([p(20, 20), p(20, 20, 1), p(20, 20)]), from: 1), "drag"))
        // Never released.
        #expect(!passes(OracleTimeline(events: log([p(20, 20), p(20, 20, 1), p(40, 30, 1)]), from: 1), "drag"))
    }

    @Test func keysAndUnknownChecks() {
        let t = OracleTimeline(events: log([("key", 0x61, 1, 0), ("key", 0x61, 0, 0)]))
        #expect(!passes(t, "no-keys"))
        #expect(passes(t, "no-buttons"))
        #expect(throws: OracleError.self) { try t.check("bogus") }
        #expect(throws: OracleError.self) { try t.check("clicks", arguments: ["sideways"]) }
    }

    @Test func newConnectionResetsPointerState() {
        let t = OracleTimeline(events: log([p(5, 5, 1), ("version", 0, 0, 0), p(9, 9), p(9, 9, 1), p(9, 9)]), from: 2)
        #expect(t.cursorBefore == nil)
        #expect(passes(t, "clicks"))
    }
}

@Suite struct OracleEndToEndTests {
    /// The listener + observer + writer chain that `rfbmock serve` runs, with a real client over TCP.
    @Test func clientInputLandsInTheLog() async throws {
        let path: String = NSTemporaryDirectory() + "oracle-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let writer = try EventLogWriter(path: path)
        var config: MockServerConfiguration = .demo(width: 640, height: 400)
        config.security = .vncPassword("oracle")
        config.eventObserver = { writer.record($0) }
        let listener = MockRFBListener(server: MockRFBServer(configuration: config))
        let port: UInt16 = try await listener.start(port: 0, host: "127.0.0.1")
        defer { listener.stop() }

        let client = RFBClient(configuration: .standard(host: "127.0.0.1", port: port, credential: .vncPassword("oracle")))
        let info: ServerInfo = try await client.connect()
        #expect(info.securityType == 2)
        client.sendPointer(x: 100, y: 80, buttons: [])
        client.sendPointer(x: 100, y: 80, buttons: .left)
        client.sendPointer(x: 100, y: 80, buttons: [])
        client.sendKey(keysym: 0x61, down: true)
        client.sendKey(keysym: 0x61, down: false)

        var events: [OracleEvent] = []
        let deadline: Date = Date().addingTimeInterval(10)
        while Date() < deadline {
            events = try OracleEvent.parseLog(try String(contentsOfFile: path, encoding: .utf8))
            if events.filter({ $0.type == "key" }).count == 2 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        client.disconnect()
        #expect(Array(events.map(\.type).prefix(4)) == ["version", "security", "auth", "init"])
        #expect(events.first(where: { $0.type == "auth" })?.ok == true)
        let fromLine: Int = try #require(events.first(where: { $0.type == "init" })?.seq)
        let timeline = OracleTimeline(events: events, from: fromLine)
        #expect(throws: OracleError.self) { try timeline.check("no-keys") }
        let clickOnly = OracleTimeline(events: events.filter { $0.type != "key" }, from: fromLine)
        #expect(try clickOnly.check("clicks") == "1 left click(s) at (100,80)")
    }
}
