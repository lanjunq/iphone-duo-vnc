import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

private func keyCombos(_ actions: [PointerAction]) -> [KeyCombo] {
    actions.compactMap { if case .sendKeys(let combo) = $0 { return combo } else { return nil } }
}

private func fingersAt(_ x: CGFloat, _ y: CGFloat, _ t: TimeInterval = 100) -> TouchSample {
    TouchSample(location: CGPoint(x: x, y: y), timestamp: t)
}

/// Moves the centroid of `fingers` fingers from `from` by `d` in `steps` even samples; returns every action.
@discardableResult
private func swipe(_ e: inout PointerEngine, fingers: Int = 3, from: CGPoint = CGPoint(x: 400, y: 300),
                   by d: CGVector, steps: Int = 20, begin: Bool = true, end: Bool = true) -> [PointerAction] {
    var out: [PointerAction] = begin ? e.multiFingerBegan(fingersAt(from.x, from.y), fingers: fingers) : []
    for i in 1...steps {
        let f = CGFloat(i) / CGFloat(steps)
        out += e.multiFingerMoved(fingersAt(from.x + d.dx * f, from.y + d.dy * f, 100 + 0.01 * Double(i)), fingers: fingers)
    }
    if end { out += e.multiFingerEnded() }
    return out
}

@Suite struct TrackpadSwipeShortcutTests {
    @Test func shortcutsFollowTheMacTrackpad() {
        #expect(TrackpadSwipe.up.keyCombo == KeyCombo([.control], .up))
        #expect(TrackpadSwipe.down.keyCombo == KeyCombo([.control], .down))
        // Fingers moving left bring in the space on the right, like a Mac trackpad.
        #expect(TrackpadSwipe.left.keyCombo == KeyCombo([.control], .right))
        #expect(TrackpadSwipe.right.keyCombo == KeyCombo([.control], .left))
    }

    @Test func toolbarSwipesShareTheDefinition() {
        #expect(ControlAction.swipeUp.keyCombo == TrackpadSwipe.up.keyCombo)
        #expect(ControlAction.swipeDown.keyCombo == TrackpadSwipe.down.keyCombo)
    }
}

@Suite struct MultiFingerSwipeTests {
    @Test func eachDirectionPressesItsShortcutOnce() {
        let cases: [(CGVector, TrackpadSwipe)] = [
            (CGVector(dx: 0, dy: -120), .up), (CGVector(dx: 0, dy: 120), .down),
            (CGVector(dx: -120, dy: 0), .left), (CGVector(dx: 120, dy: 0), .right),
        ]
        for (d, expected) in cases {
            var e = makeEngine()
            let out = swipe(&e, by: d)
            #expect(keyCombos(out) == [expected.keyCombo], "\(expected)")
            #expect(out.contains(.feedback(.swipe)))
            #expect(pointerEvents(out).isEmpty)
            #expect(e.mode == .idle)
        }
    }

    @Test func firesOnceTheThresholdIsCrossedNotAtLift() {
        var e = makeEngine()
        _ = e.multiFingerBegan(fingersAt(400, 300), fingers: 3)
        #expect(keyCombos(e.multiFingerMoved(fingersAt(400, 251), fingers: 3)).isEmpty)
        #expect(keyCombos(e.multiFingerMoved(fingersAt(400, 250), fingers: 3)) == [TrackpadSwipe.up.keyCombo])
        // Further travel, and reversing, within the same swipe press nothing more.
        #expect(keyCombos(e.multiFingerMoved(fingersAt(400, 100), fingers: 3)).isEmpty)
        #expect(keyCombos(e.multiFingerMoved(fingersAt(400, 500), fingers: 3)).isEmpty)
        #expect(e.multiFingerEnded().isEmpty)
    }

    @Test func diagonalTravelPressesNothingUntilOneAxisDominates() {
        var e = makeEngine()
        let out = swipe(&e, by: CGVector(dx: 90, dy: -90))
        #expect(keyCombos(out).isEmpty)
        // A slight slant is still a swipe (at least twice as far along one axis).
        var f = makeEngine()
        #expect(keyCombos(swipe(&f, by: CGVector(dx: 30, dy: -100))) == [TrackpadSwipe.up.keyCombo])
    }

    @Test func shortTravelAndTapPressNothing() {
        var e = makeEngine()
        #expect(swipe(&e, by: CGVector(dx: 0, dy: -40)).isEmpty)
        // A three-finger tap: down and up in place. No click, no right click.
        var t = makeEngine()
        var out = t.multiFingerBegan(fingersAt(400, 300), fingers: 3)
        out += t.multiFingerMoved(fingersAt(401, 301), fingers: 3)
        out += t.multiFingerEnded()
        #expect(out.isEmpty)
    }

    @Test func fewerThanThreeFingersDoNotStartASwipe() {
        var e = makeEngine()
        #expect(e.multiFingerBegan(fingersAt(400, 300), fingers: 2).isEmpty)
        #expect(e.mode == .idle)
        #expect(e.multiFingerMoved(fingersAt(400, 100), fingers: 2).isEmpty)
    }

    @Test func fourFingersSwipeToo() {
        var e = makeEngine()
        #expect(keyCombos(swipe(&e, fingers: 4, by: CGVector(dx: 0, dy: 120))) == [TrackpadSwipe.down.keyCombo])
    }

    @Test func aChangingFingerCountReBasesInsteadOfJumping() {
        // A finger lifting (or landing) moves the centroid by a finger's share of the spread; that jump
        // is not travel.
        var e = makeEngine()
        _ = e.multiFingerBegan(fingersAt(400, 300), fingers: 3)
        _ = e.multiFingerMoved(fingersAt(400, 270), fingers: 3)          // 30 pt up
        #expect(e.multiFingerMoved(fingersAt(400, 200), fingers: 4).isEmpty) // a fourth lands: jump ignored
        #expect(keyCombos(e.multiFingerMoved(fingersAt(400, 180), fingers: 4)) == [TrackpadSwipe.up.keyCombo]) // 30 + 20
    }

    @Test func travelWithTooFewFingersLeftDoesNotCount() {
        var e = makeEngine()
        _ = e.multiFingerBegan(fingersAt(400, 300), fingers: 3)
        _ = e.multiFingerMoved(fingersAt(400, 280), fingers: 3)
        // Down to two fingers: still the swipe's touch sequence, but their travel does not count.
        #expect(e.multiFingerMoved(fingersAt(400, 260), fingers: 2).isEmpty)
        #expect(e.multiFingerMoved(fingersAt(400, 100), fingers: 2).isEmpty)
        #expect(e.mode == .swiping)
        // And the two fingers left neither scroll, pinch nor right-click.
        #expect(e.scrollBegan().isEmpty)
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -200)).isEmpty)
        #expect(e.scrollEnded().isEmpty)
        #expect(e.pinchBegan(centroid: CGPoint(x: 400, y: 300)).isEmpty)
        #expect(e.pinchChanged(scale: 2, centroid: CGPoint(x: 400, y: 300)).isEmpty)
        #expect(e.twoFingerTap().isEmpty)
        #expect(e.viewport.zoomRelativeToFit == 1)
        #expect(e.multiFingerEnded().isEmpty)
        #expect(e.mode == .idle)
    }

    @Test func aThirdFingerEndsATwoFingerScroll() {
        var e = makeEngine()
        _ = e.scrollBegan()
        let scrolled = e.scrollChanged(by: CGVector(dx: 0, dy: -40))
        #expect(scrolled.contains { if case .sendScroll = $0 { return true } else { return false } })
        _ = e.scrollChanged(by: CGVector(dx: 0, dy: -0.3))           // a fraction of a click owed
        #expect(e.multiFingerBegan(fingersAt(400, 300), fingers: 3).isEmpty)
        #expect(e.mode == .swiping)
        // The pan recognizer keeps reporting its two fingers: no more scrolling, nothing flushed.
        #expect(e.scrollChanged(by: CGVector(dx: 0, dy: -60)).isEmpty)
        #expect(e.scrollEnded().isEmpty)
        let out = swipe(&e, from: CGPoint(x: 400, y: 300), by: CGVector(dx: 0, dy: 100), begin: false)
        #expect(keyCombos(out) == [TrackpadSwipe.down.keyCombo])
        #expect(!out.contains { if case .sendScroll = $0 { return true } else { return false } })
    }

    @Test func aThirdFingerEndsAPinchWithoutRecallingTheCursor() {
        var e = makeEngine()
        _ = e.pinchBegan(centroid: CGPoint(x: 480, y: 270))
        _ = e.pinchChanged(scale: 2, centroid: CGPoint(x: 480, y: 270))
        let zoom = e.viewport.zoomRelativeToFit
        _ = e.multiFingerBegan(fingersAt(480, 270), fingers: 3)
        #expect(e.pinchChanged(scale: 3, centroid: CGPoint(x: 480, y: 270)).isEmpty)
        #expect(e.pinchEnded().isEmpty)
        #expect(e.viewport.zoomRelativeToFit == zoom)
    }

    @Test func aThirdFingerDuringADragReleasesTheButton() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: 0, dy: 0))                           // a tap
        slide(&e, by: CGVector(dx: 40, dy: 0), t0: 100.2, lift: false)  // tap-and-a-half drag
        #expect(e.mode == .dragging && e.buttons == .left)
        // The one-finger touch is cancelled when more fingers land; the swipe begins from nothing held.
        _ = e.oneFingerCancelled()
        let out = e.multiFingerBegan(fingersAt(400, 300), fingers: 3)
        #expect(out.isEmpty)
        #expect(e.buttons.isEmpty)
    }

    @Test func aSwipeIsNotTheFirstTapOfATapAndAHalf() {
        var e = makeEngine()
        slide(&e, by: CGVector(dx: 0, dy: 0))                            // tap
        swipe(&e, by: CGVector(dx: 0, dy: -10))                          // three-finger touch, no swipe
        // The next one-finger touch moves the cursor; it is not a drag.
        let out = slide(&e, by: CGVector(dx: 40, dy: 0), t0: 100.25)
        #expect(!pointerEvents(out).contains { if case .sendPointer(_, _, let b) = $0 { return !b.isEmpty } else { return false } })
    }

    @Test func aNewOneFingerTouchEndsASwipeWhoseEndWasLost() {
        var e = makeEngine()
        _ = e.multiFingerBegan(fingersAt(400, 300), fingers: 3)
        _ = e.oneFingerBegan(fingersAt(400, 300, 101))
        #expect(e.mode == .tracking)
        let out = e.oneFingerEnded(fingersAt(400, 300, 101.05))
        #expect(out.contains(.feedback(.click)))
    }

    @Test func cancelEndsTheSwipe() {
        var e = makeEngine()
        _ = e.multiFingerBegan(fingersAt(400, 300), fingers: 3)
        #expect(e.cancel().isEmpty)
        #expect(e.mode == .idle)
        #expect(e.multiFingerMoved(fingersAt(400, 100), fingers: 3).isEmpty)
    }

    @Test func badInputIsIgnored() {
        var e = makeEngine()
        #expect(e.multiFingerBegan(fingersAt(.nan, 300), fingers: 3).isEmpty)
        #expect(e.mode == .idle)
        _ = e.multiFingerBegan(fingersAt(400, 300), fingers: 3)
        #expect(e.multiFingerMoved(fingersAt(400, .infinity), fingers: 3).isEmpty)
        #expect(keyCombos(e.multiFingerMoved(fingersAt(400, 200), fingers: 3)) == [TrackpadSwipe.up.keyCombo])
        var bad = PointerEngineConfiguration()
        bad.swipeDistance = 0
        var z = makeEngine(bad)
        #expect(swipe(&z, by: CGVector(dx: 0, dy: -300)).isEmpty)
    }
}
