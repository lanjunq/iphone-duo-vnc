import Foundation
import CoreGraphics

/// Pointer button mask. Bit values are identical to RFC 6143 §7.5.5 (and `RFBButtonMask` in RFBBase),
/// so the app converts with `RFBButtonMask(rawValue: buttons.rawValue)`.
public struct PointerButtons: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let left = PointerButtons(rawValue: 1 << 0)
    public static let middle = PointerButtons(rawValue: 1 << 1)
    public static let right = PointerButtons(rawValue: 1 << 2)
}

/// Haptic / visual feedback the UI may give.
public enum PointerFeedback: Equatable, Sendable {
    case click
    case doubleClick
    case rightClick
    /// A tap-and-a-half drag pressed the left button.
    case dragBegan
    /// A drag released the left button.
    case dragEnded
    /// A multi-finger swipe pressed its shortcut.
    case swipe
}

/// One thing for the UI to do, in order.
public enum PointerAction: Equatable, Sendable {
    /// Send a PointerEvent at remote pixel (x, y) with this button state.
    case sendPointer(x: Int, y: Int, buttons: PointerButtons)
    /// Send scroll-wheel clicks at remote pixel (x, y), with `buttons` held.
    /// Sign convention: `deltaY > 0` = wheel DOWN (RFB button 5, shows content further down),
    /// `deltaY < 0` = wheel UP (button 4); `deltaX > 0` = wheel RIGHT (button 7), `deltaX < 0` = LEFT (6).
    /// At most one of the axes is usually non-zero; magnitude = number of wheel clicks.
    case sendScroll(x: Int, y: Int, deltaX: Int, deltaY: Int, buttons: PointerButtons)
    /// The viewport changed; redraw with this value (also readable as `engine.viewport`).
    case viewportChanged(Viewport)
    /// Show or hide the magnifier loupe around the cursor.
    case loupe(visible: Bool)
    /// Give feedback (haptic tick etc.).
    case feedback(PointerFeedback)
    /// Press this key combination (a multi-finger swipe's shortcut, `TrackpadSwipe.keyCombo`).
    case sendKeys(KeyCombo)
}

/// One sample of a finger's touch: its location in the desktop view (may lie outside the bounds)
/// and its `UITouch.timestamp` (seconds, system uptime).
public struct TouchSample: Equatable, Sendable {
    public var location: CGPoint
    public var timestamp: TimeInterval
    public init(location: CGPoint, timestamp: TimeInterval) {
        self.location = location
        self.timestamp = timestamp
    }

    var isValid: Bool { location.x.isFinite && location.y.isFinite && timestamp.isFinite }
}

/// Tunables for `PointerEngine`. All distances are in view points unless stated otherwise.
public struct PointerEngineConfiguration: Equatable, Sendable {
    /// Pointer acceleration. The cursor moves `gain(forSpeed:)` view points per point of finger travel,
    /// where the gain depends on the finger speed (points per second): `slowGain` at or below
    /// `slowSpeed`, `fastGain` at or above `fastSpeed`, linear in between. Because the gain is in view
    /// space, zooming in moves the cursor proportionally fewer remote pixels for the same finger motion.
    /// Defaults 0.25 / 2.5.
    public var slowGain: CGFloat
    public var fastGain: CGFloat
    /// Finger speeds (points per second) where the gain curve starts and stops rising. Defaults 50 / 1000.
    public var slowSpeed: CGFloat
    public var fastSpeed: CGFloat
    /// A touch is a tap while it has travelled at most this far from where it went down; beyond that
    /// it moves the cursor (or drags). Default 8.
    public var tapSlop: CGFloat
    /// A touch released within this many seconds without leaving `tapSlop` clicks; held longer it
    /// does nothing. Default 0.35.
    public var tapMaxDuration: TimeInterval
    /// Tap-and-a-half drag: a touch that goes down at most `tapDragInterval` seconds after a tap ended,
    /// within `tapDragRadius` points of that tap, holds the left button once it moves beyond `tapSlop`
    /// (and is simply the second click of a double click if it lifts without moving). An interval of 0
    /// disables dragging. Defaults 0.3 s / 50 pt.
    public var tapDragInterval: TimeInterval
    public var tapDragRadius: CGFloat
    /// Remote pixels the content moves per scroll-wheel click. Two-finger scrolling converts finger
    /// travel to remote pixels at the current viewport scale (so the content follows the fingers, and
    /// zooming in sends proportionally fewer clicks) and divides by this. Default 2: macOS Screen
    /// Sharing scrolls one point per click, two pixels on a Retina desktop
    /// (`docs/macos-screen-sharing-notes.md`).
    public var scrollRemotePixelsPerStep: CGFloat
    /// Multiplier on two-finger scrolling: the content moves `scrollGain` times as far as the fingers
    /// (1 = it follows the fingers exactly). Applies at every zoom level and on both axes. Default 2.
    public var scrollGain: CGFloat
    /// Upper bound of wheel clicks emitted per axis for one gesture update. Clicks beyond it are not
    /// dropped: they are sent with the following updates and at the end of the gesture. Keep it at or
    /// below `RFBClient`'s per-call limit (100). Default 100.
    public var maxScrollStepsPerUpdate: Int
    /// Natural (iOS-style) scrolling: moving the fingers up scrolls the content up, i.e. wheel down.
    /// Default true.
    public var naturalScrolling: Bool
    /// Viewport follow (`Viewport.followMargins`): when zoomed, the cursor moves freely in the middle
    /// of the view; once it enters the outer ring (`followFraction` of the view on each side, at least
    /// `followMinimum` points) it pushes the view along. Defaults 0.2 / 40.
    public var followFraction: CGFloat
    public var followMinimum: CGFloat
    /// Multi-finger swipe: with at least `swipeFingers` fingers down, the fingers' centroid travelling
    /// `swipeDistance` points along one axis, at least `swipeAxisRatio` times as far as along the other,
    /// presses the swipe's shortcut once. Defaults 3 / 50 / 2.
    public var swipeFingers: Int
    public var swipeDistance: CGFloat
    public var swipeAxisRatio: CGFloat

    public init(slowGain: CGFloat = 0.25, fastGain: CGFloat = 2.5, slowSpeed: CGFloat = 50, fastSpeed: CGFloat = 1000,
                tapSlop: CGFloat = 8, tapMaxDuration: TimeInterval = 0.35,
                tapDragInterval: TimeInterval = 0.3, tapDragRadius: CGFloat = 50,
                scrollRemotePixelsPerStep: CGFloat = 2, scrollGain: CGFloat = 2, maxScrollStepsPerUpdate: Int = 100,
                naturalScrolling: Bool = true, followFraction: CGFloat = 0.2, followMinimum: CGFloat = 40,
                swipeFingers: Int = 3, swipeDistance: CGFloat = 50, swipeAxisRatio: CGFloat = 2) {
        self.slowGain = slowGain
        self.fastGain = fastGain
        self.slowSpeed = slowSpeed
        self.fastSpeed = fastSpeed
        self.tapSlop = tapSlop
        self.tapMaxDuration = tapMaxDuration
        self.tapDragInterval = tapDragInterval
        self.tapDragRadius = tapDragRadius
        self.scrollRemotePixelsPerStep = scrollRemotePixelsPerStep
        self.scrollGain = scrollGain
        self.maxScrollStepsPerUpdate = maxScrollStepsPerUpdate
        self.naturalScrolling = naturalScrolling
        self.followFraction = followFraction
        self.followMinimum = followMinimum
        self.swipeFingers = swipeFingers
        self.swipeDistance = swipeDistance
        self.swipeAxisRatio = swipeAxisRatio
    }

    /// View points of cursor travel per point of finger travel at `speed` points per second.
    /// Non-finite or negative speeds count as 0; non-finite or negative gains count as 0.
    public func gain(forSpeed speed: CGFloat) -> CGFloat {
        let slow: CGFloat = slowGain.isFinite ? max(0, slowGain) : 0
        let fast: CGFloat = fastGain.isFinite ? max(0, fastGain) : 0
        let v: CGFloat = speed.isFinite ? max(0, speed) : 0
        guard slowSpeed.isFinite, fastSpeed.isFinite, v > slowSpeed else { return slow }
        guard fastSpeed > slowSpeed, v < fastSpeed else { return fast }
        return slow + (fast - slow) * (v - slowSpeed) / (fastSpeed - slowSpeed)
    }
}

/// The trackpad interaction model. Pure, deterministic, UIKit-free.
///
/// The whole desktop area works like a laptop trackpad: finger position and cursor position are
/// unrelated. The UI feeds the raw one-finger touch stream (`TouchSample`s with `UITouch.timestamp`),
/// recognized two-finger gestures and toolbar commands; each call returns the ordered `PointerAction`s
/// to apply. The engine classifies one-finger touches itself (tap, tap-and-a-half drag, move) and owns
/// the remote cursor position (continuous, in remote pixels), the held buttons and the `Viewport`.
///
/// One finger:
/// - tap (lift within `tapMaxDuration` without leaving `tapSlop`) = left click at the cursor, sent at
///   once; two quick taps are two clicks, which the remote side counts as a double click;
/// - slide = relative cursor motion with speed-dependent gain; the cursor never jumps to the finger;
/// - tap, then touch again within `tapDragInterval` and slide = drag with the left button held;
/// - holding still, for any time, presses nothing.
///
/// Three or more fingers (`swipeFingers`) make a multi-finger swipe: the first swipe direction the
/// fingers' centroid clearly travels in presses its `TrackpadSwipe` shortcut, once; the touch sequence
/// then belongs to the swipe until every finger has lifted, so nothing else (scroll, pinch, two-finger
/// tap) starts from its remaining fingers. A multi-finger tap, or fingers that never travel far
/// enough, send nothing.
///
/// State machine (`mode`):
/// - `.idle` — nothing in progress.
/// - `.tracking` — a finger is down but has not left `tapSlop` yet: nothing sent, no loupe.
/// - `.moving` — the finger slides: the cursor follows relatively; loupe visible; ends without clicking.
/// - `.dragging` — tap-and-a-half: left button held while the cursor moves; released on end/cancel.
/// - `.scrolling` — two-finger drag: wheel clicks at the cursor; the content moves `scrollGain` × the finger travel.
/// - `.pinching` — pinch: zoom around the centroid and pan with centroid movement.
/// - `.swiping` — three or more fingers went down: at most one swipe shortcut, nothing else.
/// Beginning any gesture or discrete command (tap, click...) first finishes the current one cleanly
/// (buttons released, loupe hidden), so a lost `ended` event can never leave the engine stuck. `changed`/`ended` events for a gesture that is not the current mode are ignored.
/// Coordinates sent are integer remote pixels: `floor` of the continuous cursor, which is clamped to
/// `[0, width-1] x [0, height-1]`.
public struct PointerEngine: Sendable {
    public enum Mode: Equatable, Sendable {
        case idle
        case tracking
        case moving
        case dragging
        case scrolling
        case pinching
        case swiping
    }

    public var configuration: PointerEngineConfiguration
    public private(set) var viewport: Viewport
    public private(set) var mode: Mode = .idle
    /// Continuous cursor position in remote pixels (always clamped to the remote bounds).
    public private(set) var cursor: CGPoint
    /// Buttons currently held down on the remote side.
    public private(set) var buttons: PointerButtons = []
    /// Whether the last one-finger touch that lifted was a tap (it clicked), not a slide or a drag.
    public private(set) var lastTouchWasTap: Bool = false

    /// The last one-finger tap (when it lifted and where), for tap-and-a-half; nil once anything else happens.
    private var lastTap: TouchSample?
    /// The current one-finger touch: where and when it went down, whether it may become a
    /// tap-and-a-half drag, its previous sample and its smoothed speed (points per second).
    private var touchDown: TouchSample = TouchSample(location: .zero, timestamp: 0)
    private var touchMayDrag: Bool = false
    private var lastTouch: TouchSample = TouchSample(location: .zero, timestamp: 0)
    private var touchSpeed: CGFloat = 0
    /// Wheel clicks owed by the current two-finger drag (fractional; whole clicks beyond the
    /// per-update cap wait here for the next update).
    private var scrollRemainder: CGVector = .zero
    private var lastPinchScale: CGFloat = 1
    private var lastPinchCentroid: CGPoint = .zero
    /// The multi-finger swipe: fingers down at the last sample, the centroid then, the centroid's
    /// travel so far (counted only while enough fingers stay down and their number does not change),
    /// and whether the swipe has pressed its shortcut.
    private var swipeFingerCount: Int = 0
    private var lastSwipeCentroid: CGPoint = .zero
    private var swipeTravel: CGVector = .zero
    private var swipeFired: Bool = false
    private var lastSent: (x: Int, y: Int, buttons: PointerButtons)?

    public init(viewport: Viewport, configuration: PointerEngineConfiguration = PointerEngineConfiguration()) {
        self.viewport = viewport
        self.configuration = configuration
        // Start in the middle of the remote screen.
        self.cursor = CGPoint(x: viewport.remoteSize.width / 2, y: viewport.remoteSize.height / 2)
        self.cursor = clamped(cursor)
    }

    /// The current follow margins (see `PointerEngineConfiguration.followFraction`).
    public var followMargins: CGSize {
        viewport.followMargins(fraction: configuration.followFraction, minimum: configuration.followMinimum)
    }

    /// Whether the loupe is wanted: while a slide or a drag moves the cursor (the `.loupe` actions
    /// report the changes).
    public var wantsLoupe: Bool { mode == .moving || mode == .dragging }

    /// Integer remote pixel of the cursor (what is sent on the wire).
    public var cursorPixel: (x: Int, y: Int) { pixel(cursor) }

    /// View point of the center of the cursor's pixel, for drawing the local cursor/loupe.
    public var cursorViewPoint: CGPoint {
        let p = cursorPixel
        return viewport.viewPoint(forRemote: CGPoint(x: CGFloat(p.x) + 0.5, y: CGFloat(p.y) + 0.5))
    }

    // MARK: - Viewport management

    /// The desktop area changed size (rotation, fold, keyboard), or its fit area or edge margin (see
    /// `Viewport.setViewSize`). Only an actual change follows the cursor, so that a layout pass does
    /// not undo a pan the user made with `panViewport(by:)`.
    public mutating func setViewSize(_ size: CGSize, fitArea: CGRect? = nil, edgeMargin: CGFloat = 0) -> [PointerAction] {
        let before = viewport
        viewport.setViewSize(size, fitArea: fitArea, edgeMargin: edgeMargin)
        var out: [PointerAction] = []
        let changed = viewport.viewSize != before.viewSize || viewport.fitArea != before.fitArea
        if changed {
            // Brings the cursor into view when the content does not fit the view (zoomed in, or the
            // soft keyboard covers part of the fitted screen); a no-op when it does.
            viewport.ensureVisible(remotePoint: cursor, margins: followMargins)
        }
        if viewport != before { out.append(.viewportChanged(viewport)) }
        return out
    }

    /// The remote screen changed size (DesktopSize). Re-fits and clamps the cursor; sends nothing.
    public mutating func setRemoteSize(_ size: CGSize) -> [PointerAction] {
        viewport.setRemoteSize(size)
        cursor = clamped(cursor)
        lastSent = nil
        return [.viewportChanged(viewport)]
    }

    /// Pans the local picture by `delta` view points (the content follows the finger), clamped.
    /// Moves neither the cursor nor anything on the remote side, and does not pull the view back to
    /// the cursor; the next cursor move does (`followMargin`).
    public mutating func panViewport(by delta: CGVector) -> [PointerAction] {
        let before = viewport
        viewport.pan(by: delta)
        return viewport != before ? [.viewportChanged(viewport)] : []
    }

    /// Show the whole screen.
    public mutating func fit() -> [PointerAction] {
        let before = viewport
        viewport.fit()
        return viewport != before ? [.viewportChanged(viewport)] : []
    }

    /// ⊕ (`in: true`) or ⊖: to the neighbouring `ZoomSteps` level, anchored at the cursor (see
    /// `zoom(to:)`). Nothing happens beyond the first or last step. Sends nothing.
    public mutating func zoomStep(in zoomIn: Bool) -> [PointerAction] {
        let current: CGFloat = viewport.zoomRelativeToFit
        guard viewport.isValid, let level = zoomIn ? ZoomSteps.above(current) : ZoomSteps.below(current) else { return [] }
        return zoom(to: level)
    }

    /// Whether ⊖ / ⊕ would change the zoom.
    public var canZoomOut: Bool { viewport.isValid && ZoomSteps.below(viewport.zoomRelativeToFit) != nil }
    public var canZoomIn: Bool { viewport.isValid && ZoomSteps.above(viewport.zoomRelativeToFit) != nil }

    /// Zooms to `zoom` (relative to fit, clamped to the viewport's range) around the cursor: the
    /// cursor keeps its place on screen where the pan limits allow, and the viewport then follows it
    /// so it stays inside the follow margins. 1 = fit. Ends any gesture in progress; sends nothing but
    /// a button release that ending a drag needs.
    public mutating func zoom(to zoom: CGFloat) -> [PointerAction] {
        guard viewport.isValid, zoom.isFinite, zoom > 0 else { return [] }
        var out = finishCurrentMode()
        let before = viewport
        if zoom <= 1 + ZoomSteps.tolerance {
            viewport.fit()
        } else {
            viewport.setZoomRelativeToFit(zoom, around: cursorViewPoint)
            viewport.ensureVisible(remotePoint: cursor, margins: followMargins)
        }
        if viewport != before { out.append(.viewportChanged(viewport)) }
        return out
    }

    // MARK: - One-finger touch stream

    /// The first finger went down. Nothing is sent and the cursor does not move.
    public mutating func oneFingerBegan(_ sample: TouchSample) -> [PointerAction] {
        guard viewport.isValid, sample.isValid else { return [] }
        var mayDrag: Bool = false
        if let tap = lastTap, configuration.tapDragInterval > 0 {
            let gap: TimeInterval = sample.timestamp - tap.timestamp
            mayDrag = gap >= 0 && gap <= configuration.tapDragInterval
                && distance(sample.location, tap.location) <= configuration.tapDragRadius
        }
        let out = finishCurrentMode()
        mode = .tracking
        touchDown = sample
        lastTouch = sample
        touchMayDrag = mayDrag
        touchSpeed = 0
        return out
    }

    /// The finger moved. Once it leaves `tapSlop` the touch becomes a move (or a tap-and-a-half drag)
    /// and the whole travel since touch-down is applied, so there is no dead zone.
    public mutating func oneFingerMoved(_ sample: TouchSample) -> [PointerAction] {
        guard mode == .tracking || mode == .moving || mode == .dragging, sample.isValid else { return [] }
        let previous: TouchSample = lastTouch
        let dt: TimeInterval = sample.timestamp - previous.timestamp
        let step: CGFloat = distance(sample.location, previous.location)
        if dt > 0 {
            // Light smoothing of the per-event speed; touch events arrive every 8-16 ms.
            touchSpeed = 0.5 * touchSpeed + 0.5 * step / CGFloat(max(dt, 0.004))
        }
        lastTouch = sample
        var out: [PointerAction] = []
        var from: CGPoint = previous.location
        if mode == .tracking {
            guard distance(sample.location, touchDown.location) > configuration.tapSlop else { return [] }
            from = touchDown.location
            out.append(.loupe(visible: true))
            if touchMayDrag {
                mode = .dragging
                buttons = [.left]
                out.append(sendPointerForced())
                out.append(.feedback(.dragBegan))
            } else {
                mode = .moving
            }
        }
        out += moveCursor(by: CGVector(dx: sample.location.x - from.x, dy: sample.location.y - from.y), speed: touchSpeed)
        return out
    }

    /// The finger lifted. A tap clicks at the cursor; a move ends without clicking; a drag releases.
    public mutating func oneFingerEnded(_ sample: TouchSample) -> [PointerAction] {
        lastTouchWasTap = false
        guard mode == .tracking || mode == .moving || mode == .dragging, sample.isValid else { return [] }
        var out = oneFingerMoved(sample)
        guard mode == .tracking else { return out + finishCurrentMode() }
        let isTap: Bool = sample.timestamp - touchDown.timestamp <= configuration.tapMaxDuration
        out += finishCurrentMode()
        lastTouchWasTap = isTap
        if isTap {
            out += clickSequence(.left, count: 1)
            out.append(.feedback(.click))
            lastTap = sample
        }
        return out
    }

    /// The touch was cancelled (a second finger went down, or the system took the touch): never
    /// clicks; a drag releases the button.
    public mutating func oneFingerCancelled() -> [PointerAction] {
        guard mode == .tracking || mode == .moving || mode == .dragging else { return [] }
        return finishCurrentMode()
    }

    // MARK: - Two-finger scroll

    /// Two-finger drag began.
    /// Ignored during a multi-finger swipe: its fingers never scroll.
    public mutating func scrollBegan() -> [PointerAction] {
        guard mode != .swiping else { return [] }
        let out = finishCurrentMode()
        mode = .scrolling
        scrollRemainder = .zero
        return out
    }

    /// Two-finger drag moved by `translation` points since the previous call (incremental, not cumulative).
    /// The content moves `scrollGain` times as far as the fingers: `translation` is converted to remote
    /// pixels at the current viewport scale, multiplied by `scrollGain`, then divided into wheel clicks
    /// of `scrollRemotePixelsPerStep`. At most
    /// `maxScrollStepsPerUpdate` clicks per axis go out per call; the rest is carried to later calls.
    public mutating func scrollChanged(by translation: CGVector) -> [PointerAction] {
        guard mode == .scrolling, translation.dx.isFinite, translation.dy.isFinite else { return [] }
        let pixelsPerStep = configuration.scrollRemotePixelsPerStep
        let gain = configuration.scrollGain
        let s = viewport.scale
        guard pixelsPerStep.isFinite, pixelsPerStep > 0, gain.isFinite, gain > 0, s > 0 else { return [] }
        // Natural scrolling: fingers up (dy < 0) → wheel down (+). Traditional: fingers up → wheel up (-).
        let sign: CGFloat = configuration.naturalScrolling ? -1 : 1
        let k = sign * gain / (s * pixelsPerStep)
        scrollRemainder.dx = boundedScrollBacklog(scrollRemainder.dx + translation.dx * k)
        scrollRemainder.dy = boundedScrollBacklog(scrollRemainder.dy + translation.dy * k)
        return takeScrollSteps()
    }

    /// Two-finger drag ended: clicks still owed (held back by the per-update cap) are sent now, in
    /// chunks of at most `maxScrollStepsPerUpdate`; the sub-click remainder is discarded.
    public mutating func scrollEnded() -> [PointerAction] {
        guard mode == .scrolling else { return [] }
        var out: [PointerAction] = []
        while true {
            let a = takeScrollSteps()
            if a.isEmpty { break }
            out += a
        }
        mode = .idle
        scrollRemainder = .zero
        return out
    }

    // MARK: - Pinch

    /// Pinch began at `centroid` (view points). A centroid outside the view (a pinch on the touchpad
    /// beside the desktop) counts as the nearest point of the view, here and in `pinchChanged`.
    /// Ignored during a multi-finger swipe.
    public mutating func pinchBegan(centroid: CGPoint) -> [PointerAction] {
        guard mode != .swiping, finite(centroid) else { return [] }
        let centroid = clampedToView(centroid)
        let out = finishCurrentMode()
        mode = .pinching
        lastPinchScale = 1
        lastPinchCentroid = centroid
        return out
    }

    /// Pinch changed. `scale` is the recognizer's cumulative scale since the pinch began (1 = unchanged).
    public mutating func pinchChanged(scale: CGFloat, centroid: CGPoint) -> [PointerAction] {
        guard mode == .pinching, scale.isFinite, scale > 0, lastPinchScale > 0, finite(centroid) else { return [] }
        let centroid = clampedToView(centroid)
        let before = viewport
        viewport.zoom(by: scale / lastPinchScale, around: centroid)
        viewport.pan(by: CGVector(dx: centroid.x - lastPinchCentroid.x, dy: centroid.y - lastPinchCentroid.y))
        lastPinchScale = scale
        lastPinchCentroid = centroid
        return viewport != before ? [.viewportChanged(viewport)] : []
    }

    /// Pinch ended. With `recallCursor`, a cursor the pinch left outside the view is brought back:
    /// to the nearest point of the view, then in to the follow margins. Only the cursor moves (one
    /// pointer event, no button); the view stays where the pinch put it.
    public mutating func pinchEnded(recallCursor: Bool = true) -> [PointerAction] {
        guard mode == .pinching else { return [] }
        mode = .idle
        guard recallCursor, viewport.isValid else { return [] }
        let v = cursorViewPoint
        let size = viewport.viewSize
        guard v.x < 0 || v.y < 0 || v.x > size.width || v.y > size.height else { return [] }
        let m = followMargins
        func inside(_ value: CGFloat, _ extent: CGFloat, _ margin: CGFloat) -> CGFloat {
            margin * 2 >= extent ? extent / 2 : min(max(value, margin), extent - margin)
        }
        let target = CGPoint(x: inside(v.x, size.width, m.width), y: inside(v.y, size.height, m.height))
        return moveCursor(to: viewport.remotePoint(forView: target))
    }

    // MARK: - Multi-finger swipe

    /// `fingers` fingers (at least `swipeFingers`) are down, their centroid at `centroid`: ends whatever
    /// was in progress (a two-finger scroll or pinch the extra finger joined) and starts a swipe.
    /// Nothing is sent and the cursor does not move. Fewer fingers do nothing.
    public mutating func multiFingerBegan(_ centroid: TouchSample, fingers: Int) -> [PointerAction] {
        guard viewport.isValid, centroid.isValid, fingers >= max(1, configuration.swipeFingers) else { return [] }
        let out = finishCurrentMode()
        mode = .swiping
        swipeFingerCount = fingers
        lastSwipeCentroid = centroid.location
        swipeTravel = .zero
        swipeFired = false
        return out
    }

    /// The fingers moved, or their number changed (fingers landing or lifting move the centroid,
    /// so a change of count only re-bases it). Once the travel is long enough and clearly along one
    /// axis, presses that direction's shortcut; at most once per swipe.
    public mutating func multiFingerMoved(_ centroid: TouchSample, fingers: Int) -> [PointerAction] {
        guard mode == .swiping, centroid.isValid else { return [] }
        let countChanged: Bool = fingers != swipeFingerCount
        let delta = CGVector(dx: centroid.location.x - lastSwipeCentroid.x, dy: centroid.location.y - lastSwipeCentroid.y)
        swipeFingerCount = fingers
        lastSwipeCentroid = centroid.location
        guard !swipeFired, !countChanged, fingers >= configuration.swipeFingers else { return [] }
        swipeTravel.dx += delta.dx
        swipeTravel.dy += delta.dy
        guard let swipe = recognizedSwipe() else { return [] }
        swipeFired = true
        return [.sendKeys(swipe.keyCombo), .feedback(.swipe)]
    }

    /// Every finger lifted: the swipe is over. Sends nothing.
    public mutating func multiFingerEnded() -> [PointerAction] {
        guard mode == .swiping else { return [] }
        return finishCurrentMode()
    }

    /// The direction the swipe's travel has clearly taken, if any. Screen y grows downwards.
    private func recognizedSwipe() -> TrackpadSwipe? {
        let distance: CGFloat = configuration.swipeDistance
        let ratio: CGFloat = configuration.swipeAxisRatio
        guard distance.isFinite, distance > 0, ratio.isFinite, ratio >= 1 else { return nil }
        let ax: CGFloat = abs(swipeTravel.dx), ay: CGFloat = abs(swipeTravel.dy)
        if ay >= distance && ay >= ax * ratio { return swipeTravel.dy < 0 ? .up : .down }
        if ax >= distance && ax >= ay * ratio { return swipeTravel.dx < 0 ? .left : .right }
        return nil
    }

    // MARK: - Toolbar / discrete commands

    /// Left click (press + release) at the cursor.
    public mutating func click() -> [PointerAction] {
        guard viewport.isValid else { return [] }
        let out = finishCurrentMode()
        return out + clickSequence(.left, count: 1) + [.feedback(.click)]
    }

    /// Two left clicks back to back at the cursor.
    public mutating func doubleClick() -> [PointerAction] {
        guard viewport.isValid else { return [] }
        let out = finishCurrentMode()
        return out + clickSequence(.left, count: 2) + [.feedback(.doubleClick)]
    }

    /// Right click at the cursor (toolbar button and two-finger tap).
    public mutating func rightClick() -> [PointerAction] {
        guard viewport.isValid else { return [] }
        let out = finishCurrentMode()
        return out + clickSequence(.right, count: 1) + [.feedback(.rightClick)]
    }

    /// Two-finger tap: right click at the cursor (not at the tap location). Ignored during a
    /// multi-finger swipe.
    public mutating func twoFingerTap() -> [PointerAction] {
        guard mode != .swiping else { return [] }
        return rightClick()
    }

    /// Abort whatever is in progress (gesture cancelled, app backgrounded, disconnect):
    /// releases held buttons and hides the loupe.
    public mutating func cancel() -> [PointerAction] { finishCurrentMode() }

    // MARK: - Internals

    /// Ends the current mode cleanly. Releases buttons with a pointer event if any are held.
    private mutating func finishCurrentMode() -> [PointerAction] {
        var out: [PointerAction] = []
        switch mode {
        case .moving, .dragging:
            out.append(.loupe(visible: false))
        case .idle, .tracking, .scrolling, .pinching, .swiping:
            break
        }
        let wasDragging = mode == .dragging
        mode = .idle
        scrollRemainder = .zero
        swipeTravel = .zero
        swipeFingerCount = 0
        lastTap = nil
        if !buttons.isEmpty {
            buttons = []
            out.append(sendPointerForced())
            if wasDragging { out.append(.feedback(.dragEnded)) }
        }
        return out
    }

    /// Relative cursor motion: `translation` finger points × gain(speed) view points, converted to
    /// remote pixels at the current viewport scale.
    private mutating func moveCursor(by translation: CGVector, speed: CGFloat) -> [PointerAction] {
        let s = viewport.scale
        guard s > 0, translation.dx.isFinite, translation.dy.isFinite else { return [] }
        let g = configuration.gain(forSpeed: speed) / s
        return moveCursor(to: CGPoint(x: cursor.x + translation.dx * g, y: cursor.y + translation.dy * g))
    }

    /// Moves the (continuous) cursor, clamps it, follows it with the viewport and emits a pointer
    /// event if the integer pixel or the buttons changed since the last event.
    private mutating func moveCursor(to p: CGPoint) -> [PointerAction] {
        guard finite(p) else { return [] }
        cursor = clamped(p)
        var out: [PointerAction] = []
        if viewport.ensureVisible(remotePoint: cursor, margins: followMargins) {
            out.append(.viewportChanged(viewport))
        }
        let px = pixel(cursor)
        if let last = lastSent, last.x == px.x, last.y == px.y, last.buttons == buttons {
            return out
        }
        out.insert(sendPointerForced(), at: 0)
        return out
    }

    /// Emits the whole wheel clicks of `scrollRemainder`, at most `maxScrollStepsPerUpdate` per axis,
    /// and keeps the rest (whole and fractional) for later.
    private mutating func takeScrollSteps() -> [PointerAction] {
        let cap = CGFloat(max(0, configuration.maxScrollStepsPerUpdate))
        let sx = max(-cap, min(cap, scrollRemainder.dx.rounded(.towardZero)))
        let sy = max(-cap, min(cap, scrollRemainder.dy.rounded(.towardZero)))
        scrollRemainder.dx -= sx
        scrollRemainder.dy -= sy
        guard sx != 0 || sy != 0 else { return [] }
        let p = cursorPixel
        return [.sendScroll(x: p.x, y: p.y, deltaX: Int(sx), deltaY: Int(sy), buttons: buttons)]
    }

    /// Clicks owed are bounded to `maxScrollBacklogUpdates` updates' worth, a guard against absurd
    /// input; a real gesture never gets near it.
    private func boundedScrollBacklog(_ v: CGFloat) -> CGFloat {
        let limit = CGFloat(max(0, configuration.maxScrollStepsPerUpdate)) * CGFloat(Self.maxScrollBacklogUpdates)
        return max(-limit, min(limit, v))
    }

    private static let maxScrollBacklogUpdates = 200

    private mutating func sendPointerForced() -> PointerAction {
        let px = pixel(cursor)
        lastSent = (px.x, px.y, buttons)
        return .sendPointer(x: px.x, y: px.y, buttons: buttons)
    }

    /// Press/release pairs at the cursor. Starts with a move if the cursor position was never sent.
    private mutating func clickSequence(_ button: PointerButtons, count: Int) -> [PointerAction] {
        var out: [PointerAction] = []
        let px = pixel(cursor)
        if lastSent == nil || lastSent!.x != px.x || lastSent!.y != px.y {
            out.append(sendPointerForced())
        }
        for _ in 0..<count {
            buttons = button
            out.append(sendPointerForced())
            buttons = []
            out.append(sendPointerForced())
        }
        return out
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        // RFB coordinates are u16; also keeps the Int conversion in `pixel` safe.
        let maxX = min(65535, max(0, viewport.remoteSize.width - 1))
        let maxY = min(65535, max(0, viewport.remoteSize.height - 1))
        let x = p.x.isFinite ? min(max(p.x, 0), maxX) : 0
        let y = p.y.isFinite ? min(max(p.y, 0), maxY) : 0
        return CGPoint(x: x, y: y)
    }

    private func pixel(_ p: CGPoint) -> (x: Int, y: Int) {
        // `clamped` guarantees finite values within [0, remote-1].
        (Int(p.x.rounded(.down)), Int(p.y.rounded(.down)))
    }

    private func finite(_ p: CGPoint) -> Bool { p.x.isFinite && p.y.isFinite }

    private func clampedToView(_ p: CGPoint) -> CGPoint {
        let size = viewport.viewSize
        return CGPoint(x: min(max(p.x, 0), size.width), y: min(max(p.y, 0), size.height))
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }
}
