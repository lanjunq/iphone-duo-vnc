import Foundation
import CoreGraphics

/// Edge insets without UIKit (convert from `UIEdgeInsets` field by field).
public struct LayoutInsets: Equatable, Sendable {
    public var top: CGFloat
    public var left: CGFloat
    public var bottom: CGFloat
    public var right: CGFloat
    public init(top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
    public static let zero = LayoutInsets()
}

/// Session screen layout: the desktop area plus a toolbar that takes all leftover space.
public enum LayoutEngine {
    /// Minimum toolbar thickness in points.
    public static let minimumToolbarThickness: CGFloat = 56
    /// Placements whose desktop area is within this fraction of the largest one count as about equal;
    /// among those, one whose toolbar keys all get the minimum size wins (see `place`).
    public static let nearlyEqualDesktopFraction: CGFloat = 0.10

    public enum ToolbarAxis: Equatable, Sendable {
        /// Horizontal bar below the desktop (leftover space is vertical).
        case bottom
        /// Vertical bar beside the desktop, on the trailing (right) side (leftover space is horizontal).
        case side
    }

    public struct Input: Equatable, Sendable {
        /// The container's bounds (points).
        public var bounds: CGRect
        public var safeAreaInsets: LayoutInsets
        /// Areas that cannot show content (fold, camera), in container coordinates.
        public var obstructedRects: [CGRect]
        /// Remote width / height (e.g. 16/9). Non-finite or <= 0 is treated as 16/9.
        public var remoteAspectRatio: CGFloat
        /// Height of the on-screen keyboard overlapping the container's bottom edge (0 = hidden).
        public var keyboardHeight: CGFloat

        public init(bounds: CGRect, safeAreaInsets: LayoutInsets = .zero, obstructedRects: [CGRect] = [],
                    remoteAspectRatio: CGFloat, keyboardHeight: CGFloat = 0) {
            self.bounds = bounds
            self.safeAreaInsets = safeAreaInsets
            self.obstructedRects = obstructedRects
            self.remoteAspectRatio = remoteAspectRatio
            self.keyboardHeight = keyboardHeight
        }
    }

    public struct Output: Equatable, Sendable {
        /// The desktop of the chosen placement, which decided the toolbar's side and size. The session
        /// screen fits the remote screen in its own display area instead (`SessionLayout.fitRect`).
        var desktopFrame: CGRect
        public var toolbarFrame: CGRect
        public var axis: ToolbarAxis
        /// Parts of the toolbar that controls must avoid (obstructions crossing it), in container coordinates.
        public var toolbarKeepOutRects: [CGRect]
        /// Size the remote screen occupies inside `desktopFrame` when fitted.
        var fittedContentSize: CGSize
        /// The area the session screen may use (see `availableRect(_:)`), in container coordinates.
        public var availableRect: CGRect = .zero
    }

    /// Computes the layout.
    ///
    /// Rules: the available area is the bounds minus the safe area (see `availableRect(_:)`), with the
    /// bottom raised to the top of the keyboard. The remote screen is aspect-fitted next to a
    /// minimum-thickness toolbar, either above a bottom bar or beside a side bar, and never over an
    /// obstruction (camera); beside a side bar it may also run down over the home indicator
    /// (`pictureRect(_:)`) when that makes it larger. The placement that gives the larger fitted
    /// desktop wins (ties → bottom, then the earliest position, then the one clear of the home
    /// indicator). With `items`, a placement whose desktop is less than `nearlyEqualDesktopFraction`
    /// smaller than the largest wins instead if it shows more buttons. The desktop frame is exactly as
    /// large as the fitted content along
    /// the toolbar axis (rounded down to whole points), so the toolbar absorbs all leftover space on
    /// that side — no black bars there.
    public static func layout(_ input: Input, items: [ToolbarLayout.Item]? = nil) -> Output {
        layout(input, extraObstacles: [], items: items)
    }

    static func layout(_ input: Input, extraObstacles: [CGRect], items: [ToolbarLayout.Item]?) -> Output {
        let area = availableRect(input)
        let obstacles = validRects(input.obstructedRects) + validRects(extraObstacles)
        let p = place(in: area, obstacles: obstacles, aspect: aspectRatio(input), minToolbar: minimumToolbarThickness,
                      items: items, pictureBottom: pictureRect(input).maxY)
        return Output(desktopFrame: p.desktop, toolbarFrame: p.toolbar, axis: p.axis,
                      toolbarKeepOutRects: clip(obstacles, to: p.toolbar), fittedContentSize: p.content,
                      availableRect: area)
    }

    struct Placement {
        var desktop: CGRect
        var toolbar: CGRect
        var axis: ToolbarAxis
        var content: CGSize
    }

    /// Places the desktop and a toolbar of at least `minToolbar` inside `area`, avoiding `obstacles`.
    ///
    /// Bottom bar: the desktop starts at the top of `area` or just below an obstacle, and takes the
    /// widest horizontal span free of obstacles at that height. Side bar: the same along the other axis.
    /// The candidate with the largest fitted desktop wins; the toolbar is everything on its far side.
    /// With `items`: among the candidates whose desktop is within `nearlyEqualDesktopFraction` of the
    /// largest, one whose toolbar keys all get the minimum size (`ToolbarLayout.Placement.fits`) wins, then the larger desktop.
    ///
    /// `pictureBottom` (at or below `area.maxY`): how far down a desktop beside a side bar may reach
    /// (over the home indicator). Such a candidate is considered after the one that stops at
    /// `area.maxY`, so it only wins when its desktop is larger. This only picks the toolbar; whether
    /// the fitted screen itself reaches over the home indicator is decided in the display area the
    /// toolbar leaves (`SessionLayout.make`), which can be wider than this candidate's desktop.
    static func place(in area: CGRect, obstacles: [CGRect], aspect: CGFloat, minToolbar: CGFloat,
                      items: [ToolbarLayout.Item]? = nil, pictureBottom: CGFloat? = nil) -> Placement {
        var candidates: [Placement] = []
        func consider(_ p: Placement) { candidates.append(p) }
        guard area.width > 0, area.height > 0 else {
            return Placement(desktop: CGRect(origin: area.origin, size: .zero), toolbar: area, axis: .bottom, content: .zero)
        }
        // Bottom bar.
        let tops = [area.minY] + obstacles.map { $0.maxY }.filter { $0 > area.minY && $0 < area.maxY }.sorted()
        for y0 in tops {
            let availH = area.maxY - y0 - minToolbar
            guard availH > 0 else { continue }
            let band = CGRect(x: area.minX, y: y0, width: area.width, height: availH)
            for span in freeSpans(from: area.minX, to: area.maxX, blockers: obstacles.compactMap { overlap($0, band)?.horizontal }) {
                let fit = aspectFit(aspect, in: CGSize(width: span.1 - span.0, height: availH))
                let h = floor(fit.height)
                let desktop = CGRect(x: span.0, y: y0, width: span.1 - span.0, height: h)
                let toolbar = CGRect(x: area.minX, y: y0 + h, width: area.width, height: area.maxY - y0 - h)
                consider(Placement(desktop: desktop, toolbar: toolbar, axis: .bottom, content: fit))
            }
        }
        // Side bar (trailing).
        let lefts = [area.minX] + obstacles.map { $0.maxX }.filter { $0 > area.minX && $0 < area.maxX }.sorted()
        let bottoms = [area.maxY] + [pictureBottom].compactMap { $0 }.filter { $0.isFinite && $0 > area.maxY }
        for bottom in bottoms {
            for x0 in lefts {
                let availW = area.maxX - x0 - minToolbar
                guard availW > 0 else { continue }
                let band = CGRect(x: x0, y: area.minY, width: availW, height: bottom - area.minY)
                for span in freeSpans(from: area.minY, to: bottom, blockers: obstacles.compactMap { overlap($0, band)?.vertical }) {
                    let fit = aspectFit(aspect, in: CGSize(width: availW, height: span.1 - span.0))
                    let w = floor(fit.width)
                    let desktop = CGRect(x: x0, y: span.0, width: w, height: span.1 - span.0)
                    let toolbar = CGRect(x: x0 + w, y: area.minY, width: area.maxX - x0 - w, height: area.height)
                    consider(Placement(desktop: desktop, toolbar: toolbar, axis: .side, content: fit))
                }
            }
        }
        return choose(candidates, obstacles: obstacles, items: items)
            ?? Placement(desktop: CGRect(origin: area.origin, size: .zero), toolbar: area, axis: .bottom, content: .zero)
    }

    /// Picks among `candidates` (in preference order) as described in `place`.
    private static func choose(_ candidates: [Placement], obstacles: [CGRect], items: [ToolbarLayout.Item]?) -> Placement? {
        func area(_ p: Placement) -> CGFloat { p.content.width * p.content.height }
        // Largest desktop; earlier candidates win near-ties (bottom before side, earliest position first).
        var largest: Placement? = nil
        for p in candidates where largest == nil || area(p) > area(largest!) + 0.5 { largest = p }
        guard let top = largest, let items = items, !items.isEmpty else { return largest }
        /// 1 when every key gets at least the minimum size in this placement's toolbar.
        func shown(_ p: Placement) -> Int {
            let origin = p.toolbar.origin
            let local = CGRect(origin: .zero, size: p.toolbar.size)
            let keepOut = clip(obstacles, to: p.toolbar).map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
            return ToolbarLayout.layout(items: items, in: local, axis: p.axis, keepOut: keepOut).fits ? 1 : 0
        }
        var best = top
        var bestShown = shown(top)
        let floorArea = area(top) * (1 - nearlyEqualDesktopFraction)
        for p in candidates where area(p) >= floorArea {
            let n = shown(p)
            if n > bestShown || (n == bestShown && area(p) > area(best) + 0.5) {
                best = p
                bestShown = n
            }
        }
        return best
    }

    /// The part of `r` inside `band` as x and y intervals, or nil when they do not overlap with a positive area.
    private static func overlap(_ r: CGRect, _ band: CGRect) -> (horizontal: (CGFloat, CGFloat), vertical: (CGFloat, CGFloat))? {
        let i = r.intersection(band)
        guard !i.isNull, i.width > 0, i.height > 0 else { return nil }
        return ((i.minX, i.maxX), (i.minY, i.maxY))
    }

    /// Intervals of [lo, hi] not covered by `blockers`.
    private static func freeSpans(from lo: CGFloat, to hi: CGFloat, blockers: [(CGFloat, CGFloat)]) -> [(CGFloat, CGFloat)] {
        var out: [(CGFloat, CGFloat)] = []
        var cursor = lo
        for b in blockers.sorted(by: { $0.0 < $1.0 }) {
            if b.0 > cursor { out.append((cursor, min(b.0, hi))) }
            cursor = max(cursor, b.1)
            if cursor >= hi { break }
        }
        if cursor < hi { out.append((cursor, hi)) }
        return out.filter { $0.1 > $0.0 }
    }

    static func aspectRatio(_ input: Input) -> CGFloat {
        (input.remoteAspectRatio.isFinite && input.remoteAspectRatio > 0) ? input.remoteAspectRatio : 16.0 / 9.0
    }

    /// Finite, standardized, non-empty rects.
    static func validRects(_ rects: [CGRect]) -> [CGRect] {
        rects.compactMap { r -> CGRect? in
            let s = r.standardized
            guard s.origin.x.isFinite, s.origin.y.isFinite, s.width.isFinite, s.height.isFinite,
                  s.width > 0, s.height > 0 else { return nil }
            return s
        }
    }

    /// The parts of `rects` that overlap `frame`.
    static func clip(_ rects: [CGRect], to frame: CGRect) -> [CGRect] {
        rects.compactMap { r -> CGRect? in
            let i = r.intersection(frame)
            return (i.isNull || i.isEmpty) ? nil : i
        }
    }

    /// Bounds minus the safe area, with the bottom raised to the top of the keyboard: where the
    /// controls go.
    ///
    /// Reported obstructions describe the screen's hardware (camera, Dynamic Island, sensor strip).
    /// When there are any, the insets along the top and the sides are given back: such an inset is
    /// either the housing itself (avoided as the obstruction instead; on the iPhone Duo outer screen
    /// the camera sits in one corner but the inset runs along the whole edge) or the padding iOS
    /// mirrors on the opposite side, with nothing behind it. The bottom inset is the home indicator, a
    /// system gesture zone rather than hardware: it always stays. Without any reported obstruction
    /// (older systems, or a launch where the system has not reported them) the safe area is kept as
    /// is, since an inset may then hide hardware the layout knows nothing about.
    static func availableRect(_ input: Input) -> CGRect {
        let b = input.bounds.standardized
        guard b.origin.x.isFinite, b.origin.y.isFinite, b.width.isFinite, b.height.isFinite else { return .zero }
        func f(_ v: CGFloat) -> CGFloat { v.isFinite ? max(0, v) : 0 }
        let i = input.safeAreaInsets
        let reported = !validRects(input.obstructedRects).isEmpty
        let top = reported ? 0 : f(i.top), left = reported ? 0 : f(i.left), right = reported ? 0 : f(i.right)
        let bottom = max(f(i.bottom), f(input.keyboardHeight))
        let w = max(0, b.width - left - right)
        let h = max(0, b.height - top - bottom)
        return CGRect(x: b.minX + left, y: b.minY + top, width: w, height: h)
    }

    /// `availableRect(_:)` reaching down over the home indicator to the keyboard or the screen's bottom
    /// edge: where the fitted desktop may go. The home indicator is drawn over the picture's bottom
    /// edge rather than hiding it, so the desktop only goes there when that makes it larger.
    static func pictureRect(_ input: Input) -> CGRect {
        var r = availableRect(input)
        let b = input.bounds.standardized
        guard r.width > 0, b.maxY.isFinite else { return r }
        let keyboard = input.keyboardHeight.isFinite ? max(0, input.keyboardHeight) : 0
        r.size.height = max(r.height, b.maxY - keyboard - r.minY)
        return r
    }

    static func aspectFit(_ aspect: CGFloat, in size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        if size.width / size.height > aspect {
            return CGSize(width: size.height * aspect, height: size.height)
        }
        return CGSize(width: size.width, height: size.width / aspect)
    }
}
