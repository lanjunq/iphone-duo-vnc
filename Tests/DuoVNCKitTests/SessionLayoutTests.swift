import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

@Suite struct SessionLayoutTests {
    let items = ToolbarItem.layoutItems
    let aspect: CGFloat = 16.0 / 9.0

    /// Button frames in container coordinates.
    func buttons(_ s: SessionLayout) -> [CGRect] {
        let o = s.screen.toolbarFrame.origin
        return s.buttons.frames.values.map { $0.offsetBy(dx: o.x, dy: o.y) }
    }

    /// Invariants every layout must keep.
    func check(_ s: SessionLayout, obstructions: [CGRect] = []) {
        for t in s.touchpadRects {
            #expect(s.isLaptopPosture)
            #expect(t.width >= SessionLayout.minimumTouchpadSide && t.height >= SessionLayout.minimumTouchpadSide)
            #expect(s.screen.availableRect.insetBy(dx: -0.01, dy: -0.01).contains(t))
            #expect(!t.intersects(s.displayRect))
            for b in buttons(s) { #expect(!t.intersects(b)) }
            for o in obstructions { #expect(!t.intersects(o)) }
        }
        for b in buttons(s) {
            #expect(!s.isPointerArea(CGPoint(x: b.midX, y: b.midY)))
            #expect(!b.intersects(s.displayRect))
            for o in obstructions { #expect(!b.intersects(o)) }
        }
        // The fitted screen lies in the fit area, inside the display area, clear of every obstruction
        // and with room for its border.
        let inset = SessionLayout.desktopBorderInset
        #expect(s.displayRect.insetBy(dx: inset - 0.01, dy: inset - 0.01).contains(s.fitArea))
        #expect(s.fitArea.insetBy(dx: -0.01, dy: -0.01).contains(s.fitRect))
        for o in obstructions { #expect(!s.fitRect.intersects(o)) }
        let ratio = s.fitRect.width / s.fitRect.height
        #expect(abs(ratio - aspect) < 0.01)
    }

    @Test func innerPortraitDisplayIsEverythingAboveTheButtons() {
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951),
                                         safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                   items: items)
        check(s)
        #expect(!s.isLaptopPosture)
        #expect(s.buttons.fits)
        #expect(s.touchpadRects.isEmpty)
        let band = s.buttons.band.offsetBy(dx: s.screen.toolbarFrame.minX, dy: s.screen.toolbarFrame.minY)
        #expect(s.displayRect == CGRect(x: 0, y: 0, width: 669, height: band.minY - SessionLayout.touchpadGap))
        // The fitted screen is as wide as the display allows and centered in it.
        #expect(s.fitRect.width == 665)
        #expect(abs(s.fitRect.midY - s.displayRect.midY) < 0.5)
        // Blank display area above and below the screen takes trackpad gestures.
        #expect(s.region(at: CGPoint(x: 300, y: 20)) == .pointer)
        #expect(s.region(at: CGPoint(x: 300, y: s.fitRect.maxY + 40)) == .pointer)
        #expect(s.region(at: CGPoint(x: band.midX, y: band.midY)) == .none)
    }

    @Test func trackpadAnchorIsInTheLargestBlankPieceOfTheDisplayArea() {
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951),
                                         safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                   items: items)
        let p = try! #require(s.trackpadAnchor)
        #expect(s.region(at: p) == .pointer)
        #expect(!s.fitRect.insetBy(dx: -8, dy: -8).contains(p))
        #expect(s.displayRect.contains(p))
        // The blank area above and below the centered screen is the same size; either center will do.
        let above = CGRect(x: 0, y: 0, width: 669, height: s.fitRect.minY - 8)
        let below = CGRect(x: 0, y: s.fitRect.maxY + 8, width: 669, height: s.displayRect.maxY - s.fitRect.maxY - 8)
        #expect([CGPoint(x: above.midX, y: above.midY), CGPoint(x: below.midX, y: below.midY)].contains(p))
        // No blank room at all: no anchor.
        var full = s
        full.pictureRect = s.displayRect
        full.touchpadRects = []
        #expect(full.trackpadAnchor == nil)
        // The laptop posture's panel wins.
        var laptop = s
        laptop.touchpadRects = [CGRect(x: 10, y: 600, width: 300, height: 200), CGRect(x: 320, y: 600, width: 40, height: 40)]
        #expect(laptop.trackpadAnchor == CGPoint(x: 160, y: 700))
    }

    @Test func innerLandscapeHasNoSpareRoom() {
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 951, height: 669),
                                         safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                   items: items)
        check(s)
        #expect(s.touchpadRects.isEmpty)
        #expect(s.buttons.fits)
        #expect(s.buttons.lanes == 1)
        #expect(s.displayRect.width == 951)
    }

    @Test func outerPortraitDisplayReachesTheCameraCornerButTheFittedScreenAvoidsIt() {
        let occlusions = [CGRect(x: 399, y: 29, width: 37, height: 37), CGRect(x: 382, y: 0, width: 84, height: 82)]
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 466, height: 678),
                                         safeAreaInsets: LayoutInsets(top: 0, left: 0, bottom: 34, right: 84),
                                         obstructedRects: occlusions, remoteAspectRatio: aspect),
                                   items: items)
        check(s, obstructions: occlusions)
        #expect(s.buttons.fits)
        #expect(s.buttons.lanes == 1)
        // Buttons reach into the former safe-area column.
        #expect(buttons(s).map { $0.maxX }.max()! > 382)
        // The display area runs to the top and right screen edges, the camera corner included.
        #expect(s.displayRect.minX == 0 && s.displayRect.minY == 0 && s.displayRect.width == 466)
        #expect(s.displayRect.contains(CGPoint(x: 450, y: 90)))
        // Fitted: full width (minus the border inset), below the camera, centered in the rest.
        #expect(s.fitRect.width == 462)
        #expect(s.fitRect.minY >= 82)
        #expect(abs(s.fitRect.midY - (82 + s.displayRect.maxY - SessionLayout.desktopBorderInset) / 2) < 0.5)
        #expect(s.touchpadRects.isEmpty)
        // Touches on the camera do nothing; next to it they are trackpad.
        #expect(s.region(at: CGPoint(x: 420, y: 40)) == .none)
        #expect(s.region(at: CGPoint(x: 200, y: 40)) == .pointer)
    }

    @Test func withoutReportedCameraTheFittedScreenKeepsToTheSafeArea() {
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 466, height: 678),
                                         safeAreaInsets: LayoutInsets(top: 0, left: 0, bottom: 34, right: 84),
                                         remoteAspectRatio: aspect),
                                   items: items)
        check(s)
        #expect(s.displayRect.width == 466)
        #expect(s.fitRect.maxX <= 382)
    }

    @Test func laptopPostureUpperHalfIsTheViewRegion() {
        let fold = CGRect(x: 0, y: 456, width: 669, height: 39)
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951),
                                         safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                   divisions: [fold], items: items)
        check(s, obstructions: [fold])
        #expect(s.isLaptopPosture)
        #expect(s.displayRect == CGRect(x: 0, y: 0, width: 669, height: 456))
        #expect(s.fitRect.maxY < fold.minY)
        // Picture, the strip between it and the fold, and the top: one view region.
        #expect(s.region(at: CGPoint(x: 300, y: 200)) == .view)
        #expect(s.region(at: CGPoint(x: 300, y: 440)) == .view)
        #expect(s.region(at: CGPoint(x: 300, y: 10)) == .view)
        #expect(s.region(at: CGPoint(x: 300, y: 470)) == .none)
        // Below the fold: a touchpad panel first, then the buttons at the bottom edge.
        #expect(s.touchpadRects.count == 1)
        let pad = s.touchpadRects[0]
        #expect(pad.minY == fold.maxY)
        #expect(s.region(at: CGPoint(x: pad.midX, y: pad.midY)) == .pointer)
        #expect(buttons(s).allSatisfy { $0.minY > pad.maxY })
    }

    @Test func bookPostureIsLaidOutAsUnfolded() {
        let fold = CGRect(x: 456, y: 0, width: 39, height: 669)
        let input = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 951, height: 669),
                                       safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect)
        let folded = SessionLayout.make(input, divisions: [fold], items: items)
        let flat = SessionLayout.make(input, items: items)
        #expect(!folded.isLaptopPosture)
        #expect(folded.screen == flat.screen)
        #expect(folded.buttons == flat.buttons)
        #expect(folded.displayRect == flat.displayRect)
        #expect(folded.fitRect == flat.fitRect)
        // The screen spans the fold.
        #expect(folded.fitRect.minX < fold.minX && folded.fitRect.maxX > fold.maxX)
        #expect(folded.region(at: CGPoint(x: 470, y: 200)) == .pointer)
    }

    @Test func lockAndDisconnectAreVisibleInEveryLayout() {
        let camera = CGRect(x: 399, y: 29, width: 37, height: 37)
        let layouts: [(LayoutEngine.Input, [CGRect])] = [
            (.init(bounds: CGRect(x: 0, y: 0, width: 466, height: 678), safeAreaInsets: LayoutInsets(bottom: 34, right: 84),
                   obstructedRects: [camera, CGRect(x: 382, y: 0, width: 84, height: 82)], remoteAspectRatio: aspect), []),
            (.init(bounds: CGRect(x: 0, y: 0, width: 678, height: 466), safeAreaInsets: LayoutInsets(left: 84, bottom: 34),
                   obstructedRects: [CGRect(x: 29, y: 29, width: 37, height: 37), CGRect(x: 0, y: 0, width: 84, height: 82)],
                   remoteAspectRatio: aspect), []),
            (.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951), safeAreaInsets: LayoutInsets(bottom: 34),
                   remoteAspectRatio: aspect), [CGRect(x: 0, y: 456, width: 669, height: 39)]),
            (.init(bounds: CGRect(x: 0, y: 0, width: 951, height: 669), safeAreaInsets: LayoutInsets(bottom: 34),
                   remoteAspectRatio: aspect), [CGRect(x: 456, y: 0, width: 39, height: 669)]),
            (.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951), safeAreaInsets: LayoutInsets(bottom: 34),
                   remoteAspectRatio: aspect), []),
            (.init(bounds: CGRect(x: 0, y: 0, width: 951, height: 669), safeAreaInsets: LayoutInsets(bottom: 34),
                   remoteAspectRatio: aspect), []),
        ]
        for (input, divisions) in layouts {
            for keyboard: CGFloat in [0, 300] {
                var i = input
                i.keyboardHeight = keyboard
                let s = SessionLayout.make(i, divisions: divisions, items: items)
                // With the keyboard up the toolbar steps aside; the key strip has lock and disconnect.
                if keyboard > 0 {
                    #expect(s.toolbarHidden && s.buttons.frames.isEmpty, "toolbar shown in \(i.bounds.size), keyboard \(keyboard)")
                    continue
                }
                #expect(s.buttons.frames["lock"] != nil, "lock hidden in \(i.bounds.size), keyboard \(keyboard)")
                #expect(s.buttons.frames["disconnect"] != nil, "disconnect hidden in \(i.bounds.size), keyboard \(keyboard)")
            }
        }
    }

    @Test func lockBadgeSitsBelowTheScreenWhenThereIsRoom() {
        let tall = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951),
                                            safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                      items: items)
        let badge = tall.lockBadgeFrame(side: 28)
        #expect(badge.minY > tall.fitRect.maxY && tall.displayRect.contains(badge))
        let wide = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 951, height: 669),
                                            safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                      items: items)
        let inside = wide.lockBadgeFrame(side: 28)
        #expect(wide.fitRect.contains(inside))
    }

    @Test func outerLandscapeTakesTheSideColumnAndTheLargerDesktop() {
        let occlusions = [CGRect(x: 29, y: 29, width: 37, height: 37), CGRect(x: 0, y: 0, width: 84, height: 82)]
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 678, height: 466),
                                         safeAreaInsets: LayoutInsets(top: 0, left: 84, bottom: 34, right: 0),
                                         obstructedRects: occlusions, remoteAspectRatio: aspect),
                                   items: items)
        check(s, obstructions: occlusions)
        // With five positions both bars fit every key, so the larger desktop wins: a column on the right.
        #expect(s.screen.axis == .side)
        #expect(s.buttons.fits)
        #expect(s.fitRect.width > 615)
    }

    @Test func subtractAndMerge() {
        let r = CGRect(x: 0, y: 0, width: 100, height: 100)
        let pieces = SessionLayout.subtract(CGRect(x: 40, y: 40, width: 20, height: 20), from: [r])
        #expect(pieces.count == 4)
        let area: CGFloat = pieces.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        #expect(area == CGFloat(100 * 100 - 400))
        #expect(SessionLayout.subtract(CGRect(x: 200, y: 0, width: 5, height: 5), from: [r]) == [r])
        #expect(SessionLayout.subtract(r, from: [r]).isEmpty)
        let merged = SessionLayout.merge([CGRect(x: 0, y: 0, width: 10, height: 5), CGRect(x: 0, y: 5, width: 10, height: 5),
                                          CGRect(x: 10, y: 0, width: 4, height: 10)])
        #expect(merged == [CGRect(x: 0, y: 0, width: 14, height: 10)])
    }

    @Test func degenerateInputGivesNoTouchpad() {
        let s = SessionLayout.make(.init(bounds: .zero, remoteAspectRatio: .nan), items: items)
        #expect(s.touchpadRects.isEmpty)
        #expect(!s.isPointerArea(CGPoint(x: 5, y: 5)))
    }
}
