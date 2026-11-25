import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

/// Real screens (simulator values) the toolbar must work on.
enum Screens {
    static let aspect: CGFloat = 16.0 / 9.0
    static let outerPortrait = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 466, height: 678),
                                                  safeAreaInsets: LayoutInsets(top: 0, left: 0, bottom: 34, right: 84),
                                                  obstructedRects: [CGRect(x: 399, y: 29, width: 37, height: 37),
                                                                    CGRect(x: 382, y: 0, width: 84, height: 82)],
                                                  remoteAspectRatio: aspect)
    static let outerLandscape = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 678, height: 466),
                                                   safeAreaInsets: LayoutInsets(top: 0, left: 84, bottom: 34, right: 0),
                                                   obstructedRects: [CGRect(x: 29, y: 29, width: 37, height: 37),
                                                                     CGRect(x: 0, y: 0, width: 84, height: 82)],
                                                   remoteAspectRatio: aspect)
    static let innerPortrait = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 669, height: 951),
                                                  safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect)
    static let innerLandscape = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 951, height: 669),
                                                   safeAreaInsets: LayoutInsets(bottom: 21), remoteAspectRatio: aspect)
    static let laptopFold = CGRect(x: 0, y: 456, width: 669, height: 39)
    static let iPhonePortrait = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 402, height: 874),
                                                   safeAreaInsets: LayoutInsets(top: 62, bottom: 34), remoteAspectRatio: aspect)
    static let iPhoneLandscape = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 874, height: 402),
                                                    safeAreaInsets: LayoutInsets(left: 62, bottom: 21, right: 62), remoteAspectRatio: aspect)
    static let iPhoneSELandscape = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 667, height: 375),
                                                      remoteAspectRatio: aspect)

    static let all: [(String, LayoutEngine.Input, [CGRect])] = [
        ("outer portrait", outerPortrait, []), ("outer landscape", outerLandscape, []),
        ("inner portrait", innerPortrait, []), ("inner landscape", innerLandscape, []),
        ("laptop", innerPortrait, [laptopFold]),
        ("iPhone portrait", iPhonePortrait, []), ("iPhone landscape", iPhoneLandscape, []),
        ("iPhone SE landscape", iPhoneSELandscape, []),
    ]
}

@Suite struct ToolbarScreensTests {
    /// Every key of the toolbar and of each category row fits every real screen at 44 pt or more,
    /// and the row never covers a toolbar key.
    @Test func everyKeyFitsEveryScreen() {
        for (name, input, divisions) in Screens.all {
            let s = SessionLayout.make(input, divisions: divisions, items: ToolbarItem.layoutItems)
            #expect(s.buttons.fits, "\(name)")
            #expect(s.buttons.frames.count == ToolbarItem.allCases.count, "\(name)")
            for f in s.buttons.frames.values {
                #expect(f.width >= 44 - 0.01 && f.height >= 44 - 0.01, "\(name): \(f)")
            }
            let o = s.screen.toolbarFrame.origin
            let keys = ToolbarItem.keyFrames(s.buttons, axis: s.screen.axis)
            #expect(Set(keys.map(\.action)) == Set(ToolbarItem.allCases.flatMap(\.actions)) && keys.count == 6)
            for k in keys { #expect(k.frame.width >= 44 - 0.01 && k.frame.height >= 44 - 0.01, "\(name): \(k)") }
            for c in ControlCategory.allCases {
                let row = CategoryRowLayout.layout(c, in: s)
                #expect(row.keys.count == c.actions.count)
                for key in row.keys {
                    let k = key.frame
                    #expect(k.width >= 44 - 0.01 && k.height >= 44 - 0.01, "\(name) \(c): \(k)")
                    let r = k.offsetBy(dx: row.row.minX, dy: row.row.minY)
                    #expect(s.displayRect.insetBy(dx: -0.01, dy: -0.01).contains(r) || s.touchpadRects.contains { $0.intersects(r) }, "\(name) \(c)")
                    for b in s.buttons.frames.values { #expect(!r.intersects(b.offsetBy(dx: o.x, dy: o.y))) }
                }
            }
        }
    }
}
