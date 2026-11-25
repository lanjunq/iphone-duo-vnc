import Foundation
import CoreGraphics

/// Maps the remote framebuffer (pixels) into the local desktop area (points) and back.
///
/// Model: `viewPoint = remotePoint * scale + offset`. `scale` is points per remote pixel, `offset` is
/// the view-space position of the remote origin. All mutating operations keep the invariants:
/// - `fitScale <= scale <= maxScale` (when both sizes are non-empty);
/// - on each axis, content no larger than the visible part of the fit area (`fitBounds`, by default
///   the whole view) is centered in that part; other content smaller than the view stays inside the
///   view, at least `edgeMargin` from its edges; content larger than the view covers it up to
///   `edgeMargin` (so the screen's edge shows at the pan limits, but no wider gap).
///
/// A degenerate remote or view size (zero/negative/non-finite) yields `scale == 0`, `offset == .zero`
/// and conversions that return `.zero`; nothing traps.
public struct Viewport: Equatable, Sendable {
    /// Remote framebuffer size in pixels.
    public private(set) var remoteSize: CGSize
    /// Size of the local desktop area in points.
    public private(set) var viewSize: CGSize
    /// Points per remote pixel.
    public private(set) var scale: CGFloat
    /// View-space position (points) of the remote origin.
    public private(set) var offset: CGPoint
    /// The area (view coordinates) the fitted screen is scaled to and centered in; nil = the whole view.
    /// Lets the fitted screen avoid a camera while zoomed content uses the whole view. It may reach
    /// past the view (the soft keyboard covers part of the screen): the fitted screen keeps that size
    /// and the view shows part of it.
    public private(set) var fitArea: CGRect?
    /// Points the content may leave free at the view edges once it is larger than the view. Default 0.
    public private(set) var edgeMargin: CGFloat = 0
    /// Maximum zoom expressed as a multiple of `fitScale` (default 16).
    public var maxZoomRelativeToFit: CGFloat {
        didSet {
            if !maxZoomRelativeToFit.isFinite || maxZoomRelativeToFit < 1 { maxZoomRelativeToFit = 1 }
            clampAll()
        }
    }

    /// Creates a viewport that starts fitted.
    public init(remoteSize: CGSize, viewSize: CGSize, maxZoomRelativeToFit: CGFloat = 16) {
        self.remoteSize = Viewport.sanitize(remoteSize)
        self.viewSize = Viewport.sanitize(viewSize)
        self.scale = 0
        self.offset = .zero
        self.maxZoomRelativeToFit = (maxZoomRelativeToFit.isFinite && maxZoomRelativeToFit >= 1) ? maxZoomRelativeToFit : 1
        fit()
    }

    private static func sanitize(_ s: CGSize) -> CGSize {
        let w = s.width.isFinite ? max(0, s.width) : 0
        let h = s.height.isFinite ? max(0, s.height) : 0
        return CGSize(width: w, height: h)
    }

    /// True when both sizes are non-empty, i.e. conversions are meaningful.
    public var isValid: Bool {
        remoteSize.width > 0 && remoteSize.height > 0 && viewSize.width > 0 && viewSize.height > 0
    }

    /// The scale at which the whole remote screen fits the view (aspect-fit). 0 when invalid.
    public var fitScale: CGFloat {
        guard isValid else { return 0 }
        let f = fitBounds
        return min(f.width / remoteSize.width, f.height / remoteSize.height)
    }

    /// `fitArea`, or the whole view when it is nil or does not overlap the view.
    public var fitBounds: CGRect { Viewport.fitBounds(fitArea, viewSize: viewSize) }

    private static func fitBounds(_ fitArea: CGRect?, viewSize: CGSize) -> CGRect {
        let view = CGRect(origin: .zero, size: viewSize)
        guard let a = fitArea?.standardized else { return view }
        let i = a.intersection(view)
        return (i.isNull || i.width <= 0 || i.height <= 0) ? view : a
    }

    /// Where content of `size` (the fitted remote screen) sits in a fitted viewport of `viewSize`
    /// with this `fitArea` and `edgeMargin`, in view coordinates: the same placement `fit()` gives,
    /// for layouts that need the picture's position without a viewport (`SessionLayout.pictureRect`).
    public static func fittedFrame(size: CGSize, viewSize: CGSize, fitArea: CGRect?, edgeMargin: CGFloat) -> CGRect {
        let origin = clamped(.zero, content: size, viewSize: viewSize, fitBounds: fitBounds(fitArea, viewSize: viewSize),
                             margin: edgeMargin)
        return CGRect(origin: origin, size: size)
    }

    /// Largest allowed scale: `fitScale * maxZoomRelativeToFit`.
    public var maxScale: CGFloat { fitScale * maxZoomRelativeToFit }

    /// `scale / fitScale` (1 = fitted). 0 when invalid.
    public var zoomRelativeToFit: CGFloat {
        let f = fitScale
        return f > 0 ? scale / f : 0
    }

    /// True when the viewport shows the whole remote screen.
    public var isFitted: Bool { isValid && abs(scale - fitScale) <= fitScale * 1e-9 }

    /// The visible part of the remote screen, in remote pixels (clipped to the remote bounds).
    public var visibleRemoteRect: CGRect {
        guard isValid, scale > 0 else { return .zero }
        let r = CGRect(x: -offset.x / scale, y: -offset.y / scale,
                       width: viewSize.width / scale, height: viewSize.height / scale)
        return r.intersection(CGRect(origin: .zero, size: remoteSize))
    }

    /// The remote screen's frame in view coordinates.
    public var contentFrame: CGRect {
        CGRect(x: offset.x, y: offset.y, width: remoteSize.width * scale, height: remoteSize.height * scale)
    }

    // MARK: Conversions

    /// Continuous remote coordinate under a view point (not clamped to the remote bounds).
    public func remotePoint(forView p: CGPoint) -> CGPoint {
        guard scale > 0 else { return .zero }
        return CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale)
    }

    /// View point of a continuous remote coordinate.
    public func viewPoint(forRemote p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y)
    }

    // MARK: Mutations

    /// Shows the whole remote screen, centered.
    public mutating func fit() {
        scale = fitScale
        offset = .zero
        clampOffset()
    }

    /// Changes the remote size (DesktopSize) and re-fits.
    public mutating func setRemoteSize(_ size: CGSize) {
        remoteSize = Viewport.sanitize(size)
        fit()
    }

    /// Changes the view size (rotation, fold, keyboard), the fit area and the edge margin while
    /// preserving the relative zoom and the remote point at the view center. A fitted viewport stays
    /// fitted. Non-finite fit areas count as nil; non-finite or negative margins as 0.
    public mutating func setViewSize(_ size: CGSize, fitArea: CGRect? = nil, edgeMargin: CGFloat = 0) {
        let newSize = Viewport.sanitize(size)
        let newArea: CGRect? = fitArea.flatMap { a -> CGRect? in
            let s = a.standardized
            return (s.origin.x.isFinite && s.origin.y.isFinite && s.width.isFinite && s.height.isFinite) ? s : nil
        }
        let newMargin: CGFloat = edgeMargin.isFinite ? max(0, edgeMargin) : 0
        guard newSize != viewSize || newArea != self.fitArea || newMargin != self.edgeMargin else { return }
        let wasFitted = isFitted || !isValid
        let relZoom = zoomRelativeToFit
        let center = remotePoint(forView: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2))
        viewSize = newSize
        self.fitArea = newArea
        self.edgeMargin = newMargin
        if wasFitted { fit(); return }
        scale = fitScale * relZoom
        clampScale()
        offset = CGPoint(x: viewSize.width / 2 - center.x * scale, y: viewSize.height / 2 - center.y * scale)
        clampOffset()
    }

    /// Multiplies the scale by `factor` (clamped to `fitScale...maxScale`), keeping the remote point
    /// under the view point `anchor` fixed where clamping allows. Non-finite or non-positive factors
    /// are ignored.
    public mutating func zoom(by factor: CGFloat, around anchor: CGPoint) {
        guard isValid, factor.isFinite, factor > 0, anchor.x.isFinite, anchor.y.isFinite else { return }
        setScale(scale * factor, around: anchor)
    }

    /// Sets an absolute zoom relative to fit (clamped), keeping the remote point under `anchor` fixed.
    public mutating func setZoomRelativeToFit(_ zoom: CGFloat, around anchor: CGPoint) {
        guard isValid, zoom.isFinite, zoom > 0 else { return }
        setScale(fitScale * zoom, around: anchor)
    }

    /// Centers the view on a remote point at the given relative zoom (clamped at the edges).
    public mutating func center(onRemote p: CGPoint, zoomRelativeToFit zoom: CGFloat) {
        guard isValid, zoom.isFinite, zoom > 0, p.x.isFinite, p.y.isFinite else { return }
        scale = fitScale * zoom
        clampScale()
        offset = CGPoint(x: viewSize.width / 2 - p.x * scale, y: viewSize.height / 2 - p.y * scale)
        clampOffset()
    }

    private mutating func setScale(_ newScale: CGFloat, around anchor: CGPoint) {
        let remoteAnchor = remotePoint(forView: anchor)
        scale = newScale
        clampScale()
        offset = CGPoint(x: anchor.x - remoteAnchor.x * scale, y: anchor.y - remoteAnchor.y * scale)
        clampOffset()
    }

    /// Moves the content by `delta` points (content follows the finger), clamped.
    public mutating func pan(by delta: CGVector) {
        guard isValid, delta.dx.isFinite, delta.dy.isFinite else { return }
        offset.x += delta.dx
        offset.y += delta.dy
        clampOffset()
    }

    /// Pans the minimum amount so that `remotePoint` lies at least `margin` points inside the view
    /// edges (if the view is too small for the margin, the point is centered on that axis).
    /// Returns true if the offset changed.
    @discardableResult
    public mutating func ensureVisible(remotePoint p: CGPoint, margin: CGFloat) -> Bool {
        ensureVisible(remotePoint: p, margins: CGSize(width: margin, height: margin))
    }

    /// `ensureVisible` with a margin per axis (`width` left and right, `height` top and bottom).
    @discardableResult
    public mutating func ensureVisible(remotePoint p: CGPoint, margins: CGSize) -> Bool {
        guard isValid, p.x.isFinite, p.y.isFinite else { return false }
        let mx = margins.width.isFinite ? max(0, margins.width) : 0
        let my = margins.height.isFinite ? max(0, margins.height) : 0
        let before = offset
        let v = viewPoint(forRemote: p)
        offset.x += Viewport.correction(v.x, extent: viewSize.width, margin: mx)
        offset.y += Viewport.correction(v.y, extent: viewSize.height, margin: my)
        clampOffset()
        return offset != before
    }

    /// The follow margins: on each axis `fraction` of the view's extent, at least `minimum` points.
    /// The cursor moves freely in the middle; in the outer ring it pushes the view along.
    public func followMargins(fraction: CGFloat, minimum: CGFloat) -> CGSize {
        let f: CGFloat = fraction.isFinite ? max(0, fraction) : 0
        let m: CGFloat = minimum.isFinite ? max(0, minimum) : 0
        return CGSize(width: max(m, viewSize.width * f), height: max(m, viewSize.height * f))
    }

    private static func correction(_ v: CGFloat, extent: CGFloat, margin: CGFloat) -> CGFloat {
        if margin * 2 >= extent { return extent / 2 - v }
        if v < margin { return margin - v }
        if v > extent - margin { return (extent - margin) - v }
        return 0
    }

    // MARK: Clamping

    private mutating func clampAll() {
        clampScale()
        clampOffset()
    }

    private mutating func clampScale() {
        guard isValid else { scale = 0; return }
        if !scale.isFinite { scale = fitScale }
        scale = min(max(scale, fitScale), maxScale)
    }

    private mutating func clampOffset() {
        guard isValid, scale > 0 else { offset = .zero; return }
        offset = Viewport.clamped(offset, content: CGSize(width: remoteSize.width * scale, height: remoteSize.height * scale),
                                  viewSize: viewSize, fitBounds: fitBounds, margin: edgeMargin)
    }

    /// `offset` clamped as the type's invariants say, for content of size `content`.
    private static func clamped(_ offset: CGPoint, content: CGSize, viewSize: CGSize, fitBounds f: CGRect,
                                margin: CGFloat) -> CGPoint {
        CGPoint(x: clampAxis(offset.x, content: content.width, view: viewSize.width,
                             fitStart: f.minX, fitLength: f.width, margin: margin),
                y: clampAxis(offset.y, content: content.height, view: viewSize.height,
                             fitStart: f.minY, fitLength: f.height, margin: margin))
    }

    private static func clampAxis(_ o: CGFloat, content: CGFloat, view: CGFloat,
                                  fitStart: CGFloat, fitLength: CGFloat, margin: CGFloat) -> CGFloat {
        // The visible part of the fit area; a tiny tolerance so that the fitted content (exactly the
        // fit length) counts as fitting.
        let lo = max(fitStart, 0), hi = min(fitStart + fitLength, view)
        if content <= hi - lo + 1e-6 { return lo + (hi - lo - content) / 2 }
        let m: CGFloat = view > 2 * margin ? margin : 0
        if !o.isFinite { return (view - content) / 2 }
        if content <= view - 2 * m { return min(view - content - m, max(m, o)) }
        return min(m, max(view - content - m, o))
    }
}

/// The zoom steps of the ⊖ ⊕ keys, relative to fit (1 = the whole screen). A pinch can stop anywhere
/// (up to the viewport's maximum); a step from there goes to the neighbouring step.
public enum ZoomSteps {
    public static let levels: [CGFloat] = [1, 1.5, 2, 2.5, 3]
    /// Zooms within this of a step count as that step.
    static let tolerance: CGFloat = 0.01

    /// The step ⊕ goes to from `zoom`: the smallest step above it; nil at or above the top step.
    public static func above(_ zoom: CGFloat) -> CGFloat? {
        guard zoom.isFinite else { return nil }
        return levels.first { $0 > zoom + tolerance }
    }

    /// The step ⊖ goes to from `zoom`: the largest step below it; nil at fit.
    public static func below(_ zoom: CGFloat) -> CGFloat? {
        guard zoom.isFinite else { return nil }
        return levels.last { $0 < zoom - tolerance }
    }

    /// The zoom shown in the zoom badge: "2×", "1.5×", "3.7×" (one decimal at most).
    public static func label(_ zoom: CGFloat) -> String {
        guard zoom.isFinite, zoom > 0 else { return "1×" }
        let tenths: Int = Int((zoom * 10).rounded())
        return tenths % 10 == 0 ? "\(tenths / 10)×" : "\(tenths / 10).\(tenths % 10)×"
    }
}
