import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

@Suite struct LayoutEngineTests {
    let aspect: CGFloat = 3840.0 / 2160.0

    func checkTiling(_ o: LayoutEngine.Output, usable: CGRect) {
        #expect(o.desktopFrame.union(o.toolbarFrame).equalTo(usable) || usable.isEmpty)
        #expect(o.desktopFrame.intersection(o.toolbarFrame).isEmpty)
    }

    @Test func duoInnerLandscapeUsesBottomBar() {
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 890, height: 626), remoteAspectRatio: aspect))
        #expect(o.axis == .bottom)
        #expect(o.desktopFrame == CGRect(x: 0, y: 0, width: 890, height: 500))   // floor(890/16*9 = 500.625)
        #expect(o.toolbarFrame == CGRect(x: 0, y: 500, width: 890, height: 126))
        #expect(o.toolbarFrame.height >= LayoutEngine.minimumToolbarThickness)
        checkTiling(o, usable: CGRect(x: 0, y: 0, width: 890, height: 626))
    }

    @Test func duoOuterLandscape() {
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 678, height: 466), remoteAspectRatio: aspect))
        #expect(o.axis == .bottom)
        #expect(o.desktopFrame.height == 381)
        #expect(o.toolbarFrame.height == 85)
    }

    @Test func wideScreenUsesSideBar() {
        // 1000x400: bottom bar would leave 344pt height → 611 wide; side bar gives 400 tall → 711 wide.
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 1000, height: 400), remoteAspectRatio: aspect))
        #expect(o.axis == .side)
        #expect(o.desktopFrame == CGRect(x: 0, y: 0, width: 711, height: 400))
        #expect(o.toolbarFrame == CGRect(x: 711, y: 0, width: 289, height: 400))
        checkTiling(o, usable: CGRect(x: 0, y: 0, width: 1000, height: 400))
    }

    @Test func minimumThicknessRespected() {
        // Exactly 16:9 container: the toolbar still gets 56 pt.
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 1600, height: 900), remoteAspectRatio: aspect))
        let t = o.axis == .bottom ? o.toolbarFrame.height : o.toolbarFrame.width
        #expect(t >= 56)
    }

    @Test func portraitPutsEverythingLeftoverInBottomBar() {
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 626, height: 890), remoteAspectRatio: aspect))
        #expect(o.axis == .bottom)
        #expect(o.desktopFrame.height == 352)
        #expect(o.toolbarFrame.height == 538)
    }

    @Test func safeAreaAndKeyboard() {
        let input = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 890, height: 626),
                                       safeAreaInsets: LayoutInsets(top: 20, left: 44, bottom: 21, right: 44),
                                       remoteAspectRatio: aspect, keyboardHeight: 250)
        let o = LayoutEngine.layout(input)
        let usable = CGRect(x: 44, y: 20, width: 802, height: 356)
        #expect(o.desktopFrame.minX == 44 && o.desktopFrame.minY == 20)
        #expect(o.toolbarFrame.maxY == 376)          // sits on top of the keyboard
        checkTiling(o, usable: usable)
        // Keyboard smaller than the safe-area bottom: safe area wins.
        let o2 = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 890, height: 626),
                                          safeAreaInsets: LayoutInsets(bottom: 30), remoteAspectRatio: aspect, keyboardHeight: 10))
        #expect(o2.toolbarFrame.maxY == 596)
    }

    @Test func obstructionsAreAvoidedByTheDesktopAndKeptOutOfTheToolbar() {
        // A full-height obstruction left of center: the desktop takes the wider free span beside it.
        let wall = CGRect(x: 300, y: 0, width: 10, height: 626)
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 890, height: 626),
                                          obstructedRects: [wall], remoteAspectRatio: aspect))
        #expect(!o.desktopFrame.intersects(wall))
        #expect(o.desktopFrame.minX == 310)
        #expect(o.toolbarKeepOutRects == [wall.intersection(o.toolbarFrame)])
        // A camera in a corner: the desktop moves below it rather than shrinking beside it.
        let camera = CGRect(x: 0, y: 0, width: 30, height: 30)
        let c = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 890, height: 626),
                                          obstructedRects: [camera], remoteAspectRatio: aspect))
        #expect(!c.desktopFrame.intersects(camera))
        #expect(c.desktopFrame == CGRect(x: 0, y: 30, width: 890, height: 500))
    }

    // iPhone Duo outer screen, portrait (simulator values): the 84 pt right safe-area inset runs along the
    // whole edge, but only its top 82 pt hold the camera / sensor housing.
    let outerPortrait = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 466, height: 678),
                                           safeAreaInsets: LayoutInsets(top: 0, left: 0, bottom: 34, right: 84),
                                           obstructedRects: [CGRect(x: 399, y: 29, width: 37, height: 37),
                                                             CGRect(x: 382, y: 0, width: 84, height: 82)],
                                           remoteAspectRatio: 16.0 / 9.0)

    @Test func sensorHousingInsetIsGivenBackAndTheDesktopGoesBelowIt() {
        let o = LayoutEngine.layout(outerPortrait)
        #expect(o.availableRect == CGRect(x: 0, y: 0, width: 466, height: 644))
        #expect(o.axis == .bottom)
        #expect(o.desktopFrame == CGRect(x: 0, y: 82, width: 466, height: 262))
        #expect(o.toolbarFrame == CGRect(x: 0, y: 344, width: 466, height: 300))
        for r in outerPortrait.obstructedRects { #expect(!o.desktopFrame.intersects(r)) }
        // Without reported obstructions (older systems) the safe area is kept as is.
        var plain = outerPortrait
        plain.obstructedRects = []
        let p = LayoutEngine.layout(plain)
        #expect(p.desktopFrame == CGRect(x: 0, y: 0, width: 382, height: 214))
        #expect(p.toolbarFrame.maxX == 382)
    }

    let outerLandscape = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 678, height: 466),
                                            safeAreaInsets: LayoutInsets(top: 0, left: 84, bottom: 34, right: 0),
                                            obstructedRects: [CGRect(x: 29, y: 29, width: 37, height: 37),
                                                              CGRect(x: 0, y: 0, width: 84, height: 82)],
                                            remoteAspectRatio: 16.0 / 9.0)

    @Test func outerLandscapeByAreaAloneTakesTheSideBar() {
        // Without items to place, only the desktop size counts: a side bar gives 622×350 below the
        // sensor housing, against 594×334 beside it with a bottom bar.
        let o = LayoutEngine.layout(outerLandscape)
        #expect(o.axis == .side)
        #expect(o.desktopFrame == CGRect(x: 0, y: 82, width: 622, height: 350))
        #expect(o.toolbarFrame == CGRect(x: 622, y: 0, width: 56, height: 432))
        for r in outerLandscape.obstructedRects { #expect(!o.desktopFrame.intersects(r)) }
    }

    @Test func nearlyEqualDesktopPrefersTheBarThatShowsMoreButtons() {
        // The side bar's desktop is under 10% larger but its column hides 12 buttons; the bottom bar
        // (full width under the desktop) shows 12 of 19.
        let items = ToolbarCommand.layoutItems
        let o = LayoutEngine.layout(outerLandscape, items: items)
        #expect(o.axis == .bottom)
        #expect(o.desktopFrame == CGRect(x: 84, y: 0, width: 594, height: 334))
        #expect(o.toolbarFrame == CGRect(x: 0, y: 334, width: 678, height: 98))
        let side = LayoutEngine.layout(outerLandscape)
        let bottomArea = o.fittedContentSize.width * o.fittedContentSize.height
        let sideArea = side.fittedContentSize.width * side.fittedContentSize.height
        #expect(bottomArea >= sideArea * (1 - LayoutEngine.nearlyEqualDesktopFraction))
        let shown = ToolbarLayout.layout(items: items, in: CGRect(origin: .zero, size: o.toolbarFrame.size), axis: .bottom)
        #expect(shown.frames.count >= 12)
        for r in outerLandscape.obstructedRects { #expect(!o.desktopFrame.intersects(r)) }
    }

    @Test func clearlyLargerDesktopStillWinsOverMoreButtons() {
        // 1000×400: the side bar's desktop is about 35% larger, so it wins even though a bottom bar
        // would show more buttons.
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 1000, height: 400), remoteAspectRatio: aspect),
                                    items: ToolbarCommand.layoutItems)
        #expect(o.axis == .side)
        #expect(o.desktopFrame == CGRect(x: 0, y: 0, width: 711, height: 400))
    }

    @Test func homeIndicatorInsetIsNeverGivenBack() {
        // An obstruction elsewhere does not release the bottom inset.
        var input = outerPortrait
        input.keyboardHeight = 0
        let o = LayoutEngine.layout(input)
        #expect(o.availableRect.maxY == 644)
    }

    @Test func garbageInputsDoNotTrap() {
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 30, height: 20), remoteAspectRatio: .nan))
        #expect(o.desktopFrame.width >= 0 && o.toolbarFrame.width >= 0)
        let o2 = LayoutEngine.layout(.init(bounds: .zero, safeAreaInsets: LayoutInsets(top: .nan, left: -5, bottom: .infinity, right: 3),
                                           obstructedRects: [CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)],
                                           remoteAspectRatio: 0, keyboardHeight: -100))
        #expect(o2.desktopFrame.width == 0 || o2.desktopFrame.isEmpty)
        #expect(o2.toolbarKeepOutRects.isEmpty)
        let o3 = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100), remoteAspectRatio: aspect))
        #expect(o3.desktopFrame == .zero || o3.desktopFrame.isEmpty)
    }

    @Test func nonZeroOrigin() {
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 100, y: 50, width: 890, height: 626), remoteAspectRatio: aspect))
        #expect(o.desktopFrame.origin == CGPoint(x: 100, y: 50))
        #expect(o.toolbarFrame.maxY == 676)
    }
}
