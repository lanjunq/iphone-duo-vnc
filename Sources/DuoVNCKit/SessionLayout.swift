import Foundation
import CoreGraphics

/// The whole session screen: desktop and toolbar (`LayoutEngine`), the buttons (`ToolbarLayout`), and
/// the touchpad area outside the desktop.
///
/// Touchpad: every part of the available area that is not the desktop, not the button lanes and not
/// an obstruction or fold, at least `minimumTouchpadSide` in both directions. Touches there drive the
/// pointer exactly like touches on the desktop. Pieces keep `touchpadGap` away from the desktop and
/// the lanes so that a touch at a button's edge is never taken for the touchpad.
public struct SessionLayout: Equatable, Sendable {
    public static let minimumTouchpadSide: CGFloat = 44
    public static let touchpadGap: CGFloat = 6

    public var screen: LayoutEngine.Output
    /// Button frames, in toolbar-local coordinates (origin at `screen.toolbarFrame.origin`).
    public var buttons: ToolbarLayout.Placement
    /// Toolbar keep-out rects in toolbar-local coordinates.
    public var toolbarKeepOut: [CGRect]
    /// Touchpad pieces outside the desktop, in container coordinates.
    public var touchpadRects: [CGRect]

    public static func make(_ input: LayoutEngine.Input, divisions: [CGRect] = [],
                            items: [ToolbarLayout.Item]) -> SessionLayout {
        let screen = LayoutEngine.layout(input, divisions: divisions, items: items)
        let origin = screen.toolbarFrame.origin
        let keepOut = screen.toolbarKeepOutRects.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
        let local = CGRect(origin: .zero, size: screen.toolbarFrame.size)
        let buttons = ToolbarLayout.layout(items: items, in: local, axis: screen.axis, keepOut: keepOut)

        let gap = touchpadGap
        var holes: [CGRect] = []
        if !screen.desktopFrame.isEmpty { holes.append(screen.desktopFrame.insetBy(dx: -gap, dy: -gap)) }
        if !buttons.band.isEmpty {
            holes.append(buttons.band.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -gap, dy: -gap))
        }
        holes += LayoutEngine.validRects(input.obstructedRects)
        holes += LayoutEngine.activeDivisions(divisions, in: screen.availableRect)
        var pieces: [CGRect] = screen.availableRect.isEmpty ? [] : [screen.availableRect]
        for hole in holes { pieces = subtract(hole, from: pieces) }
        let touchpad = merge(pieces).filter { $0.width >= minimumTouchpadSide && $0.height >= minimumTouchpadSide }
        return SessionLayout(screen: screen, buttons: buttons, toolbarKeepOut: keepOut, touchpadRects: touchpad)
    }

    /// Whether `point` (container coordinates) drives the pointer: on the desktop or on the touchpad.
    public func isPointerArea(_ point: CGPoint) -> Bool {
        screen.desktopFrame.contains(point) || touchpadRects.contains { $0.contains(point) }
    }

    /// `rects` minus `hole`, each rect split into at most four non-overlapping pieces (full-width strips
    /// above and below the hole, side pieces level with it).
    static func subtract(_ hole: CGRect, from rects: [CGRect]) -> [CGRect] {
        var out: [CGRect] = []
        for r in rects {
            let i = r.intersection(hole)
            guard !i.isNull, i.width > 0, i.height > 0 else {
                out.append(r)
                continue
            }
            let parts: [CGRect] = [
                CGRect(x: r.minX, y: r.minY, width: r.width, height: i.minY - r.minY),
                CGRect(x: r.minX, y: i.maxY, width: r.width, height: r.maxY - i.maxY),
                CGRect(x: r.minX, y: i.minY, width: i.minX - r.minX, height: i.height),
                CGRect(x: i.maxX, y: i.minY, width: r.maxX - i.maxX, height: i.height),
            ]
            out += parts.filter { $0.width > 0 && $0.height > 0 }
        }
        return out
    }

    /// Joins pieces that share a whole edge, until none do.
    static func merge(_ rects: [CGRect]) -> [CGRect] {
        var out = rects
        func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }
        var changed = true
        while changed {
            changed = false
            search: for i in out.indices {
                for j in out.indices where j > i {
                    let a = out[i], b = out[j]
                    let stacked = same(a.minX, b.minX) && same(a.width, b.width) && (same(a.maxY, b.minY) || same(b.maxY, a.minY))
                    let sideBySide = same(a.minY, b.minY) && same(a.height, b.height) && (same(a.maxX, b.minX) || same(b.maxX, a.minX))
                    if stacked || sideBySide {
                        out[i] = a.union(b)
                        out.remove(at: j)
                        changed = true
                        break search
                    }
                }
            }
        }
        return out
    }
}
