import Foundation
import CoreGraphics

/// What a touch at a point of the session screen does (see `GestureRouter`).
public enum TouchRegion: Equatable, Sendable {
    /// Buttons, the fold, cameras, the bezel strips: session gestures ignore it.
    case none
    /// Trackpad: the display area in every posture but the laptop one, and the touchpad panel below
    /// the fold in the laptop posture.
    case pointer
    /// The upright upper half in the laptop posture: gestures control the local view (pan, zoom).
    case view
}

/// The whole session screen: the display area, the toolbar's buttons (`LayoutEngine`,
/// `ToolbarLayout`), and in the laptop posture the touchpad panel below the fold.
///
/// Display area (`displayRect`): everything except the button lanes (kept `touchpadGap` away) up to
/// the screen edges, safe area and camera corners included; in the laptop posture the whole part above
/// the fold. The desktop view covers it; zoomed content may fill all of it. The fitted remote screen
/// is centered in `fitArea`: the largest part of the display area its aspect-fitted picture can take
/// without covering an obstruction (camera) or leaving the layout's available rect (so without a
/// reported camera it keeps to the safe area), inset by `desktopBorderInset` so the screen border fits.
/// It may also reach over the home indicator (`LayoutEngine.pictureRect`) when that makes it larger.
///
/// With the soft keyboard up the toolbar steps aside (no buttons, `toolbarHidden`; the key strip above
/// the keyboard takes over) and the display area ends at the keyboard, but `fitArea` and `fitRect` are
/// those of the screen the user had before the keyboard came up (toolbar shown, no keyboard): the
/// fitted screen keeps its size. The viewport centers it in the visible part of the fit area, and
/// where it no longer fits that part, shows the part around the cursor. `pictureRect` is where the
/// fitted screen then is: the viewport's own placement (`Viewport.fittedFrame`) of the fitted screen
/// in the display area. Without the keyboard it is `fitRect`.
///
/// Touchpad panel (`touchpadRects`, laptop posture only): the part below the fold that is not the
/// button lanes and not an obstruction, at least `minimumTouchpadSide` in both directions. In every
/// other posture the display area's blank parts take trackpad gestures and nothing is drawn for them.
public struct SessionLayout: Equatable, Sendable {
    public static let minimumTouchpadSide: CGFloat = 44
    public static let touchpadGap: CGFloat = 6
    /// Room kept around the fitted screen, and at the view edges when zoomed, for the 1 pt screen border.
    public static let desktopBorderInset: CGFloat = 2

    public var screen: LayoutEngine.Output
    /// Button frames, in toolbar-local coordinates (origin at `screen.toolbarFrame.origin`).
    public var buttons: ToolbarLayout.Placement
    /// Toolbar keep-out rects in toolbar-local coordinates.
    public var toolbarKeepOut: [CGRect]
    /// The visible touchpad panel below the fold (laptop posture), in container coordinates; empty otherwise.
    public var touchpadRects: [CGRect]
    /// Where the desktop view goes, in container coordinates.
    public var displayRect: CGRect = .zero
    /// The part of the display area the fitted screen is centered in, in container coordinates.
    public var fitArea: CGRect = .zero
    /// The fitted remote screen, in container coordinates.
    public var fitRect: CGRect = .zero
    /// Where the fitted remote screen is on screen, in container coordinates: `fitRect` placed in the
    /// display area by the viewport's rule; it differs from `fitRect` only while the keyboard is up.
    public var pictureRect: CGRect = .zero
    /// True in the laptop posture (inner screen upright, partly folded, fold across it).
    public var isLaptopPosture: Bool = false
    /// Obstructions and folds, in container coordinates: touches there do nothing.
    public var blockedRects: [CGRect] = []
    /// True while the soft keyboard is up: the toolbar steps aside and `buttons` is empty.
    public var toolbarHidden: Bool = false

    /// The session screen for `input`; `items` are the toolbar's keys, whether or not the keyboard is up.
    /// `keyboardUp`: the soft keyboard, or its key strip alone, is up (the screen takes typing); nil
    /// means whenever `input.keyboardHeight` is positive. The strip can be up while no keyboard height
    /// is reported (seen with a hardware keyboard on the iPhone Duo inner screen), and a keyboard
    /// height can be reported for another view's keyboard (an entry sheet).
    public static func make(_ input: LayoutEngine.Input, divisions: [CGRect] = [],
                            items: [ToolbarLayout.Item], keyboardUp: Bool? = nil) -> SessionLayout {
        let keyboard = input.keyboardHeight.isFinite ? max(0, input.keyboardHeight) : 0
        guard keyboardUp ?? (keyboard > 0) else { return arrange(input, divisions: divisions, items: items, fit: nil) }
        var before = input
        before.keyboardHeight = 0
        let reference = arrange(before, divisions: divisions, items: items, fit: nil)
        var layout = arrange(input, divisions: divisions, items: [], fit: (reference.fitArea, reference.fitRect))
        layout.toolbarHidden = true
        return layout
    }

    /// The layout for `input` with these toolbar keys; `fit` (fit area, fitted screen) replaces the
    /// fit this layout would compute itself.
    private static func arrange(_ input: LayoutEngine.Input, divisions: [CGRect], items: [ToolbarLayout.Item],
                                fit given: (area: CGRect, screen: CGRect)?) -> SessionLayout {
        let screen = LayoutEngine.layout(input, divisions: divisions, items: items)
        let origin = screen.toolbarFrame.origin
        let keepOut = screen.toolbarKeepOutRects.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
        let local = CGRect(origin: .zero, size: screen.toolbarFrame.size)
        let buttons = ToolbarLayout.layout(items: items, in: local, axis: screen.axis, keepOut: keepOut)

        let gap = touchpadGap
        let band = buttons.band.isEmpty ? CGRect.null : buttons.band.offsetBy(dx: origin.x, dy: origin.y)
        let obstructions = LayoutEngine.validRects(input.obstructedRects)
        let folds = LayoutEngine.layoutDivisions(divisions, in: screen.availableRect)
        // The screen, with the bottom raised to the keyboard.
        var base = input.bounds.standardized
        if !(base.origin.x.isFinite && base.origin.y.isFinite && base.width.isFinite && base.height.isFinite) {
            base = .zero
        }
        let keyboard = input.keyboardHeight.isFinite ? max(0, input.keyboardHeight) : 0
        base.size.height = max(0, base.height - keyboard)

        var display = base
        var touchpad: [CGRect] = []
        let laptopFold = LayoutEngine.laptopFold(input, divisions: divisions)
        if let fold = laptopFold {
            display.size.height = max(0, fold.minY - base.minY)
            let lower = CGRect(x: screen.availableRect.minX, y: fold.maxY, width: screen.availableRect.width,
                               height: max(0, screen.availableRect.maxY - fold.maxY))
            var pieces: [CGRect] = lower.isEmpty ? [] : [lower]
            var holes: [CGRect] = obstructions
            if !band.isNull { holes.append(band.insetBy(dx: -gap, dy: -gap)) }
            for hole in holes { pieces = subtract(hole, from: pieces) }
            touchpad = merge(pieces).filter { $0.width >= minimumTouchpadSide && $0.height >= minimumTouchpadSide }
        } else if !band.isNull {
            switch screen.axis {
            case .bottom: display.size.height = max(0, band.minY - gap - base.minY)
            case .side: display.size.width = max(0, band.minX - gap - base.minX)
            }
        }
        var fit: (area: CGRect, screen: CGRect)
        if let given {
            fit = given
        } else {
            // The fitted screen keeps to the area the controls use (the whole sensor inset when the
            // system reports no camera position), or reaches over the home indicator when larger.
            // `LayoutEngine.place` asks the same question for its candidates, but about its own
            // desktop beside a minimum toolbar; the answer here is about the display area that is
            // left, so the two can differ (screens with a side bar in portrait proportions).
            let aspect = LayoutEngine.aspectRatio(input)
            func placement(_ allowed: CGRect) -> (area: CGRect, screen: CGRect) {
                let base = display.intersection(allowed)
                return fitPlacement(in: base.isNull ? .zero : base, obstacles: obstructions + folds, aspect: aspect)
            }
            fit = placement(screen.availableRect)
            let extended = placement(LayoutEngine.pictureRect(input))
            if extended.screen.width > fit.screen.width + 0.5 { fit = extended }
        }
        return SessionLayout(screen: screen, buttons: buttons, toolbarKeepOut: keepOut, touchpadRects: touchpad,
                             displayRect: display, fitArea: fit.area, fitRect: fit.screen,
                             pictureRect: picture(fit, in: display),
                             isLaptopPosture: laptopFold != nil, blockedRects: obstructions + folds)
    }

    /// The fitted screen `fit.screen` as the viewport places it in `display` (`PointerInputController`
    /// hands the viewport the same display size, fit area and edge margin).
    private static func picture(_ fit: (area: CGRect, screen: CGRect), in display: CGRect) -> CGRect {
        guard !fit.screen.isEmpty, display.width > 0, display.height > 0 else { return fit.screen }
        let o = display.origin
        return Viewport.fittedFrame(size: fit.screen.size, viewSize: display.size,
                                    fitArea: fit.area.offsetBy(dx: -o.x, dy: -o.y), edgeMargin: desktopBorderInset)
            .offsetBy(dx: o.x, dy: o.y)
    }

    /// The fit area and the fitted screen inside `display` (see the type's documentation).
    static func fitPlacement(in display: CGRect, obstacles: [CGRect], aspect: CGFloat) -> (area: CGRect, screen: CGRect) {
        let inner = display.insetBy(dx: desktopBorderInset, dy: desktopBorderInset)
        guard !inner.isNull, inner.width > 0, inner.height > 0 else { return (.zero, .zero) }
        let p = LayoutEngine.place(in: inner, obstacles: obstacles, aspect: aspect, minToolbar: 0)
        guard p.content.width > 0, p.content.height > 0 else { return (.zero, .zero) }
        // `place` puts the picture at the start of the widest free span; the free area runs from there
        // to the far edge along the other axis.
        let area: CGRect = p.axis == .bottom
            ? CGRect(x: p.desktop.minX, y: p.desktop.minY, width: p.desktop.width, height: inner.maxY - p.desktop.minY)
            : CGRect(x: p.desktop.minX, y: p.desktop.minY, width: inner.maxX - p.desktop.minX, height: p.desktop.height)
        let fitted = LayoutEngine.aspectFit(aspect, in: area.size)
        let screen = CGRect(x: area.minX + (area.width - fitted.width) / 2, y: area.minY + (area.height - fitted.height) / 2,
                            width: fitted.width, height: fitted.height)
        return (area, screen)
    }

    /// What a touch at `point` (container coordinates) does.
    public func region(at point: CGPoint) -> TouchRegion {
        if blockedRects.contains(where: { $0.contains(point) }) { return .none }
        if displayRect.contains(point) { return isLaptopPosture ? .view : .pointer }
        if touchpadRects.contains(where: { $0.contains(point) }) { return .pointer }
        return .none
    }

    /// Whether `point` (container coordinates) takes session gestures at all.
    public func isPointerArea(_ point: CGPoint) -> Bool { region(at: point) != .none }

    /// The part of the fitted screen the overlays on it go in (loading screen, stats panel, toast, lock
    /// badge), in container coordinates: `pictureRect` within the display area and the fit area (so
    /// clear of a camera when the keyboard leaves only part of the screen visible). Empty when there is
    /// no fitted screen.
    public var visiblePicture: CGRect {
        let r = pictureRect.intersection(fitArea).intersection(displayRect)
        return r.isNull ? .zero : r
    }

    /// The top edge of `visiblePicture`: where the overlays along the picture's top start.
    public var pictureTop: CGFloat { visiblePicture.isEmpty ? displayRect.minY : visiblePicture.minY }

    /// Where an overlay of `size` along the top of the picture goes (the toast, the zoom level), in
    /// container coordinates: centered on the visible picture, 12 pt below its top. `content` is the
    /// remote screen's current frame when it may be zoomed (container coordinates; nil = fitted): the
    /// overlay then goes at the top of the visible part of the fit area. When the overlay would cover
    /// `keepOut` (the stats panel in the picture's top left corner) it goes right of it if the picture
    /// has room there, otherwise below it.
    public func topOverlayFrame(size: CGSize, content: CGRect? = nil, keepOut: CGRect? = nil) -> CGRect {
        let margin: CGFloat = 12, gap: CGFloat = 8
        var anchor = visiblePicture
        if let content {
            let shown = content.intersection(fitArea).intersection(displayRect)
            if !shown.isNull, !shown.isEmpty { anchor = shown }
        }
        if anchor.isEmpty { anchor = displayRect }
        var frame = CGRect(x: anchor.midX - size.width / 2, y: anchor.minY + margin, width: size.width, height: size.height)
        guard let k = keepOut, !k.isNull, !k.isEmpty, frame.intersects(k.insetBy(dx: -gap, dy: -gap)) else { return frame }
        let right = CGRect(x: k.maxX + gap, y: frame.minY, width: anchor.maxX - gap - (k.maxX + gap), height: size.height)
        if right.width >= size.width {
            frame.origin.x = right.midX - size.width / 2
        } else {
            frame.origin.y = k.maxY + gap
        }
        return frame
    }

    /// Where the lock badge (a square of side `side`) goes, in container coordinates: below the visible
    /// picture's lower left corner when the display area has room there, otherwise just inside it.
    public func lockBadgeFrame(side: CGFloat) -> CGRect {
        let margin: CGFloat = 8
        let picture = visiblePicture
        guard !picture.isEmpty else { return CGRect(x: displayRect.minX + margin, y: displayRect.minY + margin, width: side, height: side) }
        let below = picture.maxY + margin
        let y = below + side + margin <= displayRect.maxY ? below : picture.maxY - margin - side
        return CGRect(x: picture.minX + margin, y: y, width: side, height: side)
    }

    /// `rects` minus `hole`, each rect split into at most four non-overlapping pieces (full-width strips
    /// above and below the hole, side pieces level with it).
    public static func subtract(_ hole: CGRect, from rects: [CGRect]) -> [CGRect] {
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
    public static func merge(_ rects: [CGRect]) -> [CGRect] {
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

    /// A point inside the trackpad outside the desktop, for scripted touches (`touchpad` anchor): the
    /// center of the largest piece at least 44 pt each way of the touchpad panel (laptop posture), or
    /// else of the display area's blank part outside the fitted screen as shown (`pictureRect`, kept
    /// 8 pt clear of it) and the blocked regions. Nil when there is none.
    public var trackpadAnchor: CGPoint? {
        var pieces: [CGRect] = touchpadRects
        if pieces.isEmpty {
            pieces = [displayRect]
            for hole in [pictureRect.insetBy(dx: -8, dy: -8)] + blockedRects {
                pieces = SessionLayout.subtract(hole, from: pieces)
            }
            pieces = SessionLayout.merge(pieces)
        }
        return pieces.filter { $0.width >= 44 && $0.height >= 44 }
            .max { $0.width * $0.height < $1.width * $1.height }
            .map { CGPoint(x: $0.midX, y: $0.midY) }
    }
}
