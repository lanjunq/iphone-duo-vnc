import Foundation
import Testing
@testable import RFBMockOracle

/// Builds a log: `("p", x, y, buttons)`, `("k", keysym, down, 0)`, `("c", marker)` with seq in order
/// and t = seq / 10 seconds unless given.
private enum Item {
    case p(Int, Int, Int)
    case pt(Int, Int, Int, Double)
    case k(Int, Bool)
    case c(String)
}

private func events(_ items: [Item]) -> [OracleEvent] {
    items.enumerated().map { i, item in
        let seq: Int = i + 1, t: Double = Double(seq) / 10
        switch item {
        case .p(let x, let y, let b): return OracleEvent(seq: seq, t: t, type: "pointer", x: x, y: y, buttons: b)
        case .pt(let x, let y, let b, let at): return OracleEvent(seq: seq, t: at, type: "pointer", x: x, y: y, buttons: b)
        case .k(let k, let down): return OracleEvent(seq: seq, t: t, type: "key", keysym: k, down: down)
        case .c(let text): return OracleEvent(seq: seq, t: t, type: "cuttext", text: text)
        }
    }
}

private func passes(_ t: OracleTimeline, _ check: String...) -> Bool {
    (try? t.check(check[0], arguments: Array(check.dropFirst()))) != nil
}

@Suite struct GestureCheckTests {
    @Test func windowEndsBeforeTo() {
        let log: [OracleEvent] = events([.p(5, 5, 0), .p(6, 5, 0), .p(7, 5, 1), .p(7, 5, 0)])
        let t = OracleTimeline(events: log, from: 1, to: 3)
        #expect(t.steps == [.move(count: 1, from: OraclePoint(5, 5), to: OraclePoint(6, 5), held: 0)])
        #expect(t.firstPointer == OraclePoint(6, 5))
        #expect(t.lastPointer == OraclePoint(6, 5))
        #expect(t.heldAfter == 0)
        #expect(OracleTimeline(events: log, from: 1, to: 4).heldAfter == 1)
    }

    @Test func continuousComparesTheFirstEventWithTheCursorBefore() {
        let near = OracleTimeline(events: events([.p(100, 100, 0), .p(110, 104, 0), .p(300, 100, 0)]), from: 1)
        #expect(passes(near, "continuous", "24"))
        #expect(!passes(near, "continuous", "5"))
        let jump = OracleTimeline(events: events([.p(100, 100, 0), .p(400, 100, 0)]), from: 1)
        #expect(!passes(jump, "continuous"))
        // Without a cursor before the window there is nothing to compare with.
        #expect(!passes(OracleTimeline(events: events([.p(1, 1, 0)])), "continuous"))
    }

    @Test func pressIntervalUsesLogTime() {
        let quick = OracleTimeline(events: events([.pt(5, 5, 1, 1.0), .pt(5, 5, 0, 1.08), .pt(5, 5, 1, 1.3), .pt(5, 5, 0, 1.38)]))
        #expect(quick.presses.map(\.t) == [1.0, 1.3])
        #expect(passes(quick, "press-interval", "400"))
        #expect(!passes(quick, "press-interval", "250"))
        let single = OracleTimeline(events: events([.p(5, 5, 1), .p(5, 5, 0)]))
        #expect(!passes(single, "press-interval", "400"))
    }

    @Test func scrollOnlyWantsOneDirectionAndNothingElse() {
        let down = OracleTimeline(events: events([.p(5, 5, 0), .p(5, 5, 16), .p(5, 5, 0), .p(5, 5, 16), .p(5, 5, 0)]), from: 1)
        #expect(passes(down, "scroll-only", "down"))
        #expect(!passes(down, "scroll-only", "up"))
        let withClick = OracleTimeline(events: events([.p(5, 5, 0), .p(5, 5, 16), .p(5, 5, 0), .p(5, 5, 1), .p(5, 5, 0)]), from: 1)
        #expect(!passes(withClick, "scroll-only", "down"))
        let moving = OracleTimeline(events: events([.p(5, 5, 0), .p(5, 5, 16), .p(5, 5, 0), .p(9, 5, 0)]), from: 1)
        #expect(!passes(moving, "scroll-only", "down"))
        #expect(!passes(OracleTimeline(events: events([.p(5, 5, 0)]), from: 1), "scroll-only", "down"))
    }

    @Test func nothingReleasedNoDragPressesMoved() {
        let empty = OracleTimeline(events: events([.p(5, 5, 0)]), from: 1)
        #expect(passes(empty, "nothing"))
        #expect(!passes(empty, "moved"))
        #expect(!passes(OracleTimeline(events: events([.p(5, 5, 0), .p(6, 5, 0)]), from: 1), "nothing"))

        let stuck = OracleTimeline(events: events([.p(5, 5, 0), .p(5, 5, 1), .p(9, 5, 1)]), from: 1)
        #expect(!passes(stuck, "released"))
        #expect(!passes(stuck, "no-drag"))
        let keyHeld = OracleTimeline(events: events([.k(0x61, true)]))
        #expect(!passes(keyHeld, "released"))

        let clickThenMove = OracleTimeline(events: events([.p(5, 5, 0), .p(5, 5, 1), .p(5, 5, 0), .p(30, 5, 0)]), from: 1)
        #expect(passes(clickThenMove, "released"))
        #expect(passes(clickThenMove, "no-drag"))
        #expect(passes(clickThenMove, "presses", "1"))
        #expect(!passes(clickThenMove, "presses", "2"))
        #expect(!passes(clickThenMove, "presses", "1", "right"))
        #expect(passes(clickThenMove, "moved"))
    }

    @Test func keyTapIsExactlyOneKey() {
        #expect(passes(OracleTimeline(events: events([.k(0xff1b, true), .k(0xff1b, false)])), "key-tap", "0xff1b"))
        #expect(passes(OracleTimeline(events: events([.k(0xff1b, true), .k(0xff1b, false)])), "key-tap", "65307"))
        #expect(!passes(OracleTimeline(events: events([.k(0xff1b, true), .k(0xff1b, false), .p(1, 1, 1)])), "key-tap", "0xff1b"))
        #expect(!passes(OracleTimeline(events: events([.k(0xff09, true), .k(0xff09, false)])), "key-tap", "0xff1b"))
    }

    @Test func travelIsFromTheCursorBeforeToTheLastEvent() {
        let t = OracleTimeline(events: events([.p(0, 0, 0), .p(3, 0, 0), .p(3, 4, 0)]), from: 1)
        #expect(t.travel == 5)
    }
}

@Suite struct GestureExpansionTests {
    @Test func swipeIsSampledAt120HzAndEnds() throws {
        let ev: [GestureEvent] = try GestureExpansion.events([GestureOp(op: "swipe", at: "touchpad", offset: [10, 0], by: [12, -6], duration: 0.05)])
        #expect(ev.count == 1 + 6 + 1)
        #expect(ev.first?.phase == "began")
        let first: GestureEvent = try #require(ev.first)
        #expect(first.x == 10 && first.y == 0 && first.t == 0 && first.at == "touchpad")
        #expect(ev.dropFirst().dropLast().allSatisfy { $0.phase == "moved" && $0.kind == "one" })
        #expect(ev[6].x == 22 && ev[6].y == -6)
        #expect(ev.last?.phase == "ended")
        #expect(zip(ev, ev.dropFirst()).allSatisfy { $0.t < $1.t })
        let cancelled = try GestureExpansion.events([GestureOp(op: "swipe", by: [5, 0], duration: 0.1, end: "cancel")])
        #expect(cancelled.last?.phase == "cancelled")
        #expect(cancelled.first?.at == "desktop")
    }

    @Test func stepsFollowEachOther() throws {
        let ev: [GestureEvent] = try GestureExpansion.events([
            GestureOp(op: "tap"), GestureOp(op: "wait", duration: 0.12), GestureOp(op: "tap", offset: [3, 2]),
        ])
        #expect(ev.map(\.phase) == ["began", "ended", "began", "ended"])
        #expect(ev.map(\.t) == [0, 0.08, 0.2, 0.28])
        let hold: [GestureEvent] = try GestureExpansion.events([GestureOp(op: "hold", duration: 1.5)])
        // The wobble stays well inside the engine's 8 pt tap slop.
        #expect(hold.allSatisfy { abs($0.x) <= 2 && abs($0.y) <= 2 })
        #expect(hold.last?.t == 1.5)
    }

    @Test func twoFingerStepsStartWithTheFirstFingerCancelled() throws {
        for op in [GestureOp(op: "two-finger-tap"), GestureOp(op: "two-finger-swipe", by: [0, -60], duration: 0.2),
                   GestureOp(op: "pinch", duration: 0.2, scale: 2)] {
            let ev: [GestureEvent] = try GestureExpansion.events([op])
            #expect(ev[0].kind == "one" && ev[0].phase == "began")
            #expect(ev[1].kind == "one" && ev[1].phase == "cancelled")
            #expect(ev.dropFirst(2).allSatisfy { $0.kind != "one" })
        }
        let pinch: [GestureEvent] = try GestureExpansion.events([GestureOp(op: "pinch", duration: 0.1, scale: 0.5)])
        #expect(pinch.last?.scale == 0.5)
        #expect(pinch.first(where: { $0.kind == "pinch" })?.scale == 1)
    }

    @Test func multiFingerStepsReportTheirFingers() throws {
        let swipe: [GestureEvent] = try GestureExpansion.events([GestureOp(op: "multi-finger-swipe", by: [0, -120], duration: 0.25)])
        #expect(swipe[0].kind == "one" && swipe[1].phase == "cancelled")
        let multi: [GestureEvent] = swipe.filter { $0.kind == "multi" }
        #expect(multi.count == 2 + 30)
        #expect(multi.first?.phase == "began" && multi.first?.fingers == 3)
        #expect(multi.last?.phase == "ended" && multi.last?.y == -120)
        #expect(!swipe.contains { $0.kind == "scroll" })
        // Joining a held scroll: no first finger, the scroll keeps reporting and ends with the swipe.
        let held: [GestureEvent] = try GestureExpansion.events([
            GestureOp(op: "two-finger-swipe", by: [0, -60], duration: 0.1, end: "hold"),
            GestureOp(op: "multi-finger-swipe", offset: [0, -60], by: [0, 120], duration: 0.1, fingers: 4, from: "scroll"),
        ])
        #expect(held.filter { $0.kind == "scroll" && $0.phase == "ended" }.count == 1)
        #expect(held.last?.kind == "scroll" && held.last?.phase == "ended")
        #expect(held.filter { $0.kind == "one" }.count == 2)
        #expect(held.first { $0.kind == "multi" }?.fingers == 4)
        let tap: [GestureEvent] = try GestureExpansion.events([GestureOp(op: "multi-finger-tap")])
        #expect(tap.filter { $0.kind == "multi" }.map(\.phase) == ["began", "ended"])
    }

    @Test func badStepsAndScenariosAreRejected() {
        #expect(throws: OracleError.self) { try GestureExpansion.events([GestureOp(op: "multi-finger-tap", fingers: 2)]) }
        #expect(throws: OracleError.self) {
            try GestureExpansion.events([GestureOp(op: "multi-finger-swipe", by: [0, 1], duration: 1, from: "pinch")])
        }
        #expect(throws: OracleError.self) { try GestureExpansion.events([GestureOp(op: "two-finger-swipe", by: [0, 1], duration: 1, end: "drop")]) }
        #expect(throws: OracleError.self) { try GestureExpansion.events([GestureOp(op: "fling")]) }
        #expect(throws: OracleError.self) { try GestureExpansion.events([GestureOp(op: "swipe", duration: 1)]) }
        #expect(throws: OracleError.self) { try GestureExpansion.events([GestureOp(op: "pinch", duration: 1)]) }
        #expect(throws: OracleError.self) { try GestureExpansion.events([GestureOp(op: "swipe", by: [1, 1], duration: 1, end: "drop")]) }
        let twice = GestureScenarioFile(scenarios: [
            GestureScenario(name: "a", gesture: [GestureOp(op: "tap")], expect: [["clicks"]]),
            GestureScenario(name: "a", gesture: [GestureOp(op: "tap")], expect: [["clicks"]]),
        ])
        #expect(throws: OracleError.self) { try GestureExpansion.playback(twice) }
        let spaced = GestureScenarioFile(scenarios: [GestureScenario(name: "a b", gesture: [], expect: [])])
        #expect(throws: OracleError.self) { try GestureExpansion.playback(spaced) }
    }

    @Test func shippedScenarioFileExpands() throws {
        let url: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/gesture-scenarios.json")
        let file: GestureScenarioFile = try GestureScenarioFile.load(try Data(contentsOf: url))
        #expect(file.scenarios.count >= 13)
        let playback: GesturePlayback = try GestureExpansion.playback(file)
        #expect(playback.scenarios.map(\.name) == file.scenarios.map(\.name))
        let known: Set<String> = Set(OracleTimeline.checkNames + ["faster-than", "probe"])
        for s in file.scenarios {
            #expect(!s.expect.isEmpty, "\(s.name) has no checks")
            for check in s.expect { #expect(known.contains(check.first ?? ""), "\(s.name): unknown check \(check)") }
        }
    }
}

@Suite struct GestureRegressionTests {
    private let file = GestureScenarioFile(scenarios: [
        GestureScenario(name: "slow", gesture: [], expect: [["moves-only"]]),
        GestureScenario(name: "fast", gesture: [], expect: [["moves-only"], ["faster-than", "slow", "3"]]),
        GestureScenario(name: "tap", gesture: [], expect: [["clicks", "1"]]),
        GestureScenario(name: "missing", gesture: [], expect: [["nothing"]]),
        GestureScenario(name: "offscreen", gesture: [], expect: [["nothing"]]),
    ])

    private var log: [OracleEvent] {
        events([
            .p(100, 100, 0),
            .c(GestureMarker.begin("slow")), .p(110, 100, 0), .p(120, 100, 0), .c(GestureMarker.end("slow")),
            .c(GestureMarker.begin("fast")), .p(200, 100, 0), .p(300, 100, 0), .c(GestureMarker.end("fast")),
            .c(GestureMarker.begin("tap")), .p(300, 100, 1), .p(300, 100, 0), .p(300, 100, 1), .p(300, 100, 0),
            .c(GestureMarker.end("tap")),
            .c(GestureMarker.error("offscreen") + "anchor touchpad is not on screen"),
            .c(GestureMarker.done),
        ])
    }

    @Test func eachScenarioIsCheckedOnItsOwnWindow() {
        let results: [GestureResult] = GestureRegression.evaluate(file, events: log)
        #expect(results.map(\.name) == ["slow", "fast", "tap", "missing", "offscreen"])
        #expect(results.map(\.passed) == [true, true, false, false, false])
        // The fast window starts where the slow one left the cursor.
        #expect(results[1].lines.last?.contains("travel 180 px vs 20 px") == true)
        #expect(results[2].lines.first?.hasPrefix("FAIL clicks 1") == true)
        #expect(results[2].steps.first == "press left (300,100)")
        #expect(results[3].lines.first?.contains("no begin/end markers") == true)
        #expect(results[4].lines.first?.contains("anchor touchpad is not on screen") == true)
    }

    @Test func fasterThanFailsBelowTheRatio() {
        let strict = GestureScenarioFile(scenarios: [
            GestureScenario(name: "slow", gesture: [], expect: [["moves-only"]]),
            GestureScenario(name: "fast", gesture: [], expect: [["faster-than", "slow", "20"]]),
        ])
        let results: [GestureResult] = GestureRegression.evaluate(strict, events: log)
        #expect(results.map(\.passed) == [true, false])
    }

    @Test func reportShowsFailuresWithTheirSteps() {
        let text: String = GestureRegression.report(GestureRegression.evaluate(file, events: log))
        #expect(text.contains("PASS  slow"))
        #expect(text.contains("FAIL  tap"))
        #expect(text.contains("        press left (300,100)"))
        #expect(text.hasSuffix("2/5 scenarios passed"))
    }
}
