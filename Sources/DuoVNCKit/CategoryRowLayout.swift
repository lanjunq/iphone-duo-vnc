import Foundation
import CoreGraphics

/// Where an open category's row goes: one lane right next to the toolbar's keys, on the display
/// side (above a bottom bar, left of a side bar), as wide (tall) as the toolbar. It takes the edge
/// of the display area nearest the keys, which is usually blank space beside the fitted desktop; on
/// screens without such room it covers the desktop's edge a little.
public enum CategoryRowLayout {
    public struct Placement: Equatable, Sendable {
        /// The row, in container coordinates.
        public var row: CGRect
        /// One key per action of the category, in the row's own coordinates.
        public var keys: [KeyFrame]
    }

    public static func layout(_ category: ControlCategory, in layout: SessionLayout) -> Placement {
        let toolbar: CGRect = layout.screen.toolbarFrame
        let band: CGRect = layout.buttons.band.offsetBy(dx: toolbar.minX, dy: toolbar.minY)
        guard !layout.buttons.band.isEmpty else { return Placement(row: .zero, keys: []) }
        let thickness: CGFloat = ToolbarStyle.maxLaneThickness + 2 * ToolbarStyle.edgeInset
        let gap: CGFloat = SessionLayout.touchpadGap
        let row: CGRect
        switch layout.screen.axis {
        case .bottom:
            row = CGRect(x: toolbar.minX, y: band.minY - gap - thickness, width: toolbar.width, height: thickness)
        case .side:
            row = CGRect(x: band.minX - gap - thickness, y: toolbar.minY, width: thickness, height: toolbar.height)
        }
        let items: [ToolbarLayout.Item] = category.actions.indices.map { ToolbarLayout.Item(id: String($0)) }
        let placed = ToolbarLayout.layout(items: items, in: CGRect(origin: .zero, size: row.size),
                                          axis: layout.screen.axis, maxLanes: 1)
        let keys: [KeyFrame] = zip(category.actions, items).map { KeyFrame(action: $0, frame: placed.frames[$1.id] ?? .zero) }
        return Placement(row: row, keys: keys)
    }
}

public struct KeyFrame: Equatable, Sendable {
    public var action: ControlAction
    public var frame: CGRect
}

public extension ToolbarItem {
    /// One key per action of the toolbar, in the placement's coordinates (toolbar-local), in visual
    /// order. The zoom pair's position is split into ⊖ and ⊕ (⊕ on top in a column).
    static func keyFrames(_ placement: ToolbarLayout.Placement, axis: LayoutEngine.ToolbarAxis) -> [KeyFrame] {
        var out: [KeyFrame] = []
        for item in allCases {
            guard let f = placement.frames[item.rawValue] else { continue }
            let actions: [ControlAction] = item.actions
            guard actions.count == 2 else {
                out += actions.map { KeyFrame(action: $0, frame: f) }
                continue
            }
            let s: CGFloat = ToolbarStyle.keySpacing
            switch axis {
            case .bottom:
                let w: CGFloat = (f.width - s) / 2
                out.append(KeyFrame(action: actions[0], frame: CGRect(x: f.minX, y: f.minY, width: w, height: f.height)))
                out.append(KeyFrame(action: actions[1], frame: CGRect(x: f.maxX - w, y: f.minY, width: w, height: f.height)))
            case .side:
                let h: CGFloat = (f.height - s) / 2
                out.append(KeyFrame(action: actions[1], frame: CGRect(x: f.minX, y: f.minY, width: f.width, height: h)))
                out.append(KeyFrame(action: actions[0], frame: CGRect(x: f.minX, y: f.maxY - h, width: f.width, height: h)))
            }
        }
        return out
    }
}
