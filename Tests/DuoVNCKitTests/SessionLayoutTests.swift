import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

@Suite struct SessionLayoutTests {
    let items = ToolbarCommand.layoutItems
    let aspect: CGFloat = 16.0 / 9.0

    /// Button frames in container coordinates.
    func buttons(_ s: SessionLayout) -> [CGRect] {
        let o = s.screen.toolbarFrame.origin
        return s.buttons.frames.values.map { $0.offsetBy(dx: o.x, dy: o.y) }
    }

    /// Invariants every layout must keep.
    func check(_ s: SessionLayout, obstructions: [CGRect] = []) {
        for t in s.touchpadRects {
            #expect(t.width >= SessionLayout.minimumTouchpadSide && t.height >= SessionLayout.minimumTouchpadSide)
            #expect(s.screen.availableRect.insetBy(dx: -0.01, dy: -0.01).contains(t))
            #expect(!t.intersects(s.screen.desktopFrame))
            for b in buttons(s) { #expect(!t.intersects(b)) }
            for o in obstructions { #expect(!t.intersects(o)) }
        }
        for i in s.touchpadRects.indices {
            for j in s.touchpadRects.indices where j > i {
                #expect(!s.touchpadRects[i].intersects(s.touchpadRects[j]))
            }
        }
        for b in buttons(s) {
            #expect(!s.isPointerArea(CGPoint(x: b.midX, y: b.midY)))
            #expect(!b.intersects(s.screen.desktopFrame))
            for o in obstructions { #expect(!b.intersects(o)) }
        }
    }

    @Test func innerPortraitGapBetweenDesktopAndButtonsIsTouchpad() {
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951),
                                         safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                   items: items)
        check(s)
        #expect(s.buttons.hidden.isEmpty)
        #expect(s.touchpadRects.count == 1)
        let pad = s.touchpadRects[0]
        #expect(pad.minX == 0 && pad.width == 669)
        #expect(pad.minY == 376 + SessionLayout.touchpadGap)
        #expect(pad.height > 350)
        // Buttons stay at the bottom edge, under the touchpad.
        #expect(buttons(s).allSatisfy { $0.minY > pad.maxY })
        #expect(s.isPointerArea(CGPoint(x: 300, y: 600)))
        #expect(s.isPointerArea(CGPoint(x: 300, y: 100)))
    }

    @Test func innerLandscapeHasNoSpareRoom() {
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 951, height: 669),
                                         safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                   items: items)
        check(s)
        #expect(s.touchpadRects.isEmpty)
        #expect(s.buttons.hidden.isEmpty)
        #expect(s.buttons.lanes == 2)
    }

    @Test func outerPortraitUsesTheSensorColumnBelowTheCamera() {
        let occlusions = [CGRect(x: 399, y: 29, width: 37, height: 37), CGRect(x: 382, y: 0, width: 84, height: 82)]
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 466, height: 678),
                                         safeAreaInsets: LayoutInsets(top: 0, left: 0, bottom: 34, right: 84),
                                         obstructedRects: occlusions, remoteAspectRatio: aspect),
                                   items: items)
        check(s, obstructions: occlusions)
        #expect(s.screen.desktopFrame.width == 466)
        #expect(s.buttons.hidden.isEmpty)
        #expect(s.buttons.lanes == 3)
        // Buttons reach into the former safe-area column.
        #expect(buttons(s).map { $0.maxX }.max()! > 382)
        // A touchpad strip between the desktop and the buttons.
        #expect(s.touchpadRects.contains { $0.minY > s.screen.desktopFrame.maxY && $0.width == 466 })
    }

    @Test func laptopPostureTouchpadAvoidsTheFold() {
        let fold = CGRect(x: 0, y: 456, width: 669, height: 39)
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951),
                                         safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                   divisions: [fold], items: items)
        check(s, obstructions: [fold])
        #expect(!s.isPointerArea(CGPoint(x: 300, y: 470)))
        // Below the fold: touchpad first, then the buttons at the bottom edge.
        let below = s.touchpadRects.filter { $0.minY >= fold.maxY }
        #expect(below.count == 1)
        #expect(below[0].minY == fold.maxY)
        #expect(buttons(s).allSatisfy { $0.minY > below[0].maxY })
    }

    @Test func bookPostureOtherSideIsOneTouchpad() {
        let fold = CGRect(x: 456, y: 0, width: 39, height: 669)
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 951, height: 669),
                                         safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                   divisions: [fold], items: items)
        check(s, obstructions: [fold])
        #expect(s.screen.desktopFrame == CGRect(x: 0, y: 0, width: 456, height: 256))
        #expect(s.buttons.hidden.isEmpty)
        #expect(s.touchpadRects.contains(CGRect(x: 495, y: 0, width: 456, height: 635)))
        #expect(buttons(s).allSatisfy { $0.maxX <= 456 })
    }

    @Test func outerLandscapeKeepsEssentialButtons() {
        let occlusions = [CGRect(x: 29, y: 29, width: 37, height: 37), CGRect(x: 0, y: 0, width: 84, height: 82)]
        let s = SessionLayout.make(.init(bounds: CGRect(x: 0, y: 0, width: 678, height: 466),
                                         safeAreaInsets: LayoutInsets(top: 0, left: 84, bottom: 34, right: 0),
                                         obstructedRects: occlusions, remoteAspectRatio: aspect),
                                   items: items)
        check(s, obstructions: occlusions)
        #expect(s.screen.axis == .bottom)
        #expect(s.buttons.frames.count >= 12)
        for essential in ["click", "rightClick", "keyboard", "password", "disconnect", "more",
                          "escape", "returnKey", "tab", "command"] {
            #expect(s.buttons.frames[essential] != nil)
        }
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
