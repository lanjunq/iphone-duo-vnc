import UIKit
import os
import DuoVNCKit
import DuoVNCSession
import RFBCore

/// The session screen's pointer input: the gesture recognizers on the root view, where each gesture
/// goes (`GestureRouter`, fixed when it begins), the `PointerEngine`, and what follows from its
/// actions on screen (viewport, cursor, screen border, loupe, zoom badge, haptics). Network actions go
/// to the `SessionController`, which also owns the lock. `SessionViewController` builds the views,
/// hands over the layout and the remote screen's size, and shows what it is told through the callbacks.
@MainActor
final class PointerInputController: NSObject, UIGestureRecognizerDelegate {
    /// The views this controller drives; the view controller builds and lays out the tree.
    struct Views {
        let root: UIView
        let desktop: UIView
        let framebuffer: FramebufferMetalView
        let cursor: CursorOverlayView
        let screenBorder: UIView
        let loupe: LoupeView
        let zoomBadge: ZoomBadgeView
    }

    /// Whether a touch on this view must not reach the pointer (a loading screen or a HUD over it).
    var isTouchBlocked: ((UIView?) -> Bool)?
    /// ⊖ / ⊕ availability, after every viewport change: (canZoomIn, canZoomOut).
    var onZoomLimits: ((Bool, Bool) -> Void)?
    /// A one-finger tap on the trackpad (not a slide).
    var onTrackpadTap: (() -> Void)?
    /// What the zoom badge keeps clear of (the stats panel), in container coordinates.
    var overlayKeepOut: (() -> CGRect?)?

    private let session: SessionController
    private let views: Views
    private var engine: PointerEngine
    /// Current layout, from `setLayout`.
    private var layout: SessionLayout?
    /// The route of the gestures in progress, fixed when each began.
    private var oneFingerRoute: GestureRoute = .ignore
    private var scrollRoute: GestureRoute = .ignore
    private var multiFingerRoute: GestureRoute = .ignore
    private var lastViewPanLocation: CGPoint = .zero
    /// The region the current pinch began in (whether its end may bring the cursor back).
    private var pinchRegion: TouchRegion = .none
    private weak var oneFinger: OneFingerTouchRecognizer?
    private weak var multiFinger: MultiFingerTouchRecognizer?
    private weak var framebuffer: Framebuffer?
    private var isStopped: Bool = false
    private let impact: UIImpactFeedbackGenerator = UIImpactFeedbackGenerator(style: .medium)

    static let screenBorderWidth: CGFloat = 1
    private static let loupeSize: CGFloat = 150

    init(session: SessionController, views: Views, naturalScrolling: Bool) {
        self.session = session
        self.views = views
        var configuration: PointerEngineConfiguration = PointerEngineConfiguration()
        configuration.naturalScrolling = naturalScrolling
        let initial: Viewport = Viewport(remoteSize: CGSize(width: 1920, height: 1080), viewSize: CGSize(width: 1, height: 1))
        self.engine = PointerEngine(viewport: initial, configuration: configuration)
        super.init()
    }

    // MARK: - Inputs from the view controller

    /// The remote screen's size (the engine's viewport is the one record of it).
    var remoteSize: CGSize { engine.viewport.remoteSize }

    /// The current zoom relative to fit.
    var zoomRelativeToFit: CGFloat { engine.viewport.zoomRelativeToFit }

    /// Sets the remote screen's size; returns whether it changed (the layout depends on its aspect).
    func setRemoteSize(_ size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0, engine.viewport.remoteSize != size else { return false }
        apply(engine.setRemoteSize(size))
        return true
    }

    /// A new layout: the desktop view covers `layout.displayRect`.
    func setLayout(_ layout: SessionLayout) {
        self.layout = layout
        let display: CGRect = layout.displayRect
        apply(engine.setViewSize(display.size, fitArea: layout.fitArea.offsetBy(dx: -display.minX, dy: -display.minY),
                                 edgeMargin: SessionLayout.desktopBorderInset))
    }

    func framebufferUpdated(_ framebuffer: Framebuffer) {
        self.framebuffer = framebuffer
        if loupeVisible {
            updateLoupe()
        }
    }

    func cursorChanged(_ cursor: RFBCursor) {
        views.cursor.setRemoteCursor(cursor)
        syncViewport()
    }

    func prepareFeedback() {
        impact.prepare()
    }

    /// Ends whatever gesture is under way (a drop, the background, closing). Releasing held buttons
    /// on the Mac is the session's job; this only resets the engine and the screen.
    func cancel() {
        apply(engine.cancel())
    }

    /// Locking: ends the gesture under way; trackpad gestures already under way stop here.
    func inputWillLock() {
        apply(engine.cancel())
        if oneFingerRoute == .trackpad { oneFingerRoute = .ignore }
        if scrollRoute == .trackpad { scrollRoute = .ignore }
        if multiFingerRoute == .trackpad { multiFingerRoute = .ignore }
    }

    /// The session screen closed: cancels the gesture under way and stops the test drivers.
    func stop() {
        isStopped = true
        apply(engine.cancel())
    }

    /// The toolbar's pointer actions.
    func click() { apply(engine.click()) }
    func doubleClick() { apply(engine.doubleClick()) }
    func rightClick() { apply(engine.rightClick()) }

    func zoomStep(in zoomIn: Bool) {
        apply(engine.zoomStep(in: zoomIn))
        showZoomBadge()
    }

    // MARK: - Recognizers

    func installGestures() {
        // One finger: the raw touch stream goes to the engine, which tells taps, drags and moves apart.
        let oneFinger: OneFingerTouchRecognizer = OneFingerTouchRecognizer(target: self, action: #selector(handleOneFinger(_:)))
        oneFinger.cancelsTouchesInView = false
        self.oneFinger = oneFinger

        let twoFingerTap: UITapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2

        let scroll: UIPanGestureRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2

        let pinch: UIPinchGestureRecognizer = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))

        // Three or more fingers: the raw stream goes to the engine, which recognizes swipes. A touch
        // sequence that had three fingers is never a two-finger tap (the tap waits for this to fail,
        // which it does as the last finger of a sequence that stayed below three lifts).
        let multiFinger: MultiFingerTouchRecognizer = MultiFingerTouchRecognizer(target: self, action: #selector(handleMultiFinger(_:)))
        multiFinger.cancelsTouchesInView = false
        self.multiFinger = multiFinger
        twoFingerTap.require(toFail: multiFinger)

        // On the root view, so that touches on the touchpad outside the desktop reach them too; locations
        // are still taken in the desktop view (the pointer only uses their movement).
        let all: [UIGestureRecognizer] = [oneFinger, twoFingerTap, scroll, pinch, multiFinger]
        for recognizer in all {
            recognizer.delegate = self
            views.root.addGestureRecognizer(recognizer)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        acceptsPointerTouch(on: touch.view, at: touch.location(in: views.root))
    }

    /// Whether a touch that landed on `touched` at `point` (root view coordinates) drives the pointer.
    private func acceptsPointerTouch(on touched: UIView?, at point: CGPoint) -> Bool {
        // Nothing to point at behind the loading screen; leave the HUD's buttons alone.
        if isTouchBlocked?(touched) ?? false {
            return false
        }
        // Toolbar buttons (and anything else that is a control) keep their touches.
        if touched is UIControl {
            return false
        }
        // Only the desktop and the touchpad pieces drive the pointer; button lanes, folds and cameras do not.
        guard let layout else { return false }
        return layout.isPointerArea(point)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The one-finger stream begins on touch-down; it must not block the two-finger recognizers,
        // which cancel it when the second finger lands. The multi-finger stream runs alongside the
        // two-finger recognizers; the engine ignores them once it has begun.
        gestureRecognizer === oneFinger || other === oneFinger || gestureRecognizer === multiFinger || other === multiFinger
    }

    @objc private func handleOneFinger(_ recognizer: OneFingerTouchRecognizer) {
        let sample: TouchSample = TouchSample(location: recognizer.trackedLocation(in: views.desktop),
                                              timestamp: recognizer.timestamp)
        deliverOneFinger(recognizer.state, sample, rootPoint: recognizer.trackedLocation(in: views.root))
    }

    /// Decides what each gesture does from where it began and the session's lock.
    private var router: GestureRouter {
        GestureRouter(inputLocked: session.isInputLocked)
    }

    /// What `gesture` starting at `rootPoint` (root view coordinates) does.
    private func route(_ gesture: SessionGesture, at rootPoint: CGPoint) -> GestureRoute {
        guard let layout else { return .ignore }
        return router.route(gesture, in: layout.region(at: rootPoint))
    }

    /// The one-finger touch stream: into the engine on the trackpad, as a view pan in the laptop
    /// posture's upper half, nowhere while locked.
    private func deliverOneFinger(_ state: UIGestureRecognizer.State, _ sample: TouchSample, rootPoint: CGPoint) {
        if state == .began {
            oneFingerRoute = route(.oneFinger, at: rootPoint)
        }
        switch oneFingerRoute {
        case .trackpad:
            deliverTrackpadOneFinger(state, sample)
        case .panView:
            switch state {
            case .began:
                apply(engine.cancel())
                lastViewPanLocation = sample.location
            case .changed, .ended:
                let delta: CGVector = CGVector(dx: sample.location.x - lastViewPanLocation.x,
                                               dy: sample.location.y - lastViewPanLocation.y)
                lastViewPanLocation = sample.location
                apply(engine.panViewport(by: delta))
            default:
                break
            }
        case .ignore, .zoomView:
            break
        }
        if state == .ended || state == .cancelled || state == .failed {
            oneFingerRoute = .ignore
        }
    }

    /// The one-finger touch stream into the engine (trackpad).
    private func deliverTrackpadOneFinger(_ state: UIGestureRecognizer.State, _ sample: TouchSample) {
        switch state {
        case .began:
            apply(engine.oneFingerBegan(sample))
        case .changed:
            apply(engine.oneFingerMoved(sample))
        case .ended:
            apply(engine.oneFingerEnded(sample))
            if engine.lastTouchWasTap { onTrackpadTap?() }
        case .cancelled, .failed:
            apply(engine.oneFingerCancelled())
        default:
            break
        }
    }

    @objc private func handleMultiFinger(_ recognizer: MultiFingerTouchRecognizer) {
        let sample: TouchSample = TouchSample(location: recognizer.centroid(in: views.desktop), timestamp: recognizer.timestamp)
        deliverMultiFinger(recognizer.state, sample, fingers: recognizer.fingerCount,
                           rootPoint: recognizer.centroid(in: views.root))
    }

    /// The multi-finger stream: into the engine on the trackpad (unlocked), nowhere else; where the
    /// fingers' centroid was when the third one landed decides.
    private func deliverMultiFinger(_ state: UIGestureRecognizer.State, _ sample: TouchSample, fingers: Int, rootPoint: CGPoint) {
        if state == .began {
            multiFingerRoute = route(.multiFinger, at: rootPoint)
        }
        if multiFingerRoute == .trackpad {
            switch state {
            case .began:
                apply(engine.multiFingerBegan(sample, fingers: fingers))
            case .changed:
                apply(engine.multiFingerMoved(sample, fingers: fingers))
            case .ended, .cancelled, .failed:
                apply(engine.multiFingerEnded())
            default:
                break
            }
        }
        if state == .ended || state == .cancelled || state == .failed {
            multiFingerRoute = .ignore
        }
    }

    @objc private func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        guard route(.twoFingerTap, at: recognizer.location(in: views.root)) == .trackpad else { return }
        apply(engine.twoFingerTap())
    }

    @objc private func handleScroll(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began {
            scrollRoute = route(.twoFingerPan, at: recognizer.location(in: views.root))
        }
        switch recognizer.state {
        case .began:
            switch scrollRoute {
            case .trackpad: apply(engine.scrollBegan())
            case .panView: apply(engine.cancel())
            case .ignore, .zoomView: break
            }
            recognizer.setTranslation(CGPoint.zero, in: views.desktop)
        case .changed:
            let t: CGPoint = recognizer.translation(in: views.desktop)
            recognizer.setTranslation(CGPoint.zero, in: views.desktop)
            switch scrollRoute {
            case .trackpad: apply(engine.scrollChanged(by: CGVector(dx: t.x, dy: t.y)))
            case .panView: apply(engine.panViewport(by: CGVector(dx: t.x, dy: t.y)))
            case .ignore, .zoomView: break
            }
        case .ended, .cancelled, .failed:
            if scrollRoute == .trackpad { apply(engine.scrollEnded()) }
            scrollRoute = .ignore
        default:
            break
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        // A pinch on the touchpad outside the desktop zooms around the nearest point of the desktop
        // (the engine clamps the centroid).
        let location: CGPoint = recognizer.location(in: views.desktop)
        switch recognizer.state {
        case .began:
            pinchRegion = layout?.region(at: recognizer.location(in: views.root)) ?? .none
            apply(engine.pinchBegan(centroid: location))
        case .changed:
            guard recognizer.numberOfTouches >= 2 else { return }
            let before: CGFloat = engine.viewport.zoomRelativeToFit
            apply(engine.pinchChanged(scale: recognizer.scale, centroid: location))
            if engine.viewport.zoomRelativeToFit != before { showZoomBadge() }
        case .ended, .cancelled, .failed:
            apply(engine.pinchEnded(recallCursor: router.recallsCursorAfterPinch(startedIn: pinchRegion)))
            pinchRegion = .none
        default:
            break
        }
    }

    // MARK: - Engine actions

    /// Sends the network part of the actions and applies the rest to the screen.
    private func apply(_ actions: [PointerAction]) {
        signpostTouch(actions)
        session.apply(actions)
        for action in actions {
            if case .feedback(let kind) = action {
                giveFeedback(kind)
            }
        }
        syncViewport()
    }

    /// Input / `touch`: the engine turned a touch (or a toolbar button) into network actions.
    private func signpostTouch(_ actions: [PointerAction]) {
        var pointer: Bool = false
        var press: Bool = false
        var scroll: Bool = false
        var keys: Bool = false
        for action in actions {
            switch action {
            case .sendPointer(_, _, let buttons):
                pointer = true
                if !buttons.isEmpty { press = true }
            case .sendScroll:
                scroll = true
            case .sendKeys:
                keys = true
            case .viewportChanged, .loupe, .feedback:
                break
            }
        }
        let signposter: OSSignposter = PerfSignposts.input
        if press {
            signposter.emitEvent(PerfSignposts.touch, "press")
        } else if pointer {
            signposter.emitEvent(PerfSignposts.touch, "move")
        } else if scroll {
            signposter.emitEvent(PerfSignposts.touch, "scroll")
        } else if keys {
            signposter.emitEvent(PerfSignposts.touch, "swipe")
        }
    }

    private func syncViewport() {
        let viewport: Viewport = engine.viewport
        views.framebuffer.setViewport(viewport)
        views.screenBorder.frame = viewport.borderFrame(lineWidth: PointerInputController.screenBorderWidth)
        views.cursor.place(at: engine.cursorViewPoint, viewportScale: viewport.scale)
        onZoomLimits?(engine.canZoomIn, engine.canZoomOut)
        views.loupe.isHidden = !loupeVisible
        if loupeVisible {
            updateLoupe()
        }
    }

    /// The engine wants the loupe and this screen and zoom show it (`LoupeGeometry.isShown`).
    private var loupeVisible: Bool {
        engine.wantsLoupe && LoupeGeometry.isShown(screenSize: views.root.bounds.size, viewportScale: engine.viewport.scale)
    }

    /// The zoom level, briefly, at the top of the desktop as shown (below a camera).
    private func showZoomBadge() {
        let bounds: CGRect = views.desktop.bounds
        let layout: SessionLayout? = self.layout
        let content: CGRect = engine.viewport.contentFrame
        let keepOut: CGRect? = overlayKeepOut?()
        views.zoomBadge.show(engine.viewport.zoomRelativeToFit, place: { (size: CGSize) -> CGRect in
            guard let layout = layout else {
                return CGRect(x: bounds.midX - size.width / 2, y: 12, width: size.width, height: size.height)
            }
            let origin: CGPoint = layout.displayRect.origin
            return layout.topOverlayFrame(size: size, content: content.offsetBy(dx: origin.x, dy: origin.y), keepOut: keepOut)
                .offsetBy(dx: -origin.x, dy: -origin.y)
        })
    }

    private func updateLoupe() {
        let viewport: Viewport = engine.viewport
        let frame: CGRect = LoupeGeometry.frame(cursorView: engine.cursorViewPoint, bounds: views.desktop.bounds,
                                                size: PointerInputController.loupeSize)
        views.loupe.frame = frame
        let side: CGFloat = LoupeGeometry.sourceSide(loupeSize: frame.width, viewportScale: viewport.scale)
        let pixel: (x: Int, y: Int) = engine.cursorPixel
        let source: CGRect = LoupeGeometry.sourceRect(cursorPixel: pixel, remoteSize: viewport.remoteSize, side: side)
        views.loupe.update(framebuffer: framebuffer, source: source, cursorPixel: pixel)
    }

    private func giveFeedback(_ kind: PointerFeedback) {
        switch kind {
        case .click, .doubleClick, .rightClick, .swipe:
            impact.impactOccurred()
        case .dragBegan, .dragEnded:
            impact.impactOccurred(intensity: 0.6)
        }
    }

    // MARK: - Test drivers

    #if DEBUG || TESTHOOKS
    private var perfTapsStarted: Bool = false

    /// Development aid for `scripts/perf.sh` (`DebugLaunch.perfTaps`): once input is being delivered,
    /// waits, then taps at the cursor the given number of times, through the same path as a real tap
    /// (`PointerEngine` → `SessionController` → `InputPacer`). Works with any server; once per screen.
    func startPerfTapsIfRequested() {
        guard let taps = DebugLaunch.perfTaps, !perfTapsStarted else { return }
        perfTapsStarted = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, taps.delay) * 1_000_000_000))
            for _ in 0..<taps.count {
                guard let self = self, !self.isStopped else { return }
                let t: TimeInterval = ProcessInfo.processInfo.systemUptime
                let p: CGPoint = CGPoint(x: 20, y: 20)
                self.apply(self.engine.oneFingerBegan(TouchSample(location: p, timestamp: t)))
                self.apply(self.engine.oneFingerEnded(TouchSample(location: p, timestamp: t + 0.05)))
                try? await Task.sleep(nanoseconds: UInt64(max(0.4, taps.interval) * 1_000_000_000))
            }
        }
    }

    /// Development aid (demo mode + `-DuoVNCSelfTest`): drives the real input path without touches —
    /// moves the cursor onto the demo desktop's dock with a slow trackpad stroke, taps to click there,
    /// latches ⇧ for one key (through `perform`, as the toolbar does), and types text, so a screenshot
    /// shows hits and typed characters.
    func runDemoSelfTest(perform: @escaping (ControlAction) -> Void) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self = self else { return }
            let viewport: Viewport = self.engine.viewport
            // Center of the dock, which DemoDesktopScene draws at the bottom middle of the screen.
            let remote: CGPoint = CGPoint(x: viewport.remoteSize.width / 2, y: viewport.remoteSize.height - 60)
            // A slow stroke (gain = `slowGain`) onto the dock, then a tap.
            let perPixel: CGFloat = viewport.scale / self.engine.configuration.gain(forSpeed: 0)
            let stroke: CGVector = CGVector(dx: (remote.x - self.engine.cursor.x) * perPixel,
                                            dy: (remote.y - self.engine.cursor.y) * perPixel)
            self.slowStroke(stroke, from: CGPoint(x: 20, y: 20), lift: true)
            let t: TimeInterval = ProcessInfo.processInfo.systemUptime
            let p: CGPoint = CGPoint(x: 20, y: 20)
            self.apply(self.engine.oneFingerBegan(TouchSample(location: p, timestamp: t)))
            self.apply(self.engine.oneFingerEnded(TouchSample(location: p, timestamp: t + 0.08)))
            try? await Task.sleep(nanoseconds: 300_000_000)
            perform(ControlAction.modifier(.shift))
            self.session.typeText("duo VNC 1+1=2")
            self.session.press(SpecialKey.returnKey)
            _ = self.session.typeEntry("p@ss", thenReturn: false)
            try? await Task.sleep(nanoseconds: 300_000_000)
            // Leave the loupe on screen for the screenshot.
            self.slowStroke(CGVector(dx: 40, dy: 20), from: CGPoint(x: 20, y: 20), lift: false)
        }
    }

    /// Feeds a slow one-finger stroke (1 pt per 20 ms, i.e. 50 pt/s) through the engine.
    private func slowStroke(_ stroke: CGVector, from start: CGPoint, lift: Bool) {
        // Timestamps in the past, so the stroke never counts as the second touch of a tap-and-a-half.
        let t0: TimeInterval = ProcessInfo.processInfo.systemUptime - 100
        let length: CGFloat = (stroke.dx * stroke.dx + stroke.dy * stroke.dy).squareRoot()
        let steps: Int = max(1, Int(length.rounded(.up)))
        apply(engine.oneFingerBegan(TouchSample(location: start, timestamp: t0)))
        var last: TouchSample = TouchSample(location: start, timestamp: t0)
        for i in 1...steps {
            let f: CGFloat = CGFloat(i) / CGFloat(steps)
            last = TouchSample(location: CGPoint(x: start.x + stroke.dx * f, y: start.y + stroke.dy * f),
                               timestamp: t0 + 0.02 * TimeInterval(i))
            apply(engine.oneFingerMoved(last))
        }
        if lift {
            apply(engine.oneFingerEnded(last))
        }
    }
    #endif
}

#if DEBUG
/// Gesture-script playback (see GestureScriptPlayer.swift): the same entry points the recognizers use.
extension PointerInputController: GestureScriptPointer {
    func scriptProbe(_ name: String) -> String {
        switch name {
        case "cursor-visible":
            return String(views.desktop.bounds.contains(engine.cursorViewPoint))
        case "zoom":
            return ZoomSteps.label(engine.viewport.zoomRelativeToFit)
        default:
            return "unknown"
        }
    }

    func scriptAcceptsPointerTouch(at point: CGPoint) -> Bool {
        acceptsPointerTouch(on: views.root.hitTest(point, with: nil), at: point)
    }

    func scriptOneFinger(_ state: UIGestureRecognizer.State, at point: CGPoint, timestamp: TimeInterval) {
        deliverOneFinger(state, TouchSample(location: views.root.convert(point, to: views.desktop), timestamp: timestamp),
                         rootPoint: point)
    }

    func scriptMultiFinger(_ state: UIGestureRecognizer.State, at point: CGPoint, fingers: Int, timestamp: TimeInterval) {
        deliverMultiFinger(state, TouchSample(location: views.root.convert(point, to: views.desktop), timestamp: timestamp),
                           fingers: fingers, rootPoint: point)
    }

    func scriptTwoFingerTap(_ recognizer: UITapGestureRecognizer) { handleTwoFingerTap(recognizer) }
    func scriptScroll(_ recognizer: UIPanGestureRecognizer) { handleScroll(recognizer) }
    func scriptPinch(_ recognizer: UIPinchGestureRecognizer) { handlePinch(recognizer) }
}
#endif
