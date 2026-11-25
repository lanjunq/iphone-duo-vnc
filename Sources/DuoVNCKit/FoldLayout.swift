import Foundation
import CoreGraphics

public extension LayoutEngine {
    /// Layout that also respects division regions (the iPhone Duo fold while the device is partly folded).
    ///
    /// - A horizontal division (wider than tall, "laptop" posture) that crosses the available area: the
    ///   desktop sits at the top of the part above it (top-aligned, no bar above it) and the toolbar
    ///   takes everything below it (bottom axis), as long as the part below is at least
    ///   `minimumToolbarThickness` tall and the part above is not empty.
    /// - A vertical division ("book" posture): the desktop goes to the side where it shows larger (left
    ///   on a tie), at the top of that side, with the toolbar below it on the same side; the other side
    ///   is left to the touchpad (see `SessionLayout`). If that side is too short for a toolbar, the
    ///   desktop takes the whole side and the toolbar the other side (side axis).
    /// - Otherwise (no active division, or one too close to an edge): the normal `layout(_:)`, with the
    ///   divisions added to the obstructions so neither the desktop nor the toolbar buttons cover them.
    /// The division itself is left empty.
    static func layout(_ input: Input, divisions: [CGRect], items: [ToolbarLayout.Item]? = nil) -> Output {
        let area = availableRect(input)
        let minT = minimumToolbarThickness
        let aspect = aspectRatio(input)
        let obstacles = validRects(input.obstructedRects)
        let valid = activeDivisions(divisions, in: area)
        if let d = valid.first {
            if d.width >= d.height {
                // Laptop posture.
                let top = CGRect(x: area.minX, y: area.minY, width: area.width, height: max(0, d.minY - area.minY))
                let bottom = CGRect(x: area.minX, y: d.maxY, width: area.width, height: max(0, area.maxY - d.maxY))
                if bottom.height >= minT && top.height > 0 {
                    let p = place(in: top, obstacles: obstacles, aspect: aspect, minToolbar: 0)
                    return Output(desktopFrame: p.desktop, toolbarFrame: bottom, axis: .bottom,
                                  toolbarKeepOutRects: clip(obstacles, to: bottom), fittedContentSize: p.content,
                                  availableRect: area)
                }
            } else {
                // Book posture.
                let left = CGRect(x: area.minX, y: area.minY, width: max(0, d.minX - area.minX), height: area.height)
                let right = CGRect(x: d.maxX, y: area.minY, width: max(0, area.maxX - d.maxX), height: area.height)
                let leftFit = aspectFit(aspect, in: left.size)
                let rightFit = aspectFit(aspect, in: right.size)
                let desktopIsLeft = leftFit.width * leftFit.height >= rightFit.width * rightFit.height
                let pane = desktopIsLeft ? left : right
                let other = desktopIsLeft ? right : left
                let p = place(in: pane, obstacles: obstacles, aspect: aspect, minToolbar: minT, items: items)
                if p.content.width > 0 && p.axis == .bottom && p.toolbar.height >= minT {
                    return Output(desktopFrame: p.desktop, toolbarFrame: p.toolbar, axis: .bottom,
                                  toolbarKeepOutRects: clip(obstacles, to: p.toolbar), fittedContentSize: p.content,
                                  availableRect: area)
                }
                if other.width >= minT && pane.width > 0 {
                    let whole = place(in: pane, obstacles: obstacles, aspect: aspect, minToolbar: 0)
                    return Output(desktopFrame: whole.desktop, toolbarFrame: other, axis: .side,
                                  toolbarKeepOutRects: clip(obstacles, to: other), fittedContentSize: whole.content,
                                  availableRect: area)
                }
            }
        }
        return layout(input, extraObstacles: valid, items: items)
    }

    /// The part of the first division that crosses `area`, if any.
    internal static func activeDivisions(_ divisions: [CGRect], in area: CGRect) -> [CGRect] {
        divisions.compactMap { r -> CGRect? in
            let s = r.standardized
            guard s.origin.x.isFinite, s.origin.y.isFinite, s.width.isFinite, s.height.isFinite else { return nil }
            let i = s.intersection(area)
            return (i.isNull || (i.width <= 0 && i.height <= 0)) ? nil : i
        }
    }

    /// The part of `bounds` that touch-driven content (the host list) should use so that the fold does
    /// not cross it: below a horizontal division (laptop posture: the half lying flat, under the
    /// fingers), on the larger side of a vertical one (book posture, left on a tie); without an active
    /// division `bounds` itself. A side too small to use (under `minimumToolbarThickness`) is skipped.
    static func foldFreeRect(in bounds: CGRect, divisions: [CGRect]) -> CGRect {
        let b = bounds.standardized
        guard let d = activeDivisions(divisions, in: b).first else { return b }
        if d.width >= d.height {
            let top = CGRect(x: b.minX, y: b.minY, width: b.width, height: max(0, d.minY - b.minY))
            let bottom = CGRect(x: b.minX, y: d.maxY, width: b.width, height: max(0, b.maxY - d.maxY))
            return bottom.height >= minimumToolbarThickness ? bottom : top
        }
        let left = CGRect(x: b.minX, y: b.minY, width: max(0, d.minX - b.minX), height: b.height)
        let right = CGRect(x: d.maxX, y: b.minY, width: max(0, b.maxX - d.maxX), height: b.height)
        return left.width >= right.width ? left : right
    }
}
