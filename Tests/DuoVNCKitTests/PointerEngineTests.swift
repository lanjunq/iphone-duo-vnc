import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

/// Remote 3840x2160 in a 960x540 view → fitScale exactly 0.25 points per pixel, offset 0.
func makeEngine(_ config: PointerEngineConfiguration = PointerEngineConfiguration()) -> PointerEngine {
    PointerEngine(viewport: Viewport(remoteSize: CGSize(width: 3840, height: 2160), viewSize: CGSize(width: 960, height: 540)),
                  configuration: config)
}

func pointerEvents(_ actions: [PointerAction]) -> [PointerAction] {
    actions.filter { if case .sendPointer = $0 { return true } else { return false } }
}

func hasViewportChange(_ actions: [PointerAction]) -> Bool {
    actions.contains { if case .viewportChanged = $0 { return true } else { return false } }
}

func lastPointer(_ actions: [PointerAction]) -> (Int, Int, PointerButtons)? {
    for a in actions.reversed() { if case let .sendPointer(x, y, b) = a { return (x, y, b) } }
    return nil
}

/// Feeds one finger: down at `from` (time `t0`), then evenly spaced straight-line samples (at most
/// 10 ms apart; a power-of-two count, so the steps are exact in binary floating point) at `speed`
/// points per second until it has travelled `d`, then (optionally) lifts at the last sample.
/// With the default slow speed (25 pt/s, below `slowSpeed`) and the fitted 0.25 pt/px test viewport,
/// one finger point moves the cursor exactly one remote pixel.
@discardableResult
func slide(_ e: inout PointerEngine, from: CGPoint = CGPoint(x: 500, y: 300), by d: CGVector,
           speed: CGFloat = 25, t0: TimeInterval = 100, lift: Bool = true) -> [PointerAction] {
    var out = e.oneFingerBegan(TouchSample(location: from, timestamp: t0))
    let length = (d.dx * d.dx + d.dy * d.dy).squareRoot()
    var n = 1
    while CGFloat(n) < length / (speed * 0.01) { n *= 2 }
    let dt = TimeInterval(length / speed) / TimeInterval(n)
    var last = TouchSample(location: from, timestamp: t0)
    for i in 1...n {
        last = TouchSample(location: CGPoint(x: from.x + d.dx * CGFloat(i) / CGFloat(n), y: from.y + d.dy * CGFloat(i) / CGFloat(n)),
                           timestamp: t0 + dt * TimeInterval(i))
        out += e.oneFingerMoved(last)
    }
    if lift { out += e.oneFingerEnded(last) }
    return out
}

/// A one-finger tap at `p` going down at `t` and lifting 80 ms later.
@discardableResult
func tap(_ e: inout PointerEngine, at p: CGPoint = CGPoint(x: 300, y: 200), t: TimeInterval = 100) -> [PointerAction] {
    e.oneFingerBegan(TouchSample(location: p, timestamp: t)) + e.oneFingerEnded(TouchSample(location: p, timestamp: t + 0.08))
}

func sample(_ x: CGFloat, _ y: CGFloat, _ t: TimeInterval) -> TouchSample {
    TouchSample(location: CGPoint(x: x, y: y), timestamp: t)
}

func presses(_ actions: [PointerAction]) -> Int {
    var count = 0
    var held: PointerButtons = []
    for a in actions {
        if case let .sendPointer(_, _, b) = a {
            if b.contains(.left) && !held.contains(.left) { count += 1 }
            held = b
        }
    }
    return count
}

@Suite struct PointerEngineBasics {
    @Test func initialState() {
        let e = makeEngine()
        #expect(e.mode == .idle)
        #expect(e.buttons.isEmpty)
        #expect(e.cursorPixel == (1920, 1080))
        #expect(e.viewport.isFitted)
        #expect(approx(e.cursorViewPoint, CGPoint(x: 480.125, y: 270.125)))
    }

    @Test func buttonBitsMatchRFB() {
        #expect(PointerButtons.left.rawValue == 1)
        #expect(PointerButtons.middle.rawValue == 2)
        #expect(PointerButtons.right.rawValue == 4)
    }
}

@Suite struct GainCurveTests {
    @Test func defaultCurve() {
        let c = PointerEngineConfiguration()
        #expect(c.gain(forSpeed: 0) == 0.25)
        #expect(c.gain(forSpeed: 50) == 0.25)
        #expect(approx(c.gain(forSpeed: 525), 1.375))      // halfway between 50 and 1000
        #expect(c.gain(forSpeed: 1000) == 2.5)
        #expect(c.gain(forSpeed: 100_000) == 2.5)
    }

    @Test func monotonicAndBounded() {
        let c = PointerEngineConfiguration()
        var previous: CGFloat = -1
        for v in stride(from: 0.0, through: 3000.0, by: 7.5) {
            let g = c.gain(forSpeed: CGFloat(v))
            #expect(g >= previous)
            #expect(g >= c.slowGain && g <= c.fastGain)
            previous = g
        }
    }

    @Test func badInputAndConfig() {
        let c = PointerEngineConfiguration()
        #expect(c.gain(forSpeed: .nan) == 0.25)
        #expect(c.gain(forSpeed: -500) == 0.25)
        #expect(c.gain(forSpeed: .infinity) == 0.25)
        #expect(PointerEngineConfiguration(slowGain: .nan).gain(forSpeed: 0) == 0)
        #expect(PointerEngineConfiguration(fastGain: -1).gain(forSpeed: 5000) == 0)
        // Degenerate speed range: a step at slowSpeed.
        let step = PointerEngineConfiguration(slowSpeed: 300, fastSpeed: 300)
        #expect(step.gain(forSpeed: 300) == 0.25)
        #expect(step.gain(forSpeed: 301) == 2.5)
    }
}

@Suite struct MoveTests {
    @Test func touchDownNeitherMovesNorSends() {
        var e = makeEngine()
        #expect(e.oneFingerBegan(sample(10, 10, 100)).isEmpty)
        #expect(e.mode == .tracking)
        #expect(e.cursorPixel == (1920, 1080))
        // Within the slop: still nothing.
        #expect(e.oneFingerMoved(sample(16, 15, 100.2)).isEmpty)
        #expect(e.mode == .tracking)
    }

    @Test func leavingSlopAppliesWholeTravelAndShowsLoupe() {
        var e = makeEngine()
        _ = e.oneFingerBegan(sample(500, 300, 100))
        #expect(e.oneFingerMoved(sample(504, 300, 100.16)).isEmpty)
        // 9 pt from touch-down at ~25 pt/s: slow gain 0.25 view pt per pt = 1 remote px per pt.
        let a = e.oneFingerMoved(sample(509, 300, 100.36))
        #expect(a == [.loupe(visible: true), .sendPointer(x: 1929, y: 1080, buttons: [])])
        #expect(e.mode == .moving)
        #expect(e.oneFingerMoved(sample(509, 296, 100.52)) == [.sendPointer(x: 1929, y: 1076, buttons: [])])
    }

    @Test func cursorDoesNotJumpToTheFinger() {
        var e = makeEngine()
        // Fingers far from the cursor in opposite corners: only the relative motion counts.
        slide(&e, from: CGPoint(x: 900, y: 500), by: CGVector(dx: -20, dy: 0))
        #expect(e.cursorPixel == (1900, 1080))
        let a = slide(&e, from: CGPoint(x: 10, y: 10), by: CGVector(dx: 0, dy: 12))
        #expect(e.cursorPixel == (1900, 1092))
        // Every event of the second stroke is at x 1900: no jump on touch-down.
        for case let .sendPointer(x, _, _) in a { #expect(x == 1900) }
    }

    @Test func strokesAccumulate() {
        var e = makeEngine()
        for _ in 0..<5 { slide(&e, by: CGVector(dx: 10, dy: 0)) }
        #expect(e.cursorPixel == (1970, 1080))
    }

    @Test func endDoesNotClick() {
        var e = makeEngine()
        let a = slide(&e, by: CGVector(dx: 20, dy: 10))
        #expect(a.last == .loupe(visible: false))
        #expect(presses(a) == 0)
        #expect(e.mode == .idle && e.buttons.isEmpty)
        #expect(e.cursorPixel == (1940, 1090))
    }

    @Test func slowMovementResolvesSinglePixels() {
        var e = makeEngine()
        _ = e.oneFingerBegan(sample(500, 300, 100))
        _ = e.oneFingerMoved(sample(509, 300, 100.4))    // past the slop: +9 px
        // 0.25 pt steps at 25 pt/s = 0.25 px each: one new pixel every 4 steps.
        var perStep: [[PointerAction]] = []
        for i in 1...8 { perStep.append(e.oneFingerMoved(sample(509 + 0.25 * CGFloat(i), 300, 100.4 + 0.01 * Double(i)))) }
        #expect(perStep[0].isEmpty && perStep[1].isEmpty && perStep[2].isEmpty)
        #expect(perStep[3] == [.sendPointer(x: 1930, y: 1080, buttons: [])])
        #expect(perStep[4].isEmpty && perStep[5].isEmpty && perStep[6].isEmpty)
        #expect(perStep[7] == [.sendPointer(x: 1931, y: 1080, buttons: [])])
    }

    @Test func fastStrokeTravelsFurtherThanSlowStroke() {
        var slow = makeEngine(), fast = makeEngine()
        slide(&slow, by: CGVector(dx: -100, dy: 0), speed: 25)
        slide(&fast, by: CGVector(dx: -100, dy: 0), speed: 2000)
        let slowTravel = 1920 - slow.cursor.x, fastTravel = 1920 - fast.cursor.x
        #expect(slowTravel == 100)                       // 0.25 gain: 100 pt → 25 view pt → 100 px
        #expect(fastTravel > 8 * slowTravel)             // close to the 2.5 gain (10x)
        #expect(fastTravel <= 10 * slowTravel + 1e-9)
    }

    @Test func normalSwipeCrossesMostOfTheInnerScreenDesktop() {
        // Inner display: 3840x2160 desktop fitted into 890 pt width.
        var e = PointerEngine(viewport: Viewport(remoteSize: CGSize(width: 3840, height: 2160),
                                                 viewSize: CGSize(width: 890, height: 500.625)))
        slide(&e, by: CGVector(dx: -1000, dy: 0), speed: 2000)   // park the cursor at the left edge
        #expect(e.cursorPixel.x == 0)
        // A 300 pt swipe in 0.25 s with a minimum-jerk speed profile, sampled at 120 Hz.
        let duration = 0.25, distance: CGFloat = 300, n = 30
        _ = e.oneFingerBegan(sample(100, 250, 200))
        for i in 1...n {
            let tau = CGFloat(i) / CGFloat(n)
            let x = 100 + distance * (10 * pow(tau, 3) - 15 * pow(tau, 4) + 6 * pow(tau, 5))
            _ = e.oneFingerMoved(sample(x, 250, 200 + duration * Double(i) / Double(n)))
        }
        _ = e.oneFingerEnded(sample(100 + distance, 250, 200 + duration))
        let travelledView = e.cursor.x * e.viewport.scale
        #expect(travelledView > 0.5 * 890)
        #expect(travelledView < 890)
    }

    @Test func clampsToRemoteBoundsWithoutWindUp() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: 50_000, dy: -50_000), speed: 100_000)
        #expect(e.cursorPixel == (3839, 0))
        // Moving back moves at once: the cursor is clamped, nothing accumulates past the edge.
        slide(&e, by: CGVector(dx: -10, dy: 10))
        #expect(e.cursorPixel == (3829, 10))
    }

    @Test func changedWithoutBeginIsIgnored() {
        var e = makeEngine()
        #expect(e.oneFingerMoved(sample(1, 1, 1)).isEmpty)
        #expect(e.oneFingerEnded(sample(1, 1, 1)).isEmpty)
        #expect(e.oneFingerCancelled().isEmpty)
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: 100)).isEmpty)
        #expect(e.scrollEnded().isEmpty)
        #expect(e.pinchChanged(scale: 2, centroid: .zero).isEmpty)
        #expect(e.pinchEnded().isEmpty)
        #expect(e.mode == .idle)
    }

    @Test func nonFiniteInputIgnored() {
        var e = makeEngine()
        #expect(e.oneFingerBegan(sample(.nan, 0, 1)).isEmpty)
        #expect(e.oneFingerBegan(sample(0, 0, .infinity)).isEmpty)
        #expect(e.mode == .idle)
        slide(&e, by: CGVector(dx: 20, dy: 0), lift: false)
        #expect(e.oneFingerMoved(sample(.nan, 0, 200)).isEmpty)
        #expect(e.cursorPixel == (1940, 1080))
        var g = makeEngine(PointerEngineConfiguration(slowGain: .nan, fastGain: .nan))
        slide(&g, by: CGVector(dx: 100, dy: 100))   // NaN gains are treated as 0
        #expect(g.cursorPixel == (1920, 1080))
    }

    @Test func zoomKeepsViewSpaceGainSoRemoteStepsGetFiner() {
        var e = makeEngine()
        _ = e.zoom(to: 4)   // zoom 4 → scale 1.0 pt/px
        #expect(approx(e.viewport.scale, 1.0))
        let start = e.cursor
        let startView = e.viewport.viewPoint(forRemote: start)
        slide(&e, by: CGVector(dx: 40, dy: 0))   // slow: 40 pt × 0.25 = 10 view pt = 10 px (4x finer than fitted)
        #expect(e.cursor.x - start.x == 10)
        #expect(approx(e.viewport.viewPoint(forRemote: e.cursor).x - startView.x, 10))
    }

    @Test func viewportFollowsCursorWhenZoomed() {
        var e = makeEngine()
        _ = e.zoom(to: 4)   // zoom 4 around cursor (1920,1080) → scale 1, cursor at the view center
        let vp0 = e.viewport
        #expect(e.followMargins == CGSize(width: 192, height: 108))   // 20% of 960 × 540
        // Slow 1000 pt stroke = 250 view pt right: the cursor stays in the free middle (480+250 < 768).
        var a = slide(&e, by: CGVector(dx: 1000, dy: 0))
        #expect(!hasViewportChange(a))
        // Further right it enters the outer ring and pushes the view along, staying on the ring's edge.
        a = slide(&e, by: CGVector(dx: 1000, dy: 0))
        #expect(hasViewportChange(a))
        #expect(e.viewport.offset.x < vp0.offset.x)
        let cv = e.viewport.viewPoint(forRemote: e.cursor)
        #expect(approx(cv.x, 960 - 192, 1e-6))
        checkInvariants(e.viewport)
    }

    @Test func followMarginsHaveAFloor() {
        let v = Viewport(remoteSize: CGSize(width: 3840, height: 2160), viewSize: CGSize(width: 150, height: 100))
        #expect(v.followMargins(fraction: 0.2, minimum: 40) == CGSize(width: 40, height: 40))
    }

    @Test func pinchEndBringsAnOutOfViewCursorBackWithoutClicking() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: -1520, dy: -680), speed: 40)   // cursor (400,400): view (100,100)
        _ = e.pinchBegan(centroid: CGPoint(x: 900, y: 500))
        _ = e.pinchChanged(scale: 4, centroid: CGPoint(x: 900, y: 500))
        let before = e.cursorViewPoint
        #expect(before.x < 0 || before.y < 0)
        let a = e.pinchEnded()
        #expect(pointerEvents(a).count == 1)
        #expect(lastPointer(a)!.2 == [])
        #expect(!hasViewportChange(a))
        let v = e.cursorViewPoint
        let m = e.followMargins
        #expect(v.x >= m.width - 1 && v.y >= m.height - 1 && v.x <= 960 - m.width + 1 && v.y <= 540 - m.height + 1)
        // A cursor still in view stays; without recall nothing moves.
        _ = e.pinchBegan(centroid: CGPoint(x: 480, y: 270))
        #expect(e.pinchEnded().isEmpty)
        var f = makeEngine()
        slide(&f, by: CGVector(dx: -1520, dy: -680), speed: 40)
        _ = f.pinchBegan(centroid: CGPoint(x: 900, y: 500))
        _ = f.pinchChanged(scale: 4, centroid: CGPoint(x: 900, y: 500))
        #expect(f.pinchEnded(recallCursor: false).isEmpty)
        #expect(f.cursorPixel == (400, 400))
    }

    @Test func onlyAnUnlockedTrackpadPinchRecallsTheCursor() {
        #expect(GestureRouter().recallsCursorAfterPinch(startedIn: .pointer))
        #expect(!GestureRouter().recallsCursorAfterPinch(startedIn: .view))
        #expect(!GestureRouter(inputLocked: true).recallsCursorAfterPinch(startedIn: .pointer))
    }

    @Test func loupeShowsOnlyOnSmallScreensBelowHalfAPointPerPixel() {
        let outer = CGSize(width: 466, height: 678), inner = CGSize(width: 951, height: 669)
        let iPhone = CGSize(width: 874, height: 402), laptop = CGSize(width: 669, height: 951)
        #expect(LoupeGeometry.isShown(screenSize: outer, viewportScale: 0.12))
        #expect(LoupeGeometry.isShown(screenSize: iPhone, viewportScale: 0.2))
        #expect(!LoupeGeometry.isShown(screenSize: inner, viewportScale: 0.12))
        #expect(!LoupeGeometry.isShown(screenSize: laptop, viewportScale: 0.12))
        // Zoomed until a remote pixel is half a point (outer screen, 4K Mac: about 4.1x).
        #expect(!LoupeGeometry.isShown(screenSize: outer, viewportScale: 0.5))
        #expect(!LoupeGeometry.isShown(screenSize: outer, viewportScale: .nan))
    }

    @Test func pointerEventPrecedesViewportChange() {
        var e = makeEngine()
        _ = e.zoom(to: 4)
        _ = e.oneFingerBegan(sample(500, 300, 100))
        let a = e.oneFingerMoved(sample(900, 300, 100.01))   // big fast jump past the margin
        #expect(hasViewportChange(a))
        #expect(a.first == .loupe(visible: true))
        if case .sendPointer = a[1] {} else { Issue.record("sendPointer should come before viewportChanged") }
    }

    @Test func noViewportChangeWhenFitted() {
        var e = makeEngine()
        let a = slide(&e, by: CGVector(dx: 3000, dy: 3000), speed: 3000)
        #expect(!hasViewportChange(a))
    }
}

@Suite struct TapTests {
    @Test func theEngineReportsWhetherATouchWasATap() {
        var e = makeEngine()
        let a = tap(&e)
        #expect(e.lastTouchWasTap)
        #expect(a.contains(.feedback(.click)))
        // A slide is not a tap; the loupe is wanted exactly while it moves the cursor.
        #expect(!e.wantsLoupe)
        _ = e.oneFingerBegan(sample(500, 300, 200))
        #expect(!e.wantsLoupe)
        _ = e.oneFingerMoved(sample(540, 300, 200.5))
        #expect(e.wantsLoupe)
        let b = e.oneFingerEnded(sample(540, 300, 201))
        #expect(!e.wantsLoupe && b.contains(.loupe(visible: false)))
        #expect(!e.lastTouchWasTap)
        // A long press without moving does not click either.
        _ = e.oneFingerBegan(sample(500, 300, 300))
        #expect(!e.oneFingerEnded(sample(500, 300, 302)).contains(.feedback(.click)))
        #expect(!e.lastTouchWasTap)
        // A lift the engine ignores (nothing under way) is not a tap.
        tap(&e, t: 400)
        #expect(e.oneFingerEnded(sample(300, 200, 401)).isEmpty)
        #expect(!e.lastTouchWasTap)
    }

    @Test func tapClicksAtTheCursorNotAtTheFinger() {
        var e = makeEngine()
        let a = tap(&e, at: CGPoint(x: 10, y: 500))
        #expect(a == [.sendPointer(x: 1920, y: 1080, buttons: []),
                      .sendPointer(x: 1920, y: 1080, buttons: [.left]),
                      .sendPointer(x: 1920, y: 1080, buttons: []),
                      .feedback(.click)])
        #expect(e.mode == .idle && e.buttons.isEmpty)
    }

    @Test func tapClicksAtAnyZoom() {
        for z: CGFloat in [1, 1.5, 2, 3.99, 4, 16] {
            var e = z == 1 ? makeEngine() : zoomed(makeEngine(), to: z)
            let p = e.cursorPixel
            let a = tap(&e, at: CGPoint(x: 5, y: 5))
            #expect(pointerEvents(a).contains(.sendPointer(x: p.x, y: p.y, buttons: [.left])))
            #expect(a.last == .feedback(.click))
        }
    }

    @Test func tapAfterMoveClicksWhereTheCursorWent() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: -20, dy: 30))
        let a = tap(&e, t: 200)
        #expect(a == [.sendPointer(x: 1900, y: 1110, buttons: [.left]),
                      .sendPointer(x: 1900, y: 1110, buttons: []), .feedback(.click)])
    }

    @Test func wobbleWithinSlopStillClicksAndDoesNotMove() {
        var e = makeEngine()
        _ = e.oneFingerBegan(sample(300, 200, 100))
        #expect(e.oneFingerMoved(sample(305, 196, 100.03)).isEmpty)
        let a = e.oneFingerEnded(sample(306, 195, 100.1))
        #expect(presses(a) == 1)
        #expect(e.cursorPixel == (1920, 1080))
    }

    @Test func holdingStillPressesNothing() {
        var e = makeEngine()
        _ = e.oneFingerBegan(sample(300, 200, 100))
        #expect(e.oneFingerMoved(sample(301, 200, 102)).isEmpty)
        #expect(e.oneFingerMoved(sample(302, 201, 105)).isEmpty)
        #expect(e.buttons.isEmpty)
        // Lifting after a long hold is not a tap.
        #expect(e.oneFingerEnded(sample(302, 201, 110)).isEmpty)
        #expect(e.mode == .idle)
    }

    @Test func holdThenSlideIsAMoveWithoutButtons() {
        var e = makeEngine()
        _ = e.oneFingerBegan(sample(300, 200, 100))
        _ = e.oneFingerMoved(sample(301, 200, 101))
        let a = e.oneFingerMoved(sample(312, 200, 101.5))
        #expect(e.mode == .moving)
        #expect(presses(a) == 0)
        #expect(lastPointer(a)! == (1932, 1080, []))
    }

    @Test func tapDurationLimit() {
        var e = makeEngine(PointerEngineConfiguration(tapMaxDuration: 0.2))
        _ = e.oneFingerBegan(sample(300, 200, 100))
        #expect(e.oneFingerEnded(sample(300, 200, 100.19)).last == .feedback(.click))
        _ = e.oneFingerBegan(sample(300, 200, 200))
        #expect(e.oneFingerEnded(sample(300, 200, 200.21)).isEmpty)
    }

    @Test func twoQuickTapsAreTwoClicksSentAtOnce() {
        var e = makeEngine()
        let first = tap(&e, t: 100)
        #expect(presses(first) == 1)          // the first click does not wait for a possible second tap
        let second = tap(&e, at: CGPoint(x: 305, y: 203), t: 100.2)
        #expect(second == [.sendPointer(x: 1920, y: 1080, buttons: [.left]),
                           .sendPointer(x: 1920, y: 1080, buttons: []), .feedback(.click)])
        #expect(e.buttons.isEmpty && e.mode == .idle)
    }

    @Test func secondFingerCancelsWithoutClicking() {
        var e = makeEngine()
        _ = e.oneFingerBegan(sample(300, 200, 100))
        #expect(e.oneFingerCancelled().isEmpty)
        #expect(e.mode == .idle)
        #expect(e.oneFingerEnded(sample(300, 200, 100.05)).isEmpty)   // a late end is ignored
        // Two-finger tap right after: a right click only.
        let a = e.twoFingerTap()
        #expect(a == [.sendPointer(x: 1920, y: 1080, buttons: []), .sendPointer(x: 1920, y: 1080, buttons: [.right]),
                      .sendPointer(x: 1920, y: 1080, buttons: []), .feedback(.rightClick)])
    }

    @Test func scrollStartingDuringTrackingDoesNotClick() {
        var e = makeEngine()
        _ = e.oneFingerBegan(sample(300, 200, 100))
        #expect(e.scrollBegan().isEmpty)
        #expect(e.mode == .scrolling)
        #expect(e.oneFingerEnded(sample(300, 200, 100.05)).isEmpty)
    }

    @Test func cancelDuringMoveHidesLoupe() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: 20, dy: 0), lift: false)
        #expect(e.oneFingerCancelled() == [.loupe(visible: false)])
        #expect(e.mode == .idle)
    }
}

/// Zooms the engine (around the cursor) to an exact relative zoom.
func zoomed(_ e: PointerEngine, to z: CGFloat) -> PointerEngine {
    var e = e
    _ = e.zoom(to: z)
    #expect(approx(e.viewport.zoomRelativeToFit, z, 1e-9))
    return e
}

@Suite struct TapDragTests {
    @Test func tapThenTouchAndSlideDragsFromTheCursor() {
        var e = makeEngine()
        _ = tap(&e, t: 100)                                         // lifts at 100.08
        #expect(e.oneFingerBegan(sample(310, 205, 100.25)).isEmpty) // nothing until it moves
        #expect(e.oneFingerMoved(sample(314, 205, 100.4)).isEmpty)  // within the slop
        var a = e.oneFingerMoved(sample(319, 205, 100.6))           // 9 pt: drag starts
        #expect(a == [.loupe(visible: true), .sendPointer(x: 1920, y: 1080, buttons: [.left]), .feedback(.dragBegan),
                      .sendPointer(x: 1929, y: 1080, buttons: [.left])])
        #expect(e.mode == .dragging && e.buttons == [.left])
        a = e.oneFingerMoved(sample(319, 215, 100.9))
        #expect(a == [.sendPointer(x: 1929, y: 1090, buttons: [.left])])
        a = e.oneFingerEnded(sample(319, 215, 101))
        #expect(a == [.loupe(visible: false), .sendPointer(x: 1929, y: 1090, buttons: []), .feedback(.dragEnded)])
        #expect(e.mode == .idle && e.buttons.isEmpty)
    }

    @Test func secondTouchWithoutMovingIsTheDoubleClicksSecondClick() {
        var e = makeEngine()
        let a = tap(&e, t: 100) + tap(&e, t: 100.25)
        #expect(presses(a) == 2)
        #expect(!a.contains(.feedback(.dragBegan)))
        #expect(e.buttons.isEmpty)
    }

    @Test func holdingTheSecondTouchStillPressesNothingUntilItMoves() {
        var e = makeEngine()
        _ = tap(&e, t: 100)
        _ = e.oneFingerBegan(sample(300, 200, 100.2))
        #expect(e.oneFingerMoved(sample(301, 200, 102)).isEmpty)
        #expect(e.buttons.isEmpty)
        let a = e.oneFingerMoved(sample(310, 200, 102.3))
        #expect(e.mode == .dragging)
        #expect(presses(a) == 1)
    }

    @Test func secondTouchTooLateIsAPlainMove() {
        var e = makeEngine()
        _ = tap(&e, t: 100)                                     // lifts at 100.08
        let a = slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 100.39)
        #expect(presses(a) == 0)
        #expect(e.cursorPixel == (1940, 1080))
    }

    @Test func secondTouchTooFarIsAPlainMove() {
        var e = makeEngine()
        _ = tap(&e, at: CGPoint(x: 300, y: 200), t: 100)
        let a = slide(&e, from: CGPoint(x: 300, y: 251), by: CGVector(dx: 20, dy: 0), t0: 100.2)
        #expect(presses(a) == 0)
    }

    @Test func intervalZeroDisablesDrag() {
        var e = makeEngine(PointerEngineConfiguration(tapDragInterval: 0))
        _ = tap(&e, t: 100)
        let a = slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 100.08)
        #expect(presses(a) == 0)
    }

    @Test func anythingElseBetweenTapAndTouchDisarmsDrag() {
        var e = makeEngine()
        _ = tap(&e, t: 100)
        _ = e.click()   // toolbar click
        let a = slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 100.15)
        #expect(presses(a) == 0)
        // And a move consumes the armed tap: a drag needs a fresh tap.
        _ = tap(&e, t: 200)
        slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 200.4)
        let b = slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 200.7)
        #expect(presses(b) == 0)
    }

    @Test func cancelDuringDragReleasesTheButton() {
        var e = makeEngine()
        _ = tap(&e, t: 100)
        slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 100.2, lift: false)
        #expect(e.mode == .dragging)
        #expect(e.oneFingerCancelled() == [.loupe(visible: false), .sendPointer(x: 1940, y: 1080, buttons: []), .feedback(.dragEnded)])
        #expect(e.buttons.isEmpty && e.mode == .idle)
    }

    @Test func pinchOrScrollDuringDragReleasesTheButton() {
        var e = makeEngine()
        _ = tap(&e, t: 100)
        slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 100.2, lift: false)
        let a = e.pinchBegan(centroid: CGPoint(x: 400, y: 200))
        #expect(a == [.loupe(visible: false), .sendPointer(x: 1940, y: 1080, buttons: []), .feedback(.dragEnded)])
        #expect(e.mode == .pinching && e.buttons.isEmpty)
        _ = e.pinchEnded()
        _ = tap(&e, t: 200)
        slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 200.2, lift: false)
        #expect(e.scrollBegan() == [.loupe(visible: false), .sendPointer(x: 1960, y: 1080, buttons: []), .feedback(.dragEnded)])
    }

    @Test func dragClampsAndKeepsTheButtonHeld() {
        var e = makeEngine()
        _ = tap(&e, t: 100)
        let a = slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 10_000, dy: -10_000), speed: 50_000, t0: 100.2, lift: false)
        #expect(lastPointer(a)! == (3839, 0, [.left]))
    }

    @Test func zoomedDragFollowsWithTheViewport() {
        var e = zoomed(makeEngine(), to: 4)
        _ = tap(&e, t: 100)
        let a = slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 1880, dy: 0), t0: 100.2, lift: false)
        #expect(hasViewportChange(a))
        #expect(e.buttons == [.left])
        #expect(approx(e.viewport.viewPoint(forRemote: e.cursor).x, 960 - 192, 1e-6))
    }
}

@Suite struct ClickTests {
    @Test func clickSendsMoveFirstTimeThenPressRelease() {
        var e = makeEngine()
        let a = e.click()
        #expect(a == [.sendPointer(x: 1920, y: 1080, buttons: []),
                      .sendPointer(x: 1920, y: 1080, buttons: [.left]),
                      .sendPointer(x: 1920, y: 1080, buttons: []),
                      .feedback(.click)])
        let b = e.click()
        #expect(b == [.sendPointer(x: 1920, y: 1080, buttons: [.left]),
                      .sendPointer(x: 1920, y: 1080, buttons: []),
                      .feedback(.click)])
    }

    @Test func clickAfterMoveIsAtCursor() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: -20, dy: -20))
        #expect(e.click() == [.sendPointer(x: 1900, y: 1060, buttons: [.left]),
                              .sendPointer(x: 1900, y: 1060, buttons: []),
                              .feedback(.click)])
    }

    @Test func doubleClick() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: -20, dy: -20))
        #expect(e.doubleClick() == [
            .sendPointer(x: 1900, y: 1060, buttons: [.left]), .sendPointer(x: 1900, y: 1060, buttons: []),
            .sendPointer(x: 1900, y: 1060, buttons: [.left]), .sendPointer(x: 1900, y: 1060, buttons: []),
            .feedback(.doubleClick)])
    }

    @Test func rightClickAndTwoFingerTap() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: -20, dy: -20))
        let expected: [PointerAction] = [.sendPointer(x: 1900, y: 1060, buttons: [.right]),
                                         .sendPointer(x: 1900, y: 1060, buttons: []), .feedback(.rightClick)]
        #expect(e.rightClick() == expected)
        #expect(e.twoFingerTap() == expected)   // at the cursor, not at a tap location
    }

    @Test func clickDuringDragReleasesFirst() {
        var e = makeEngine()
        _ = tap(&e, t: 100)
        slide(&e, from: CGPoint(x: 300, y: 200), by: CGVector(dx: 20, dy: 0), t0: 100.2, lift: false)
        let a = e.click()
        #expect(Array(a.prefix(3)) == [.loupe(visible: false), .sendPointer(x: 1940, y: 1080, buttons: []), .feedback(.dragEnded)])
        #expect(e.buttons.isEmpty)
        #expect(a.last == .feedback(.click))
    }
}

@Suite struct ScrollTests {
    // makeEngine: 3840x2160 fitted into 960x540 → 0.25 pt per remote pixel, so one finger point is
    // 4 remote pixels; with the default scrollGain 2 that is 8 pixels = 4 wheel clicks of 2 pixels.

    @Test func contentMovesTwiceTheFingerTravel() {
        var e = makeEngine()
        #expect(e.scrollBegan().isEmpty)
        #expect(e.mode == .scrolling)
        // Fingers up 20 pt = 80 remote px, ×2 = 160 px → wheel DOWN 80 clicks (cap 100).
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -20)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: 80, buttons: [])])
        // Reversal: down 5 pt → wheel up 20.
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: 5)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: -20, buttons: [])])
        #expect(e.scrollEnded().isEmpty)
        #expect(e.mode == .idle)
    }

    @Test func gainOneFollowsTheFingers() {
        var e = makeEngine(PointerEngineConfiguration(scrollGain: 1))
        _ = e.scrollBegan()
        // Fingers up 30 pt = 120 remote px → 60 clicks of 2 px: the content moves exactly as far.
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -30)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: 60, buttons: [])])
        #expect(e.scrollChanged(by: CGVector(dx: -5, dy: 0)) == [.sendScroll(x: 1920, y: 1080, deltaX: 10, deltaY: 0, buttons: [])])
    }

    @Test func subClickTravelAccumulates() {
        var e = makeEngine()
        _ = e.scrollBegan()
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -0.15)).isEmpty)   // 0.6 click
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -0.15)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: 1, buttons: [])])
    }

    @Test func traditionalScrolling() {
        var e = makeEngine(PointerEngineConfiguration(naturalScrolling: false))
        _ = e.scrollBegan()
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -12)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: -48, buttons: [])])
        #expect(e.scrollChanged(by: CGVector(dx: 12, dy: 0)) == [.sendScroll(x: 1920, y: 1080, deltaX: 48, deltaY: 0, buttons: [])])
    }

    @Test func horizontalMatchesVertical() {
        var e = makeEngine()
        _ = e.scrollBegan()
        // Fingers left → content left → wheel RIGHT, same rate as vertical.
        #expect(e.scrollChanged(by: CGVector(dx: -18, dy: 0)) == [.sendScroll(x: 1920, y: 1080, deltaX: 72, deltaY: 0, buttons: [])])
        #expect(e.scrollChanged(by: CGVector(dx: 3, dy: -3)) == [.sendScroll(x: 1920, y: 1080, deltaX: -12, deltaY: 12, buttons: [])])
    }

    @Test func zoomedInSendsProportionallyFewerClicks() {
        var e = makeEngine()   // zoom 4 → 1 pt per remote pixel
        _ = e.zoom(to: 4)
        #expect(abs(e.viewport.scale - 1) < 1e-9)
        _ = e.scrollBegan()
        // 30 pt = 30 px, ×2 = 60 px → 30 clicks (a quarter of the 120 at fit).
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -30)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: 30, buttons: [])])
    }

    @Test func remotePixelsPerStepIsConfigurable() {
        var e = makeEngine(PointerEngineConfiguration(scrollRemotePixelsPerStep: 1))
        _ = e.scrollBegan()
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -10)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: 80, buttons: [])])
    }

    @Test func clicksBeyondTheCapAreCarriedNotDropped() {
        var e = makeEngine()
        _ = e.scrollBegan()
        // 50 pt = 200 clicks: 100 now, the rest with the next update.
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -50)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: 100, buttons: [])])
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -1)) == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: 100, buttons: [])])
        #expect(e.scrollEnded() == [.sendScroll(x: 1920, y: 1080, deltaX: 0, deltaY: 4, buttons: [])])
    }

    @Test func endFlushesTheBacklogInChunks() {
        var e = makeEngine()
        _ = e.scrollBegan()
        _ = e.scrollChanged(by: CGVector(dx: 30, dy: -80))   // fingers right → wheel LEFT 120; up → DOWN 320
        let rest = e.scrollEnded()
        var total = (x: 0, y: 0)
        for a in rest {
            guard case .sendScroll(_, _, let dx, let dy, _) = a else { Issue.record("unexpected \(a)"); continue }
            #expect(abs(dx) <= 100 && abs(dy) <= 100)
            total.x += dx; total.y += dy
        }
        #expect(total.x == -20 && total.y == 220)   // 120 - 100 and 320 - 100 still owed
        #expect(e.mode == .idle)
    }

    @Test func halfScreenSwipeOnTheInnerDisplay() {
        // 3840x2160 fitted to a 669 pt wide portrait view; half the height (475 pt) in 8 pt updates.
        var e = PointerEngine(viewport: Viewport(remoteSize: CGSize(width: 3840, height: 2160), viewSize: CGSize(width: 669, height: 951)))
        _ = e.scrollBegan()
        var actions: [PointerAction] = []
        for _ in 0..<59 { actions += e.scrollChanged(by: CGVector(dx: 0, dy: -8)) }
        actions += e.scrollChanged(by: CGVector(dx: 0, dy: -3))
        actions += e.scrollEnded()
        var clicks = 0
        for case .sendScroll(_, _, _, let dy, _) in actions {
            #expect(dy <= 100)
            clicks += dy
        }
        // 475 pt / (669/3840 pt per px) = 2726 px, ×2 = 5453 px = 2726 clicks of 2 px.
        #expect(clicks == 2726)
    }

    @Test func remainderDiscardedOnEnd() {
        var e = makeEngine()
        _ = e.scrollBegan()
        _ = e.scrollChanged(by: CGVector(dx: 0, dy: -0.2))
        #expect(e.scrollEnded().isEmpty)
        _ = e.scrollBegan()
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -0.2)).isEmpty)
    }

    @Test func scrollAtCursorAfterMove() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: -20, dy: -20))
        _ = e.scrollBegan()
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -1)) == [.sendScroll(x: 1900, y: 1060, deltaX: 0, deltaY: 4, buttons: [])])
    }

    @Test func badConfigOrInput() {
        var e = makeEngine(PointerEngineConfiguration(scrollRemotePixelsPerStep: 0))
        _ = e.scrollBegan()
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -100)).isEmpty)
        for gain in [0, -1, CGFloat.nan] {
            var z = makeEngine(PointerEngineConfiguration(scrollGain: gain))
            _ = z.scrollBegan()
            #expect(z.scrollChanged(by: CGVector(dx: 0, dy: -100)).isEmpty)
        }
        var f = makeEngine()
        _ = f.scrollBegan()
        #expect(f.scrollChanged(by: CGVector(dx: CGFloat.nan, dy: -100)).isEmpty)
        #expect(f.scrollChanged(by: CGVector(dx: 0, dy: -1)).count == 1)   // remainder not poisoned
        // Absurd travel is bounded instead of queueing billions of clicks.
        var g = makeEngine()
        _ = g.scrollBegan()
        _ = g.scrollChanged(by: CGVector(dx: 0, dy: -1e12))
        #expect(g.scrollEnded().count <= 200)
    }

    @Test func scrollDoesNotMoveCursor() {
        var e = makeEngine()
        _ = e.scrollBegan()
        _ = e.scrollChanged(by: CGVector(dx: 50, dy: 50))
        #expect(e.cursorPixel == (1920, 1080))
    }
}

@Suite struct PinchTests {
    @Test func aCentroidOutsideTheViewCountsAsTheNearestPointOfIt() {
        // 960 x 540 view: (-200, 600) clamps to (0, 540), (1200, -50) to (960, 0).
        for (outside, edge) in [(CGPoint(x: -200, y: 600), CGPoint(x: 0, y: 540)),
                                (CGPoint(x: 1200, y: -50), CGPoint(x: 960, y: 0))] {
            var a = makeEngine(), b = makeEngine()
            _ = a.pinchBegan(centroid: outside)
            _ = b.pinchBegan(centroid: edge)
            #expect(a.pinchChanged(scale: 2, centroid: outside) == b.pinchChanged(scale: 2, centroid: edge))
            #expect(a.viewport == b.viewport)
            #expect(a.pinchChanged(scale: 3, centroid: CGPoint(x: outside.x + 30, y: outside.y))
                    == b.pinchChanged(scale: 3, centroid: CGPoint(x: min(max(edge.x + 30, 0), 960), y: edge.y)))
            #expect(a.viewport == b.viewport)
        }
    }

    @Test func pinchZoomsAroundCentroid() {
        var e = makeEngine()
        let c = CGPoint(x: 300, y: 200)
        let r0 = e.viewport.remotePoint(forView: c)
        #expect(e.pinchBegan(centroid: c).isEmpty)
        let a = e.pinchChanged(scale: 2, centroid: c)
        #expect(a == [.viewportChanged(e.viewport)])
        #expect(approx(e.viewport.zoomRelativeToFit, 2))
        #expect(approx(e.viewport.remotePoint(forView: c), r0, 1e-6))
        _ = e.pinchChanged(scale: 4, centroid: c)     // cumulative scale 4 → relative zoom 4
        #expect(approx(e.viewport.zoomRelativeToFit, 4))
        #expect(approx(e.viewport.remotePoint(forView: c), r0, 1e-6))
        _ = e.pinchEnded()
        #expect(e.mode == .idle)
    }

    @Test func pinchCentroidPans() {
        var e = makeEngine()
        _ = e.pinchBegan(centroid: CGPoint(x: 480, y: 270))
        _ = e.pinchChanged(scale: 4, centroid: CGPoint(x: 480, y: 270))
        let o = e.viewport.offset
        let r = e.viewport.remotePoint(forView: CGPoint(x: 480, y: 270))
        _ = e.pinchChanged(scale: 4, centroid: CGPoint(x: 500, y: 260))   // move +20,-10 without scaling
        #expect(approx(e.viewport.offset.x, o.x + 20) && approx(e.viewport.offset.y, o.y - 10))
        // Content follows the fingers: the remote point stays under the centroid.
        #expect(approx(e.viewport.remotePoint(forView: CGPoint(x: 500, y: 260)), r, 1e-6))
        checkInvariants(e.viewport)
    }

    @Test func pinchOutBelowFitClamps() {
        var e = makeEngine()
        _ = e.pinchBegan(centroid: CGPoint(x: 100, y: 100))
        #expect(e.pinchChanged(scale: 0.3, centroid: CGPoint(x: 100, y: 100)).isEmpty)  // already fitted
        #expect(e.viewport.isFitted)
        #expect(e.pinchChanged(scale: 0, centroid: .zero).isEmpty)
        #expect(e.pinchChanged(scale: -1, centroid: .zero).isEmpty)
        #expect(e.pinchChanged(scale: .nan, centroid: .zero).isEmpty)
    }

    @Test func pinchDoesNotMoveCursorOrSend() {
        var e = makeEngine()
        _ = e.pinchBegan(centroid: CGPoint(x: 100, y: 100))
        let a = e.pinchChanged(scale: 3, centroid: CGPoint(x: 120, y: 90))
        #expect(pointerEvents(a).isEmpty)
        #expect(e.cursorPixel == (1920, 1080))
    }
}

@Suite struct ViewportCommandTests {
    @Test func zoomStepsGoThroughTheLevelsAroundTheCursorAndSendNothing() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: -1520, dy: -680), speed: 40)   // cursor (400,400)
        #expect(e.cursorPixel == (400, 400))
        #expect(!e.canZoomOut && e.canZoomIn)
        #expect(e.zoomStep(in: false).isEmpty)
        var seen: [CGFloat] = []
        for _ in 0..<4 {
            let a = e.zoomStep(in: true)
            #expect(a.count == 1 && hasViewportChange(a))
            seen.append(e.viewport.zoomRelativeToFit)
            #expect(e.viewport.visibleRemoteRect.contains(e.cursor))
        }
        #expect(seen.map { ($0 * 10).rounded() / 10 } == [1.5, 2, 2.5, 3])
        #expect(!e.canZoomIn && e.canZoomOut)
        #expect(e.zoomStep(in: true).isEmpty)
        for _ in 0..<4 { _ = e.zoomStep(in: false) }
        #expect(e.viewport.isFitted)
        #expect(e.fit().isEmpty)   // already fitted
    }

    @Test func zoomStepKeepsTheCursorWhereItIsOnScreen() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: 400, dy: 200), speed: 40)   // cursor (2320,1280), view (580,320)
        let before = e.cursorViewPoint
        _ = e.zoomStep(in: true)
        #expect(approx(e.cursorViewPoint.x, before.x, 0.5) && approx(e.cursorViewPoint.y, before.y, 0.5))
    }

    @Test func zoomStepAfterAPinchGoesToTheNeighbouringLevel() {
        var e = zoomed(makeEngine(), to: 2.2)
        _ = e.zoomStep(in: true)
        #expect(approx(e.viewport.zoomRelativeToFit, 2.5))
        e = zoomed(makeEngine(), to: 2.2)
        _ = e.zoomStep(in: false)
        #expect(approx(e.viewport.zoomRelativeToFit, 2))
        e = zoomed(makeEngine(), to: 5)
        #expect(!e.canZoomIn)
        _ = e.zoomStep(in: false)
        #expect(approx(e.viewport.zoomRelativeToFit, 3))
    }

    @Test func zoomLevelLabels() {
        #expect(ZoomSteps.label(1) == "1×")
        #expect(ZoomSteps.label(1.5) == "1.5×")
        #expect(ZoomSteps.label(3.04) == "3×")
        #expect(ZoomSteps.label(3.66) == "3.7×")
        #expect(ZoomSteps.above(2.995) == nil)
        #expect(ZoomSteps.below(1.005) == nil)
    }

    @Test func setRemoteSizeClampsCursor() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: 5000, dy: 5000), speed: 5000)
        #expect(e.cursorPixel == (3839, 2159))
        let a = e.setRemoteSize(CGSize(width: 1920, height: 1080))
        #expect(a == [.viewportChanged(e.viewport)])
        #expect(e.cursorPixel == (1919, 1079))
        // Next click re-sends the position first (lastSent was invalidated).
        #expect(e.click().first == .sendPointer(x: 1919, y: 1079, buttons: []))
    }

    @Test func setViewSize() {
        var e = makeEngine()
        #expect(e.setViewSize(CGSize(width: 960, height: 540)).isEmpty)
        let a = e.setViewSize(CGSize(width: 678, height: 381))
        #expect(a == [.viewportChanged(e.viewport)])
        #expect(e.viewport.isFitted)
        // Zoomed: cursor stays visible after a resize.
        _ = e.zoom(to: 4)
        _ = e.setViewSize(CGSize(width: 300, height: 200))
        let cv = e.viewport.viewPoint(forRemote: e.cursor)
        #expect(cv.x >= 0 && cv.x <= 300 && cv.y >= 0 && cv.y <= 200)
    }

    @Test func invalidViewportIgnoresInput() {
        var e = PointerEngine(viewport: Viewport(remoteSize: .zero, viewSize: CGSize(width: 100, height: 100)))
        #expect(e.cursorPixel == (0, 0))
        #expect(tap(&e).isEmpty)
        #expect(e.oneFingerBegan(sample(5, 5, 1)).isEmpty)
        #expect(e.click().isEmpty)
        #expect(e.mode == .idle)
    }

    @Test func hugeRemoteSizeDoesNotTrap() {
        var e = PointerEngine(viewport: Viewport(remoteSize: CGSize(width: 1e30, height: 1e30), viewSize: CGSize(width: 100, height: 100)))
        let a = tap(&e, at: CGPoint(x: 99, y: 99))
        #expect(lastPointer(a)! == (65535, 65535, []))
        #expect(presses(a) == 1)
    }
}
