import Foundation
import CoreGraphics

public extension LayoutEngine {
    /// Layout that also respects division regions (the iPhone Duo fold while the device is partly folded).
    ///
    /// - A horizontal division (wider than tall, "laptop" posture) that crosses the available area: the
    ///   desktop sits at the top of the part above it (top-aligned, no bar above it) and the toolbar
    ///   takes everything below it (bottom axis), as long as the part below is at least
    ///   `minimumToolbarThickness` tall and the part above is not empty (see `laptopFold`).
    /// - A vertical division ("book" posture, the inner screen held sideways) is ignored: the layout is
    ///   the same as unfolded, the desktop spans the fold.
    /// - Otherwise (no active division, or one too close to an edge): the normal `layout(_:)`, with the
    ///   divisions added to the obstructions so neither the desktop nor the toolbar buttons cover them.
    static func layout(_ input: Input, divisions: [CGRect], items: [ToolbarLayout.Item]? = nil) -> Output {
        let area = availableRect(input)
        let aspect = aspectRatio(input)
        let obstacles = validRects(input.obstructedRects)
        if let d = laptopFold(input, divisions: divisions) {
            let top = CGRect(x: area.minX, y: area.minY, width: area.width, height: max(0, d.minY - area.minY))
            let bottom = CGRect(x: area.minX, y: d.maxY, width: area.width, height: max(0, area.maxY - d.maxY))
            let p = place(in: top, obstacles: obstacles, aspect: aspect, minToolbar: 0)
            return Output(desktopFrame: p.desktop, toolbarFrame: bottom, axis: .bottom,
                          toolbarKeepOutRects: clip(obstacles, to: bottom), fittedContentSize: p.content,
                          availableRect: area)
        }
        return layout(input, extraObstacles: layoutDivisions(divisions, in: area), items: items)
    }

    /// The fold of the laptop posture (a horizontal division crossing the available area with a part
    /// above it and at least `minimumToolbarThickness` below it), clipped to the available area; nil in
    /// every other posture.
    static func laptopFold(_ input: Input, divisions: [CGRect]) -> CGRect? {
        let area = availableRect(input)
        guard let d = layoutDivisions(divisions, in: area).first else { return nil }
        let above = d.minY - area.minY
        let below = area.maxY - d.maxY
        return (above > 0 && below >= minimumToolbarThickness) ? d : nil
    }

    /// The active divisions the layout respects: horizontal ones only. A vertical division (book
    /// posture) splits nothing.
    static func layoutDivisions(_ divisions: [CGRect], in area: CGRect) -> [CGRect] {
        activeDivisions(divisions, in: area).filter { $0.width >= $0.height }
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
    /// fingers; the part above if the part below is under `minimumToolbarThickness`). A vertical
    /// division (book posture) and no active division give `bounds` itself.
    static func foldFreeRect(in bounds: CGRect, divisions: [CGRect]) -> CGRect {
        let b = bounds.standardized
        guard let d = layoutDivisions(divisions, in: b).first else { return b }
        let top = CGRect(x: b.minX, y: b.minY, width: b.width, height: max(0, d.minY - b.minY))
        let bottom = CGRect(x: b.minX, y: d.maxY, width: b.width, height: max(0, b.maxY - d.maxY))
        return bottom.height >= minimumToolbarThickness ? bottom : top
    }
}
