import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

/// iPhone Duo screens as the simulator reports them (bounds, safe area, reserved regions), including
/// the launches where the system reported no occlusion at all.
enum DuoScreens {
    static let aspect: CGFloat = 16.0 / 9.0
    static let outerCamera = CGRect(x: 399.67, y: 29.33, width: 37, height: 37)

    static func outerPortrait(_ housing: CGRect?) -> LayoutEngine.Input {
        LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 466, height: 678),
                           safeAreaInsets: LayoutInsets(bottom: 34, right: 84),
                           obstructedRects: housing.map { [outerCamera, $0] } ?? [], remoteAspectRatio: aspect)
    }
    static func outerLandscape(reported: Bool) -> LayoutEngine.Input {
        LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 678, height: 466),
                           safeAreaInsets: LayoutInsets(left: 84, bottom: 34),
                           obstructedRects: reported ? [CGRect(x: 29.33, y: 29.33, width: 37, height: 37),
                                                        CGRect(x: 0, y: 0, width: 84, height: 82)] : [],
                           remoteAspectRatio: aspect)
    }
    static func innerPortrait(reported: Bool) -> LayoutEngine.Input {
        LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 669, height: 951), safeAreaInsets: LayoutInsets(bottom: 34),
                           obstructedRects: reported ? [CGRect(x: 525, y: 0, width: 144, height: 82)] : [],
                           remoteAspectRatio: aspect)
    }
    static func innerLandscape(reported: Bool) -> LayoutEngine.Input {
        LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 951, height: 669), safeAreaInsets: LayoutInsets(bottom: 34),
                           obstructedRects: reported ? [CGRect(x: 867, y: 0, width: 84, height: 124)] : [],
                           remoteAspectRatio: aspect)
    }
    static let laptopFold = CGRect(x: 0, y: 455, width: 669, height: 40)
    static let bookFold = CGRect(x: 455, y: 0, width: 40, height: 669)

    /// Every posture × orientation, with and without reported occlusions.
    static let all: [(String, LayoutEngine.Input, [CGRect])] = [
        ("outer portrait", outerPortrait(CGRect(x: 382, y: 0, width: 84, height: 82)), []),
        ("outer portrait tall housing", outerPortrait(CGRect(x: 382, y: 0, width: 84, height: 174)), []),
        ("outer portrait unreported", outerPortrait(nil), []),
        ("outer landscape", outerLandscape(reported: true), []),
        ("outer landscape unreported", outerLandscape(reported: false), []),
        ("inner portrait", innerPortrait(reported: true), []),
        ("inner portrait unreported", innerPortrait(reported: false), []),
        ("inner landscape", innerLandscape(reported: true), []),
        ("inner landscape unreported", innerLandscape(reported: false), []),
        ("laptop", innerPortrait(reported: true), [laptopFold]),
        ("laptop unreported", innerPortrait(reported: false), [laptopFold]),
        ("book", innerLandscape(reported: true), [bookFold]),
        ("book unreported", innerLandscape(reported: false), [bookFold]),
    ]
}

/// The whole session layout as text (two decimals), category rows included.
func layoutSnapshot(_ s: SessionLayout) -> String {
    func n(_ v: CGFloat) -> String { String(format: "%.2f", Double(v)) }
    func r(_ c: CGRect) -> String { c.isNull ? "null" : "\(n(c.minX)),\(n(c.minY)) \(n(c.width))x\(n(c.height))" }
    func rs(_ cs: [CGRect]) -> String { "[" + cs.map(r).joined(separator: "; ") + "]" }
    var parts: [String] = [
        "desktop=\(r(s.screen.desktopFrame))", "toolbar=\(r(s.screen.toolbarFrame))", "axis=\(s.screen.axis)",
        "keepOut=\(rs(s.screen.toolbarKeepOutRects))",
        "content=\(n(s.screen.fittedContentSize.width))x\(n(s.screen.fittedContentSize.height))",
        "available=\(r(s.screen.availableRect))",
        "lanes=\(s.buttons.lanes) fits=\(s.buttons.fits) band=\(r(s.buttons.band))",
        "keys=" + s.buttons.frames.keys.sorted().map { "\($0):\(r(s.buttons.frames[$0]!))" }.joined(separator: " "),
        "localKeepOut=\(rs(s.toolbarKeepOut))", "touchpad=\(rs(s.touchpadRects))", "display=\(r(s.displayRect))",
        "fitArea=\(r(s.fitArea))", "fit=\(r(s.fitRect))", "laptop=\(s.isLaptopPosture)", "blocked=\(rs(s.blockedRects))",
    ]
    for c in ControlCategory.allCases {
        let row = CategoryRowLayout.layout(c, in: s)
        parts.append("\(c)=\(r(row.row)) " + row.keys.map { r($0.frame) }.joined(separator: " "))
    }
    return parts.joined(separator: "\n")
}

/// Every iPhone Duo posture keeps exactly the layout it had before the layout rules were generalized
/// to regular iPhones (snapshot taken from that code).
@Suite struct DuoLayoutGoldenTests {
    @Test func everyDuoPostureIsUnchanged() {
        let expected: [String: String] = Dictionary(uniqueKeysWithValues: golden.components(separatedBy: "#### ").dropFirst().map {
            let lines = $0.components(separatedBy: "\n")
            return (lines[0], lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines))
        })
        #expect(expected.count == DuoScreens.all.count)
        for (name, input, divisions) in DuoScreens.all {
            let s = SessionLayout.make(input, divisions: divisions, items: ToolbarItem.layoutItems)
            #expect(layoutSnapshot(s) == expected[name], "\(name)")
        }
    }
}

private let golden: String = """
#### outer portrait
desktop=0.00,82.00 466.00x262.00
toolbar=0.00,344.00 466.00x300.00
axis=bottom
keepOut=[]
content=466.00x262.12
available=0.00,0.00 466.00x644.00
lanes=1 fits=true band=16.00,244.00 434.00x52.00
keys=disconnect:386.67,244.00 63.33x52.00 gestures:16.00,244.00 63.33x52.00 keyboard:85.33,244.00 63.33x52.00 lock:309.33,244.00 63.33x52.00 zoom:162.67,244.00 132.67x52.00
localKeepOut=[]
touchpad=[]
display=0.00,0.00 466.00x582.00
fitArea=2.00,82.00 462.00x498.00
fit=2.00,201.06 462.00x259.88
laptop=false
blocked=[399.67,29.33 37.00x37.00; 382.00,0.00 84.00x82.00]
gestures=0.00,522.00 466.00x60.00 41.00,4.00 72.00x52.00 119.00,4.00 72.00x52.00 197.00,4.00 72.00x52.00 275.00,4.00 72.00x52.00 353.00,4.00 72.00x52.00
keyboard=0.00,522.00 466.00x60.00 119.00,4.00 72.00x52.00 197.00,4.00 72.00x52.00 275.00,4.00 72.00x52.00
#### outer portrait tall housing
desktop=0.00,174.00 466.00x262.00
toolbar=0.00,436.00 466.00x208.00
axis=bottom
keepOut=[]
content=466.00x262.12
available=0.00,0.00 466.00x644.00
lanes=1 fits=true band=16.00,152.00 434.00x52.00
keys=disconnect:386.67,152.00 63.33x52.00 gestures:16.00,152.00 63.33x52.00 keyboard:85.33,152.00 63.33x52.00 lock:309.33,152.00 63.33x52.00 zoom:162.67,152.00 132.67x52.00
localKeepOut=[]
touchpad=[]
display=0.00,0.00 466.00x582.00
fitArea=2.00,174.00 462.00x406.00
fit=2.00,247.06 462.00x259.88
laptop=false
blocked=[399.67,29.33 37.00x37.00; 382.00,0.00 84.00x174.00]
gestures=0.00,522.00 466.00x60.00 41.00,4.00 72.00x52.00 119.00,4.00 72.00x52.00 197.00,4.00 72.00x52.00 275.00,4.00 72.00x52.00 353.00,4.00 72.00x52.00
keyboard=0.00,522.00 466.00x60.00 119.00,4.00 72.00x52.00 197.00,4.00 72.00x52.00 275.00,4.00 72.00x52.00
#### outer portrait unreported
desktop=0.00,0.00 382.00x214.00
toolbar=0.00,214.00 382.00x430.00
axis=bottom
keepOut=[]
content=382.00x214.88
available=0.00,0.00 382.00x644.00
lanes=2 fits=true band=16.00,314.00 350.00x112.00
keys=disconnect:280.00,374.00 72.00x52.00 gestures:116.00,314.00 72.00x52.00 keyboard:194.00,314.00 72.00x52.00 lock:194.00,374.00 72.00x52.00 zoom:30.00,374.00 150.00x52.00
localKeepOut=[]
touchpad=[]
display=0.00,0.00 466.00x522.00
fitArea=2.00,2.00 378.00x518.00
fit=2.00,154.69 378.00x212.62
laptop=false
blocked=[]
gestures=0.00,462.00 382.00x60.00 16.00,4.00 65.20x52.00 87.20,4.00 65.20x52.00 158.40,4.00 65.20x52.00 229.60,4.00 65.20x52.00 300.80,4.00 65.20x52.00
keyboard=0.00,462.00 382.00x60.00 77.00,4.00 72.00x52.00 155.00,4.00 72.00x52.00 233.00,4.00 72.00x52.00
#### outer landscape
desktop=0.00,82.00 622.00x350.00
toolbar=622.00,0.00 56.00x432.00
axis=side
keepOut=[]
content=622.00x349.88
available=0.00,0.00 678.00x432.00
lanes=1 fits=true band=4.00,16.00 48.00x400.00
keys=disconnect:4.00,358.33 48.00x57.67 gestures:4.00,16.00 48.00x57.67 keyboard:4.00,79.67 48.00x57.67 lock:4.00,286.67 48.00x57.67 zoom:4.00,151.33 48.00x121.33
localKeepOut=[]
touchpad=[]
display=0.00,0.00 620.00x466.00
fitArea=2.00,82.00 616.00x348.00
fit=2.00,82.75 616.00x346.50
laptop=false
blocked=[29.33,29.33 37.00x37.00; 0.00,0.00 84.00x82.00]
gestures=560.00,0.00 60.00x432.00 4.00,24.00 52.00x72.00 4.00,102.00 52.00x72.00 4.00,180.00 52.00x72.00 4.00,258.00 52.00x72.00 4.00,336.00 52.00x72.00
keyboard=560.00,0.00 60.00x432.00 4.00,102.00 52.00x72.00 4.00,180.00 52.00x72.00 4.00,258.00 52.00x72.00
#### outer landscape unreported
desktop=84.00,0.00 594.00x334.00
toolbar=84.00,334.00 594.00x98.00
axis=bottom
keepOut=[]
content=594.00x334.12
available=84.00,0.00 594.00x432.00
lanes=1 fits=true band=16.00,42.00 562.00x52.00
keys=disconnect:468.00,42.00 72.00x52.00 gestures:54.00,42.00 72.00x52.00 keyboard:132.00,42.00 72.00x52.00 lock:382.00,42.00 72.00x52.00 zoom:218.00,42.00 150.00x52.00
localKeepOut=[]
touchpad=[]
display=0.00,0.00 678.00x370.00
fitArea=86.00,2.00 590.00x366.00
fit=86.00,19.06 590.00x331.88
laptop=false
blocked=[]
gestures=84.00,310.00 594.00x60.00 105.00,4.00 72.00x52.00 183.00,4.00 72.00x52.00 261.00,4.00 72.00x52.00 339.00,4.00 72.00x52.00 417.00,4.00 72.00x52.00
keyboard=84.00,310.00 594.00x60.00 183.00,4.00 72.00x52.00 261.00,4.00 72.00x52.00 339.00,4.00 72.00x52.00
#### inner portrait
desktop=0.00,82.00 669.00x376.00
toolbar=0.00,458.00 669.00x459.00
axis=bottom
keepOut=[]
content=669.00x376.31
available=0.00,0.00 669.00x917.00
lanes=1 fits=true band=16.00,403.00 637.00x52.00
keys=disconnect:505.50,403.00 72.00x52.00 gestures:91.50,403.00 72.00x52.00 keyboard:169.50,403.00 72.00x52.00 lock:419.50,403.00 72.00x52.00 zoom:255.50,403.00 150.00x52.00
localKeepOut=[]
touchpad=[]
display=0.00,0.00 669.00x855.00
fitArea=2.00,82.00 665.00x771.00
fit=2.00,280.47 665.00x374.06
laptop=false
blocked=[525.00,0.00 144.00x82.00]
gestures=0.00,795.00 669.00x60.00 142.50,4.00 72.00x52.00 220.50,4.00 72.00x52.00 298.50,4.00 72.00x52.00 376.50,4.00 72.00x52.00 454.50,4.00 72.00x52.00
keyboard=0.00,795.00 669.00x60.00 220.50,4.00 72.00x52.00 298.50,4.00 72.00x52.00 376.50,4.00 72.00x52.00
#### inner portrait unreported
desktop=0.00,0.00 669.00x376.00
toolbar=0.00,376.00 669.00x541.00
axis=bottom
keepOut=[]
content=669.00x376.31
available=0.00,0.00 669.00x917.00
lanes=1 fits=true band=16.00,485.00 637.00x52.00
keys=disconnect:505.50,485.00 72.00x52.00 gestures:91.50,485.00 72.00x52.00 keyboard:169.50,485.00 72.00x52.00 lock:419.50,485.00 72.00x52.00 zoom:255.50,485.00 150.00x52.00
localKeepOut=[]
touchpad=[]
display=0.00,0.00 669.00x855.00
fitArea=2.00,2.00 665.00x851.00
fit=2.00,240.47 665.00x374.06
laptop=false
blocked=[]
gestures=0.00,795.00 669.00x60.00 142.50,4.00 72.00x52.00 220.50,4.00 72.00x52.00 298.50,4.00 72.00x52.00 376.50,4.00 72.00x52.00 454.50,4.00 72.00x52.00
keyboard=0.00,795.00 669.00x60.00 220.50,4.00 72.00x52.00 298.50,4.00 72.00x52.00 376.50,4.00 72.00x52.00
#### inner landscape
desktop=0.00,124.00 895.00x511.00
toolbar=895.00,0.00 56.00x635.00
axis=side
keepOut=[895.00,0.00 56.00x124.00]
content=895.00x503.44
available=0.00,0.00 951.00x635.00
lanes=1 fits=true band=4.00,16.00 48.00x603.00
keys=disconnect:4.00,546.50 48.00x72.00 gestures:4.00,132.50 48.00x72.00 keyboard:4.00,210.50 48.00x72.00 lock:4.00,460.50 48.00x72.00 zoom:4.00,296.50 48.00x150.00
localKeepOut=[0.00,0.00 56.00x124.00]
touchpad=[]
display=0.00,0.00 893.00x669.00
fitArea=2.00,124.00 889.00x509.00
fit=2.00,128.47 889.00x500.06
laptop=false
blocked=[867.00,0.00 84.00x124.00]
gestures=833.00,0.00 60.00x635.00 4.00,125.50 52.00x72.00 4.00,203.50 52.00x72.00 4.00,281.50 52.00x72.00 4.00,359.50 52.00x72.00 4.00,437.50 52.00x72.00
keyboard=833.00,0.00 60.00x635.00 4.00,203.50 52.00x72.00 4.00,281.50 52.00x72.00 4.00,359.50 52.00x72.00
#### inner landscape unreported
desktop=0.00,0.00 951.00x534.00
toolbar=0.00,534.00 951.00x101.00
axis=bottom
keepOut=[]
content=951.00x534.94
available=0.00,0.00 951.00x635.00
lanes=1 fits=true band=16.00,45.00 919.00x52.00
keys=disconnect:646.50,45.00 72.00x52.00 gestures:232.50,45.00 72.00x52.00 keyboard:310.50,45.00 72.00x52.00 lock:560.50,45.00 72.00x52.00 zoom:396.50,45.00 150.00x52.00
localKeepOut=[]
touchpad=[]
display=0.00,0.00 951.00x573.00
fitArea=2.00,2.00 947.00x569.00
fit=2.00,20.16 947.00x532.69
laptop=false
blocked=[]
gestures=0.00,513.00 951.00x60.00 283.50,4.00 72.00x52.00 361.50,4.00 72.00x52.00 439.50,4.00 72.00x52.00 517.50,4.00 72.00x52.00 595.50,4.00 72.00x52.00
keyboard=0.00,513.00 951.00x60.00 361.50,4.00 72.00x52.00 439.50,4.00 72.00x52.00 517.50,4.00 72.00x52.00
#### laptop
desktop=0.00,82.00 669.00x373.00
toolbar=0.00,495.00 669.00x422.00
axis=bottom
keepOut=[]
content=663.11x373.00
available=0.00,0.00 669.00x917.00
lanes=1 fits=true band=16.00,366.00 637.00x52.00
keys=disconnect:505.50,366.00 72.00x52.00 gestures:91.50,366.00 72.00x52.00 keyboard:169.50,366.00 72.00x52.00 lock:419.50,366.00 72.00x52.00 zoom:255.50,366.00 150.00x52.00
localKeepOut=[]
touchpad=[0.00,495.00 669.00x360.00]
display=0.00,0.00 669.00x455.00
fitArea=2.00,82.00 665.00x371.00
fit=4.72,82.00 659.56x371.00
laptop=true
blocked=[525.00,0.00 144.00x82.00; 0.00,455.00 669.00x40.00]
gestures=0.00,795.00 669.00x60.00 142.50,4.00 72.00x52.00 220.50,4.00 72.00x52.00 298.50,4.00 72.00x52.00 376.50,4.00 72.00x52.00 454.50,4.00 72.00x52.00
keyboard=0.00,795.00 669.00x60.00 220.50,4.00 72.00x52.00 298.50,4.00 72.00x52.00 376.50,4.00 72.00x52.00
#### laptop unreported
desktop=0.00,0.00 669.00x376.00
toolbar=0.00,495.00 669.00x422.00
axis=bottom
keepOut=[]
content=669.00x376.31
available=0.00,0.00 669.00x917.00
lanes=1 fits=true band=16.00,366.00 637.00x52.00
keys=disconnect:505.50,366.00 72.00x52.00 gestures:91.50,366.00 72.00x52.00 keyboard:169.50,366.00 72.00x52.00 lock:419.50,366.00 72.00x52.00 zoom:255.50,366.00 150.00x52.00
localKeepOut=[]
touchpad=[0.00,495.00 669.00x360.00]
display=0.00,0.00 669.00x455.00
fitArea=2.00,2.00 665.00x451.00
fit=2.00,40.47 665.00x374.06
laptop=true
blocked=[0.00,455.00 669.00x40.00]
gestures=0.00,795.00 669.00x60.00 142.50,4.00 72.00x52.00 220.50,4.00 72.00x52.00 298.50,4.00 72.00x52.00 376.50,4.00 72.00x52.00 454.50,4.00 72.00x52.00
keyboard=0.00,795.00 669.00x60.00 220.50,4.00 72.00x52.00 298.50,4.00 72.00x52.00 376.50,4.00 72.00x52.00
#### book
desktop=0.00,124.00 895.00x511.00
toolbar=895.00,0.00 56.00x635.00
axis=side
keepOut=[895.00,0.00 56.00x124.00]
content=895.00x503.44
available=0.00,0.00 951.00x635.00
lanes=1 fits=true band=4.00,16.00 48.00x603.00
keys=disconnect:4.00,546.50 48.00x72.00 gestures:4.00,132.50 48.00x72.00 keyboard:4.00,210.50 48.00x72.00 lock:4.00,460.50 48.00x72.00 zoom:4.00,296.50 48.00x150.00
localKeepOut=[0.00,0.00 56.00x124.00]
touchpad=[]
display=0.00,0.00 893.00x669.00
fitArea=2.00,124.00 889.00x509.00
fit=2.00,128.47 889.00x500.06
laptop=false
blocked=[867.00,0.00 84.00x124.00]
gestures=833.00,0.00 60.00x635.00 4.00,125.50 52.00x72.00 4.00,203.50 52.00x72.00 4.00,281.50 52.00x72.00 4.00,359.50 52.00x72.00 4.00,437.50 52.00x72.00
keyboard=833.00,0.00 60.00x635.00 4.00,203.50 52.00x72.00 4.00,281.50 52.00x72.00 4.00,359.50 52.00x72.00
#### book unreported
desktop=0.00,0.00 951.00x534.00
toolbar=0.00,534.00 951.00x101.00
axis=bottom
keepOut=[]
content=951.00x534.94
available=0.00,0.00 951.00x635.00
lanes=1 fits=true band=16.00,45.00 919.00x52.00
keys=disconnect:646.50,45.00 72.00x52.00 gestures:232.50,45.00 72.00x52.00 keyboard:310.50,45.00 72.00x52.00 lock:560.50,45.00 72.00x52.00 zoom:396.50,45.00 150.00x52.00
localKeepOut=[]
touchpad=[]
display=0.00,0.00 951.00x573.00
fitArea=2.00,2.00 947.00x569.00
fit=2.00,20.16 947.00x532.69
laptop=false
blocked=[]
gestures=0.00,513.00 951.00x60.00 283.50,4.00 72.00x52.00 361.50,4.00 72.00x52.00 439.50,4.00 72.00x52.00 517.50,4.00 72.00x52.00 595.50,4.00 72.00x52.00
keyboard=0.00,513.00 951.00x60.00 361.50,4.00 72.00x52.00 439.50,4.00 72.00x52.00 517.50,4.00 72.00x52.00
"""
