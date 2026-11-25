import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

/// Regular iPhones as the iOS 27.2 simulator reports them: bounds, safe area, the occlusion the system
/// reports (the Dynamic Island as a strip along its edge; on the iPhone SE the status-bar strip), and
/// the height of the soft keyboard with its key strip. `reported: false` is a launch where the system
/// has not reported the occlusion (seen in portrait).
struct Phone {
    var name: String
    var bounds: CGSize
    var safe: LayoutInsets
    var occlusion: CGRect
    var keyboard: CGFloat

    func input(reported: Bool = true, keyboard: Bool = false) -> LayoutEngine.Input {
        LayoutEngine.Input(bounds: CGRect(origin: .zero, size: bounds), safeAreaInsets: safe,
                           obstructedRects: reported ? [occlusion] : [], remoteAspectRatio: 16.0 / 9.0,
                           keyboardHeight: keyboard ? self.keyboard : 0)
    }

    static let pro18Portrait = Phone(name: "18 Pro portrait", bounds: CGSize(width: 402, height: 874),
                                     safe: LayoutInsets(top: 62, bottom: 34),
                                     occlusion: CGRect(x: 0, y: 0, width: 402, height: 54), keyboard: 353)
    static let pro18Landscape = Phone(name: "18 Pro landscape", bounds: CGSize(width: 874, height: 402),
                                      safe: LayoutInsets(left: 62, bottom: 20, right: 62),
                                      occlusion: CGRect(x: 0, y: 0, width: 54, height: 402), keyboard: 232)
    static let proMaxPortrait = Phone(name: "18 Pro Max portrait", bounds: CGSize(width: 440, height: 956),
                                      safe: LayoutInsets(top: 62, bottom: 34),
                                      occlusion: CGRect(x: 0, y: 0, width: 440, height: 54), keyboard: 372)
    static let proMaxLandscape = Phone(name: "18 Pro Max landscape", bounds: CGSize(width: 956, height: 440),
                                       safe: LayoutInsets(left: 62, bottom: 20, right: 62),
                                       occlusion: CGRect(x: 0, y: 0, width: 54, height: 440), keyboard: 232)
    static let sePortrait = Phone(name: "SE portrait", bounds: CGSize(width: 375, height: 667), safe: .zero,
                                  occlusion: CGRect(x: 0, y: 0, width: 375, height: 20), keyboard: 285)
    static let seLandscape = Phone(name: "SE landscape", bounds: CGSize(width: 667, height: 375), safe: .zero,
                                   occlusion: CGRect(x: 0, y: 0, width: 20, height: 375), keyboard: 214)

    static let all: [Phone] = [pro18Portrait, pro18Landscape, proMaxPortrait, proMaxLandscape, sePortrait, seLandscape]
}

@Suite struct IPhoneLayoutTests {
    let items = ToolbarItem.layoutItems

    func keys(_ s: SessionLayout) -> [CGRect] {
        let o = s.screen.toolbarFrame.origin
        return s.buttons.frames.values.map { $0.offsetBy(dx: o.x, dy: o.y) }
    }

    /// The rules every regular iPhone layout keeps, whether or not the system reported its occlusion.
    @Test func everyIPhoneKeepsTheLayoutRules() {
        for phone in Phone.all {
            for reported in [true, false] {
                let input = phone.input(reported: reported)
                let s = SessionLayout.make(input, items: items)
                let name = "\(phone.name) reported=\(reported)"
                let screen = CGRect(origin: .zero, size: phone.bounds)
                // No fold on these screens.
                #expect(!s.isLaptopPosture && s.touchpadRects.isEmpty, "\(name)")
                // Keys: all of them, at least 44 pt, inside the controls' area (clear of the home
                // indicator), never on the occlusion, against the outer edge.
                #expect(s.buttons.fits && s.buttons.frames.count == ToolbarItem.allCases.count, "\(name)")
                for k in keys(s) {
                    #expect(k.width >= 44 - 0.01 && k.height >= 44 - 0.01, "\(name): \(k)")
                    #expect(s.screen.availableRect.insetBy(dx: -0.01, dy: -0.01).contains(k), "\(name): \(k)")
                    if reported { #expect(!k.intersects(phone.occlusion), "\(name)") }
                }
                let band = s.buttons.band.offsetBy(dx: s.screen.toolbarFrame.minX, dy: s.screen.toolbarFrame.minY)
                switch s.screen.axis {
                case .bottom: #expect(abs(band.maxY - (s.screen.availableRect.maxY - ToolbarStyle.edgeInset)) < 0.01, "\(name)")
                case .side: #expect(abs(band.maxX - (s.screen.availableRect.maxX - ToolbarStyle.edgeInset)) < 0.01, "\(name)")
                }
                // The display area reaches the screen edges on every side but the keys'.
                #expect(s.displayRect.minX == 0 && s.displayRect.minY == 0, "\(name)")
                switch s.screen.axis {
                case .bottom:
                    #expect(s.displayRect.width == screen.width && s.displayRect.maxY == band.minY - SessionLayout.touchpadGap, "\(name)")
                case .side:
                    #expect(s.displayRect.height == screen.height && s.displayRect.maxX == band.minX - SessionLayout.touchpadGap, "\(name)")
                }
                // The fitted desktop keeps its aspect ratio, stays in the display area, and avoids the
                // reported occlusion, or the whole safe area along the top and the sides when none is reported.
                #expect(abs(s.fitRect.width / s.fitRect.height - 16.0 / 9.0) < 0.01, "\(name)")
                #expect(s.displayRect.insetBy(dx: -0.01, dy: -0.01).contains(s.fitRect), "\(name)")
                if reported {
                    #expect(!s.fitRect.intersects(phone.occlusion), "\(name)")
                } else {
                    #expect(s.fitRect.minY >= phone.safe.top && s.fitRect.minX >= phone.safe.left, "\(name)")
                    #expect(s.fitRect.maxX <= screen.width - phone.safe.right, "\(name)")
                }
                // The open category's keys fit too.
                for c in ControlCategory.allCases {
                    for key in CategoryRowLayout.layout(c, in: s).keys {
                        #expect(key.frame.width >= 44 - 0.01 && key.frame.height >= 44 - 0.01, "\(name) \(c)")
                    }
                }
            }
        }
    }

    /// Landscape on a Dynamic Island iPhone: the island is reported as a strip along one side. Only the
    /// strip is avoided: the mirrored inset on the other side holds the keys, and the desktop reaches
    /// over the home indicator because that makes it larger. The keys stay clear of the home indicator.
    @Test func islandLandscapeAvoidsOnlyTheIsland() {
        let s = SessionLayout.make(Phone.pro18Landscape.input(), items: items)
        #expect(s.screen.axis == .side)
        #expect(s.screen.availableRect == CGRect(x: 0, y: 0, width: 874, height: 382))
        #expect(keys(s).map(\.maxX).max()! == 870)
        #expect(keys(s).map(\.maxY).max()! <= 382)
        #expect(s.fitRect.minX >= 54)
        #expect(s.fitRect.height == 398 && s.fitRect.minY == 2)
        #expect(abs(s.fitRect.width - 707.56) < 0.01)
        // The island strip takes no touches; the rest of the display area is trackpad.
        #expect(s.region(at: CGPoint(x: 20, y: 200)) == .none)
        #expect(s.region(at: CGPoint(x: 60, y: 200)) == .pointer)

        let max = SessionLayout.make(Phone.proMaxLandscape.input(), items: items)
        #expect(max.screen.axis == .side)
        #expect(keys(max).map(\.maxX).max()! == 952)
        #expect(max.fitRect.height == 436)
    }

    /// Without a reported island (older systems, some launches) the safe area is kept on every side.
    @Test func unreportedIslandKeepsTheSafeArea() {
        let s = SessionLayout.make(Phone.pro18Landscape.input(reported: false), items: items)
        #expect(s.screen.availableRect == CGRect(x: 62, y: 0, width: 750, height: 382))
        #expect(keys(s).map(\.maxX).max()! == 808)
        #expect(s.fitRect.minX >= 62)
        // The display area still runs to the screen edges.
        #expect(s.displayRect.minX == 0 && s.displayRect.height == 402)
    }

    /// Portrait: the desktop is as wide as the screen allows whether or not the island is reported;
    /// a reported strip is avoided, otherwise the 62 pt top inset.
    @Test func portraitDesktopIsFullWidthEitherWay() {
        for phone in [Phone.pro18Portrait, Phone.proMaxPortrait, Phone.sePortrait] {
            let reported = SessionLayout.make(phone.input(), items: items)
            let unreported = SessionLayout.make(phone.input(reported: false), items: items)
            for s in [reported, unreported] {
                #expect(s.screen.axis == .bottom, "\(phone.name)")
                #expect(s.fitRect.width == phone.bounds.width - 2 * SessionLayout.desktopBorderInset, "\(phone.name)")
                #expect(s.displayRect.minY == 0, "\(phone.name)")
            }
            #expect(reported.fitRect.minY >= phone.occlusion.maxY, "\(phone.name)")
            #expect(unreported.fitRect.minY >= phone.safe.top, "\(phone.name)")
        }
    }

    /// Every screen the layout tests know, with a soft keyboard height for it (the iPhones' measured
    /// ones; on the iPhone Duo assumed values of the same order).
    static var keyboardScreens: [(name: String, input: LayoutEngine.Input, divisions: [CGRect], keyboard: CGFloat)] {
        let duo = DuoScreens.all.map { (name: String, input: LayoutEngine.Input, divisions: [CGRect]) in
            let keyboard: CGFloat = name.hasPrefix("outer landscape") ? 250
                : name.hasPrefix("outer") ? 300
                : name.hasPrefix("inner portrait") || name.hasPrefix("laptop") ? 380 : 300
            return (name, input, divisions, keyboard)
        }
        return duo + Phone.all.map { ($0.name, $0.input(), [CGRect](), $0.keyboard) }
    }

    /// With the soft keyboard up the toolbar steps aside and the display area ends at the keyboard,
    /// but the fitted desktop keeps the size and place it had just before the keyboard came up (with
    /// the toolbar shown).
    @Test func keyboardKeepsTheDesktopSize() {
        for screen in Self.keyboardScreens {
            var up = screen.input
            up.keyboardHeight = screen.keyboard
            let before = SessionLayout.make(screen.input, divisions: screen.divisions, items: items)
            let typing = SessionLayout.make(up, divisions: screen.divisions, items: items)
            #expect(!before.toolbarHidden && before.buttons.fits, "\(screen.name)")
            #expect(typing.toolbarHidden && typing.buttons.frames.isEmpty, "\(screen.name)")
            #expect(typing.fitRect == before.fitRect && typing.fitArea == before.fitArea, "\(screen.name)")
            #expect(typing.displayRect.maxY <= screen.input.bounds.height - screen.keyboard, "\(screen.name)")
        }
        for phone in Phone.all {
            let typing = SessionLayout.make(phone.input(keyboard: true), items: items)
            #expect(typing.displayRect == CGRect(x: 0, y: 0, width: phone.bounds.width, height: phone.bounds.height - phone.keyboard), "\(phone.name)")
        }
        // The key strip can be up with no keyboard height reported: the toolbar still steps aside and
        // the desktop stays. A keyboard that is not the session's (an entry sheet) leaves the toolbar.
        for screen in Self.keyboardScreens {
            let before = SessionLayout.make(screen.input, divisions: screen.divisions, items: items)
            let strip = SessionLayout.make(screen.input, divisions: screen.divisions, items: items, keyboardUp: true)
            #expect(strip.toolbarHidden && strip.buttons.frames.isEmpty && strip.fitRect == before.fitRect, "\(screen.name)")
            var sheet = screen.input
            sheet.keyboardHeight = screen.keyboard
            #expect(!SessionLayout.make(sheet, divisions: screen.divisions, items: items, keyboardUp: false).toolbarHidden, "\(screen.name)")
        }
        // Smallest screen, landscape: 161 pt above the keyboard; the desktop stays 587 pt wide.
        let se = SessionLayout.make(Phone.seLandscape.input(keyboard: true), items: items)
        #expect(se.displayRect.height == 161)
        #expect(abs(se.fitRect.width - 587) < 0.5)
    }

    /// `pictureRect` is where the viewport shows the fitted desktop, keyboard up or not; without the
    /// keyboard it is `fitRect`. The overlays on the picture stay on its visible part.
    @Test func pictureRectIsWhereTheViewportShowsTheFittedDesktop() {
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
        }
        for screen in Self.keyboardScreens {
            for keyboard in [0, screen.keyboard] {
                var input = screen.input
                input.keyboardHeight = keyboard
                let s = SessionLayout.make(input, divisions: screen.divisions, items: items)
                let name = "\(screen.name) keyboard=\(keyboard)"
                let display = s.displayRect
                var v = Viewport(remoteSize: CGSize(width: 1920, height: 1080), viewSize: display.size)
                v.setViewSize(display.size, fitArea: s.fitArea.offsetBy(dx: -display.minX, dy: -display.minY),
                              edgeMargin: SessionLayout.desktopBorderInset)
                #expect(v.isFitted, "\(name)")
                #expect(near(s.pictureRect, v.contentFrame.offsetBy(dx: display.minX, dy: display.minY)), "\(name): \(s.pictureRect) vs \(v.contentFrame)")
                if keyboard == 0 { #expect(near(s.pictureRect, s.fitRect), "\(name)") }
                let visible = s.visiblePicture
                #expect(!visible.isEmpty && display.insetBy(dx: -0.01, dy: -0.01).contains(visible), "\(name)")
                #expect(s.fitArea.insetBy(dx: -0.01, dy: -0.01).contains(visible), "\(name)")
                let badge = s.lockBadgeFrame(side: 28)
                #expect(display.insetBy(dx: -0.01, dy: -0.01).contains(badge), "\(name): \(badge)")
            }
        }
        // 18 Pro portrait with the keyboard: the picture is centered in what shows of the fit area,
        // well above where `fitRect` puts it.
        let typing = SessionLayout.make(Phone.pro18Portrait.input(keyboard: true), items: items)
        #expect(typing.pictureRect.maxY <= typing.displayRect.maxY && typing.pictureRect.minY < typing.fitRect.minY - 50)
    }

    /// Overlays along the picture's top (toast, zoom level) are centered on it and keep clear of the
    /// stats panel in its top left corner: beside it where there is room, otherwise below it.
    @Test func topOverlaysKeepClearOfTheStatsPanel() {
        let s = SessionLayout.make(Phone.pro18Landscape.input(), items: items)
        let picture = s.visiblePicture
        let free = s.topOverlayFrame(size: CGSize(width: 100, height: 30))
        #expect(abs(free.midX - picture.midX) < 0.01 && abs(free.minY - (picture.minY + 12)) < 0.01)
        let panel = CGRect(x: picture.minX + 8, y: picture.minY + 8, width: 220, height: 80)
        let beside = s.topOverlayFrame(size: CGSize(width: 300, height: 30), keepOut: panel)
        #expect(!beside.intersects(panel) && beside.minX > panel.maxX && beside.minY == free.minY)
        let wide = s.topOverlayFrame(size: CGSize(width: 600, height: 30), keepOut: panel)
        #expect(!wide.intersects(panel) && wide.minY > panel.maxY)
        // Zoomed in, the content covers the display area: the badge goes at the top of the fit area.
        let portrait = SessionLayout.make(Phone.pro18Portrait.input(), items: items)
        let zoomed = portrait.topOverlayFrame(size: CGSize(width: 50, height: 30), content: portrait.displayRect.insetBy(dx: -300, dy: -300))
        #expect(abs(zoomed.minY - (portrait.fitArea.minY + 12)) < 0.01)
    }

    /// A viewport whose fit area reaches past the view (the keyboard covers the screen's lower part):
    /// the fitted desktop keeps that size, covers the view where it is larger and follows the cursor.
    @Test func viewportFitAreaReachingPastTheView() {
        let fitArea = CGRect(x: 109, y: 2, width: 707, height: 398)
        var v = Viewport(remoteSize: CGSize(width: 1920, height: 1080), viewSize: CGSize(width: 874, height: 402))
        v.setViewSize(CGSize(width: 874, height: 402), fitArea: fitArea, edgeMargin: 2)
        let fitted = v.scale
        v.setViewSize(CGSize(width: 874, height: 170), fitArea: fitArea, edgeMargin: 2)
        #expect(v.isFitted && v.scale == fitted)
        // Horizontally the whole width shows, centered where it was; vertically it covers the view.
        #expect(abs(v.contentFrame.minX - (109 + (707 - 1920 * fitted) / 2)) < 0.01)
        #expect(v.contentFrame.minY <= 2 && v.contentFrame.maxY >= 168)
        // The bottom of the desktop can be brought into view.
        v.ensureVisible(remotePoint: CGPoint(x: 960, y: 1070), margin: 20)
        #expect(abs(v.contentFrame.maxY - 168) < 0.01)
        // Content that fits the visible part of the fit area is centered in that part.
        var p = Viewport(remoteSize: CGSize(width: 1920, height: 1080), viewSize: CGSize(width: 402, height: 521))
        p.setViewSize(CGSize(width: 402, height: 521), fitArea: CGRect(x: 2, y: 56, width: 398, height: 816), edgeMargin: 2)
        #expect(abs(p.contentFrame.midY - (56 + 521) / 2) < 0.01)
    }

    /// The pointer engine brings the cursor into view when the keyboard hides part of the fitted desktop.
    @Test func keyboardFollowsTheCursor() {
        // The cursor starts at the remote screen's center, which the fitted desktop shows at y ≈ 201.
        var e = PointerEngine(viewport: Viewport(remoteSize: CGSize(width: 1920, height: 1080), viewSize: CGSize(width: 874, height: 402)))
        let fitArea = CGRect(x: 109, y: 2, width: 707, height: 398)
        _ = e.setViewSize(CGSize(width: 874, height: 402), fitArea: fitArea, edgeMargin: 2)
        #expect(e.cursorViewPoint.y > 170)
        _ = e.setViewSize(CGSize(width: 874, height: 170), fitArea: fitArea, edgeMargin: 2)
        #expect(e.viewport.isFitted)
        let v = e.cursorViewPoint
        #expect(v.y > 0 && v.y < 170)
    }
}
