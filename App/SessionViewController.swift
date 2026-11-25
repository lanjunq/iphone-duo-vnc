import UIKit
import os
import DuoVNCKit
import DuoVNCSession
import RFBCore

/// Root view of the session screen. Reads the reserved regions (fold, cameras) in
/// `updateConstraints()`, which UIKit re-runs when those regions change (see DuoHardware.swift).
final class SessionRootView: UIView {
    var onRegionsChanged: (() -> Void)?
    private(set) var regions: ReservedLayoutRegions = ReservedLayoutRegions()

    override class var requiresConstraintBasedLayout: Bool { true }

    override func updateConstraints() {
        readRegions()
        super.updateConstraints()
    }

    /// Also after every layout pass: the system may report the occlusions only after the first
    /// constraint pass of a launch.
    override func layoutSubviews() {
        super.layoutSubviews()
        readRegions()
    }

    private func readRegions() {
        let current: ReservedLayoutRegions = DuoHardware.reservedRegions(in: self)
        if current != regions {
            regions = current
            onRegionsChanged?()
        }
    }
}

/// The full-screen remote desktop: Metal framebuffer + local cursor + loupe, gestures → `PointerEngine`
/// → `SessionController`, and the toolbar. All layout decisions come from DuoVNCKit
/// (`LayoutEngine`, `ToolbarLayout`, `LoupeGeometry`); this class only wires UIKit to them.
final class SessionViewController: UIViewController, SessionControllerDelegate, UIGestureRecognizerDelegate {
    var onClose: (() -> Void)?
    var onConnected: (() -> Void)?
    var onPinHost: ((SavedHost) -> Void)?

    private let session: SessionController
    private let sessionTitle: String
    private let settings: SessionSettings
    private var engine: PointerEngine

    private let rootView: SessionRootView = SessionRootView(frame: .zero)
    private let desktopView: UIView = UIView(frame: .zero)
    private let framebufferView: FramebufferMetalView = FramebufferMetalView(frame: .zero)
    private let cursorView: CursorOverlayView = CursorOverlayView(frame: .zero)
    private let loupeView: LoupeView = LoupeView(frame: .zero)
    /// The toolbar's keys (`ToolbarItem`), the open category's row, and the key strip above the soft
    /// keyboard; what they show is `controls`.
    private let toolbar: GlassKeyContainer = GlassKeyContainer()
    private let categoryRow: GlassKeyContainer = GlassKeyContainer()
    private let keyStrip: KeyStripView = KeyStripView(frame: .zero)
    private var controls: ToolbarState = ToolbarState()
    private let zoomBadge: ZoomBadgeView = ZoomBadgeView()
    /// The region the current pinch began in (whether its end may bring the cursor back).
    private var pinchRegion: TouchRegion = .none
    private let hud: ConnectionHUDView = ConnectionHUDView(card: true)
    /// The loading screen until the first picture is drawn (see `SessionOverlay`).
    private let cover: ConnectionCoverView
    private let preparingHint: PreparingHintView = PreparingHintView(frame: .zero)
    private lazy var coverFader: OverlayFader = OverlayFader(view: cover)
    private lazy var hudFader: OverlayFader = OverlayFader(view: hud)
    private lazy var hintFader: OverlayFader = OverlayFader(view: preparingHint)
    private var overlay: SessionOverlay?
    /// A frame is drawn on screen (it stays there across reconnects).
    private var pictureOnScreen: Bool = false
    /// The current connection's first frame is drawn.
    private var pictureCurrent: Bool = false
    private var pictureRequested: Bool = false
    /// Counts connection attempts, so a late "picture drawn" callback of an old one is ignored.
    private var connectionSerial: Int = 0
    private let keyInput: KeyInputView = KeyInputView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private let toastLabel: UILabel = UILabel(frame: .zero)
    /// Thin line around the remote screen's edge, following zoom and pan.
    private let screenBorderView: UIView = UIView(frame: .zero)
    /// Small lock mark shown while input is locked (view-only mode).
    private let lockBadge: UIImageView = UIImageView(image: UIImage(systemName: "lock.fill"))
    /// Decides what each gesture does from where it began and the lock (`GestureRouter`).
    private var router: GestureRouter = GestureRouter()
    /// The route of the gestures in progress, fixed when each began.
    private var oneFingerRoute: GestureRoute = .ignore
    private var scrollRoute: GestureRoute = .ignore
    private var lastViewPanLocation: CGPoint = .zero
    private let networkMonitor: NetworkMonitor = NetworkMonitor()
    private var hingeInteraction: AnyObject?
    /// Current layout (desktop, buttons, touchpad pieces), from `SessionLayout`.
    private var currentLayout: SessionLayout?
    /// Backgrounds of the touchpad pieces outside the desktop (decoration only; touches are handled by
    /// the recognizers on the root view).
    private var touchpadViews: [UIView] = []

    private var keyboardHeight: CGFloat = 0
    private var remoteSize: CGSize = CGSize(width: 1920, height: 1080)
    private weak var currentFramebuffer: Framebuffer?
    private var loupeShown: Bool = false
    private weak var oneFinger: OneFingerTouchRecognizer?
    private var pressedHardwareKeys: [Int: [UInt32]] = [:]
    private var pendingHostKeyDecision: CheckedContinuation<Bool, Never>?
    /// The trust alert that `pendingHostKeyDecision` belongs to (nil once answered or superseded).
    private var hostKeyAlert: UIAlertController?
    private var isShutDown: Bool = false
    private var hasConnectedOnce: Bool = false
    private var toastGeneration: Int = 0
    #if DEBUG || TESTHOOKS
    private var perfTapsStarted: Bool = false
    #endif

    private let impact: UIImpactFeedbackGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let notificationFeedback: UINotificationFeedbackGenerator = UINotificationFeedbackGenerator()

    private static let loupeSize: CGFloat = 150
    private static let screenBorderWidth: CGFloat = 1
    private static let lockBadgeSide: CGFloat = 28

    init(endpoint: SessionEndpoint, title: String, settings: SessionSettings) {
        self.session = SessionController(endpoint: endpoint)
        self.sessionTitle = title
        self.settings = settings
        self.cover = ConnectionCoverView(hostName: title)
        var configuration: PointerEngineConfiguration = PointerEngineConfiguration()
        configuration.naturalScrolling = settings.naturalScrolling
        let initial: Viewport = Viewport(remoteSize: CGSize(width: 1920, height: 1080), viewSize: CGSize(width: 1, height: 1))
        self.engine = PointerEngine(viewport: initial, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        session.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - View lifecycle

    override func loadView() {
        view = rootView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        rootView.backgroundColor = .black
        rootView.onRegionsChanged = { [weak self] in
            self?.view.setNeedsLayout()
        }

        desktopView.backgroundColor = .black
        desktopView.clipsToBounds = true
        desktopView.isMultipleTouchEnabled = true
        // Two-finger gestures also work on the touchpad outside the desktop (root view and toolbar background).
        rootView.isMultipleTouchEnabled = true
        toolbar.isMultipleTouchEnabled = true
        desktopView.addSubview(framebufferView)
        screenBorderView.isUserInteractionEnabled = false
        screenBorderView.backgroundColor = .clear
        screenBorderView.layer.borderWidth = SessionViewController.screenBorderWidth
        screenBorderView.layer.borderColor = UIColor(white: 1, alpha: 0.35).cgColor
        screenBorderView.layer.cornerRadius = 2
        desktopView.addSubview(screenBorderView)
        desktopView.addSubview(cursorView)
        loupeView.isHidden = true
        desktopView.addSubview(loupeView)
        rootView.addSubview(desktopView)
        rootView.addSubview(toolbar)
        categoryRow.isHidden = true
        rootView.addSubview(categoryRow)
        rootView.addSubview(keyInput)
        lockBadge.contentMode = .center
        lockBadge.tintColor = UIColor(white: 0.9, alpha: 1)
        lockBadge.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        lockBadge.backgroundColor = UIColor(white: 0.2, alpha: 0.75)
        lockBadge.layer.cornerRadius = SessionViewController.lockBadgeSide / 2
        lockBadge.clipsToBounds = true
        lockBadge.isUserInteractionEnabled = false
        lockBadge.isHidden = true
        lockBadge.accessibilityLabel = "已锁定，只看不操作"
        rootView.addSubview(lockBadge)

        hud.translatesAutoresizingMaskIntoConstraints = false
        hud.isHidden = true
        hud.alpha = 0
        desktopView.addSubview(hud)
        NSLayoutConstraint.activate([
            hud.centerXAnchor.constraint(equalTo: desktopView.centerXAnchor),
            hud.centerYAnchor.constraint(equalTo: desktopView.centerYAnchor),
            hud.widthAnchor.constraint(lessThanOrEqualTo: desktopView.widthAnchor, constant: -32),
            hud.heightAnchor.constraint(lessThanOrEqualTo: desktopView.heightAnchor, constant: -16),
        ])
        hud.onRetry = { [weak self] in
            self?.session.retryNow()
        }
        hud.onClose = { [weak self] in
            self?.closeTapped()
        }
        preparingHint.isHidden = true
        preparingHint.alpha = 0
        desktopView.addSubview(preparingHint)

        toastLabel.textColor = .white
        toastLabel.backgroundColor = UIColor(white: 0.1, alpha: 0.85)
        toastLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 0
        toastLabel.layer.cornerRadius = 10
        toastLabel.layer.masksToBounds = true
        toastLabel.alpha = 0
        toastLabel.isUserInteractionEnabled = false
        desktopView.addSubview(toastLabel)
        desktopView.addSubview(zoomBadge)

        let perform: (ControlAction) -> Void = { [weak self] (action: ControlAction) in
            self?.perform(action)
        }
        toolbar.onAction = perform
        toolbar.setActions(ToolbarItem.allCases.flatMap(\.actions))
        categoryRow.onAction = perform
        keyStrip.onAction = perform
        keyInput.accessoryView = keyStrip
        refreshControls()

        // Last subview: covers the desktop, the toolbar and the touchpad until a picture is drawn.
        rootView.addSubview(cover)
        cover.status.onRetry = { [weak self] in
            self?.session.retryNow()
        }
        cover.status.onClose = { [weak self] in
            self?.closeTapped()
        }
        coverFader.set(true, delay: 0)
        refreshOverlay()

        keyInput.onText = { [weak self] (text: String) in
            self?.session.typeText(text)
        }
        keyInput.onBackspace = { [weak self] in
            self?.session.press(SpecialKey.backspace)
        }
        keyInput.onHardwareKey = { [weak self] (keysym: UInt32, down: Bool) in
            self?.session.sendKeyEvents([KeyEvent(keysym: keysym, down: down)])
        }

        installGestures()

        let center: NotificationCenter = NotificationCenter.default
        center.addObserver(self, selector: #selector(appDidEnterBackground(_:)),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillEnterForeground(_:)),
                           name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)),
                           name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide(_:)),
                           name: UIResponder.keyboardWillHideNotification, object: nil)

        networkMonitor.onPathUsable = { [weak self] in
            self?.session.networkBecameAvailable()
        }
        networkMonitor.start()

        hingeInteraction = DuoHardware.observeHinge(on: rootView, onChange: { [weak self] in
            self?.rootView.setNeedsUpdateConstraints()
            self?.view.setNeedsLayout()
        })
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !keyInput.isFirstResponder {
            _ = becomeFirstResponder()
        }
        impact.prepare()
        session.start()
        #if DEBUG || TESTHOOKS
        DebugOrientation.apply(to: view.window?.windowScene)
        #endif
        #if DEBUG
        GestureScriptPlayer.startIfRequested(host: self)
        #endif
    }

    override var canBecomeFirstResponder: Bool { true }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        rootView.setNeedsUpdateConstraints()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutSession()
    }

    /// Ends the session (disconnect button, HUD 返回, or SwiftUI dismantling the screen). Idempotent.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        releaseHardwareKeys()
        apply(engine.cancel())
        session.close()
        networkMonitor.stop()
        resolveHostKeyDecision(false)
        if keyInput.isFirstResponder {
            keyInput.resignFirstResponder()
        }
        NotificationCenter.default.removeObserver(self)
    }

    private func closeTapped() {
        shutdown()
        onClose?()
    }

    // MARK: - Layout

    private func layoutSession() {
        let insets: UIEdgeInsets = view.safeAreaInsets
        let regions: ReservedLayoutRegions = rootView.regions
        let aspect: CGFloat = remoteSize.height > 0 ? remoteSize.width / remoteSize.height : 16.0 / 9.0
        let input: LayoutEngine.Input = LayoutEngine.Input(
            bounds: view.bounds,
            safeAreaInsets: LayoutInsets(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right),
            obstructedRects: regions.occlusions,
            remoteAspectRatio: aspect,
            keyboardHeight: keyboardHeight)
        // With the soft keyboard up the toolbar steps aside; the key strip above the keyboard takes over.
        let keyboardUp: Bool = keyInput.isFirstResponder
        let layout: SessionLayout = SessionLayout.make(input, divisions: regions.activeDivisions,
                                                       items: keyboardUp ? [] : ToolbarItem.layoutItems)
        currentLayout = layout
        let output: LayoutEngine.Output = layout.screen

        // The desktop view covers the whole display area; the fitted screen is centered in the fit area.
        let display: CGRect = layout.displayRect
        desktopView.frame = display
        framebufferView.frame = desktopView.bounds
        cursorView.frame = desktopView.bounds
        toolbar.frame = output.toolbarFrame
        toolbar.isHidden = keyboardUp
        for key in ToolbarItem.keyFrames(layout.buttons, axis: output.axis) {
            toolbar.key(for: key.action)?.frame = key.frame
        }
        layoutCategoryRow()
        layoutTouchpadViews(layout.touchpadRects)
        cover.frame = view.bounds
        cover.contentFrame = layout.fitRect
        layoutPreparingHint()
        lockBadge.frame = layout.lockBadgeFrame(side: SessionViewController.lockBadgeSide)
        apply(engine.setViewSize(display.size, fitArea: layout.fitArea.offsetBy(dx: -display.minX, dy: -display.minY),
                                 edgeMargin: SessionLayout.desktopBorderInset))
        layoutToast()
        #if DEBUG || TESTHOOKS
        logLayout(insets: insets, regions: regions, output: output)
        #endif
    }

    private func layoutTouchpadViews(_ rects: [CGRect]) {
        while touchpadViews.count < rects.count {
            let surface: UIView = UIView(frame: .zero)
            surface.backgroundColor = UIColor(white: 0.11, alpha: 1)
            surface.layer.cornerRadius = 14
            surface.isUserInteractionEnabled = false
            rootView.insertSubview(surface, belowSubview: desktopView)
            touchpadViews.append(surface)
        }
        for (index, surface) in touchpadViews.enumerated() {
            if index < rects.count {
                surface.frame = rects[index]
                surface.isHidden = false
            } else {
                surface.isHidden = true
            }
        }
    }

    #if DEBUG || TESTHOOKS
    private var lastLayoutLog: String = ""

    /// Development aid (`-DuoVNCLayoutLog`): prints one line per distinct layout to stdout, for
    /// `scripts/screenshot-matrix.sh` (captured with `simctl launch --stdout`). Points, view coordinates.
    private func logLayout(insets: UIEdgeInsets, regions: ReservedLayoutRegions, output: LayoutEngine.Output) {
        func r(_ c: CGRect) -> String { "\(Int(c.minX)),\(Int(c.minY)) \(Int(c.width))x\(Int(c.height))" }
        let scale: CGFloat = view.window?.screen.scale ?? 0
        let line: String = "layout bounds=\(Int(view.bounds.width))x\(Int(view.bounds.height)) scale=\(scale)"
            + " safe=\(Int(insets.top)),\(Int(insets.left)),\(Int(insets.bottom)),\(Int(insets.right))"
            + " divisions=\(regions.divisions.map { "[" + $0.map(r).joined(separator: "; ") + "]" } ?? "nofold")"
            + " occlusions=[\(regions.occlusions.map(r).joined(separator: "; "))]"
            + " axis=\(output.axis) display=\(r(currentLayout?.displayRect ?? .zero))"
            + " fit=\(r(currentLayout?.fitRect ?? .zero)) toolbar=\(r(output.toolbarFrame))"
            + " laptop=\(currentLayout?.isLaptopPosture ?? false)"
            + " touchpad=[\((currentLayout?.touchpadRects ?? []).map(r).joined(separator: "; "))]"
            + " keysFit=\(currentLayout?.buttons.fits ?? true)"
        guard line != lastLayoutLog else { return }
        lastLayoutLog = line
        // Also to the unified log, so a run started without the launch argument (e.g. from the simulator
        // control tool) can be read back with `log show`.
        NSLog("DuoVNC %@", line)
        guard ProcessInfo.processInfo.arguments.contains("-DuoVNCLayoutLog") else { return }
        print(line)
        fflush(stdout)
    }
    #endif

    // MARK: - Pointer

    private func installGestures() {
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

        // On the root view, so that touches on the touchpad outside the desktop reach them too; locations
        // are still taken in the desktop view (the pointer only uses their movement).
        let all: [UIGestureRecognizer] = [oneFinger, twoFingerTap, scroll, pinch]
        for recognizer in all {
            recognizer.delegate = self
            rootView.addGestureRecognizer(recognizer)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        acceptsPointerTouch(on: touch.view, at: touch.location(in: rootView))
    }

    /// Whether a touch that landed on `touched` at `point` (root view coordinates) drives the pointer.
    private func acceptsPointerTouch(on touched: UIView?, at point: CGPoint) -> Bool {
        // Nothing to point at behind the loading screen.
        if overlay?.placement == .cover {
            return false
        }
        // Leave the HUD's buttons alone.
        if !hud.isHidden, let touched, touched.isDescendant(of: hud) {
            return false
        }
        // Toolbar buttons (and anything else that is a control) keep their touches.
        if touched is UIControl {
            return false
        }
        // Only the desktop and the touchpad pieces drive the pointer; button lanes, folds and cameras do not.
        guard let layout = currentLayout else { return false }
        return layout.isPointerArea(point)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The one-finger stream begins on touch-down; it must not block the two-finger recognizers,
        // which cancel it when the second finger lands.
        gestureRecognizer === oneFinger || other === oneFinger
    }

    @objc private func handleOneFinger(_ recognizer: OneFingerTouchRecognizer) {
        let sample: TouchSample = TouchSample(location: recognizer.trackedLocation(in: desktopView),
                                              timestamp: recognizer.timestamp)
        deliverOneFinger(recognizer.state, sample, rootPoint: recognizer.trackedLocation(in: rootView))
    }

    /// What `gesture` starting at `rootPoint` (root view coordinates) does.
    private func route(_ gesture: SessionGesture, at rootPoint: CGPoint) -> GestureRoute {
        guard let layout = currentLayout else { return .ignore }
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
            let actions: [PointerAction] = engine.oneFingerEnded(sample)
            apply(actions)
            // A tap elsewhere closes an open category row (slides do not, so the cursor can be moved
            // between repeated 单击).
            if actions.contains(.feedback(.click)) && controls.openCategory != nil {
                controls.closeCategory()
                refreshControls()
            }
        case .cancelled, .failed:
            apply(engine.oneFingerCancelled())
        default:
            break
        }
    }

    @objc private func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        guard route(.twoFingerTap, at: recognizer.location(in: rootView)) == .trackpad else { return }
        apply(engine.twoFingerTap())
    }

    @objc private func handleScroll(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began {
            scrollRoute = route(.twoFingerPan, at: recognizer.location(in: rootView))
        }
        switch recognizer.state {
        case .began:
            switch scrollRoute {
            case .trackpad: apply(engine.scrollBegan())
            case .panView: apply(engine.cancel())
            case .ignore, .zoomView: break
            }
            recognizer.setTranslation(CGPoint.zero, in: desktopView)
        case .changed:
            let t: CGPoint = recognizer.translation(in: desktopView)
            recognizer.setTranslation(CGPoint.zero, in: desktopView)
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
        // A pinch on the touchpad outside the desktop zooms around the nearest point of the desktop.
        let raw: CGPoint = recognizer.location(in: desktopView)
        let bounds: CGRect = desktopView.bounds
        let location: CGPoint = CGPoint(x: min(max(raw.x, bounds.minX), bounds.maxX),
                                        y: min(max(raw.y, bounds.minY), bounds.maxY))
        switch recognizer.state {
        case .began:
            pinchRegion = currentLayout?.region(at: recognizer.location(in: rootView)) ?? .none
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

    /// Sends the network part of the actions and applies the rest to the UI.
    private func apply(_ actions: [PointerAction]) {
        signpostTouch(actions)
        session.apply(actions)
        for action in actions {
            switch action {
            case .loupe(let visible):
                loupeShown = visible
            case .feedback(let kind):
                giveFeedback(kind)
            case .sendPointer, .sendScroll, .viewportChanged:
                break
            }
        }
        syncViewport()
    }

    /// Input / `touch`: the engine turned a touch (or a toolbar button) into network actions.
    private func signpostTouch(_ actions: [PointerAction]) {
        var pointer: Bool = false
        var press: Bool = false
        var scroll: Bool = false
        for action in actions {
            switch action {
            case .sendPointer(_, _, let buttons):
                pointer = true
                if !buttons.isEmpty { press = true }
            case .sendScroll:
                scroll = true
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
        }
    }

    private func syncViewport() {
        let viewport: Viewport = engine.viewport
        framebufferView.setViewport(viewport)
        screenBorderView.frame = viewport.borderFrame(lineWidth: SessionViewController.screenBorderWidth)
        cursorView.place(at: engine.cursorViewPoint, viewportScale: viewport.scale)
        if controls.canZoomIn != engine.canZoomIn || controls.canZoomOut != engine.canZoomOut {
            controls.canZoomIn = engine.canZoomIn
            controls.canZoomOut = engine.canZoomOut
            refreshControls()
        }
        loupeView.isHidden = !loupeVisible
        if loupeVisible {
            updateLoupe()
        }
    }

    /// The engine wants the loupe and this screen and zoom show it (`LoupeGeometry.isShown`).
    private var loupeVisible: Bool {
        loupeShown && LoupeGeometry.isShown(screenSize: view.bounds.size, viewportScale: engine.viewport.scale)
    }

    /// The zoom level, briefly, at the top of the fit area (below a camera).
    private func showZoomBadge() {
        let top: CGFloat = (currentLayout.map { $0.fitArea.minY - $0.displayRect.minY } ?? 0) + 12
        zoomBadge.show(engine.viewport.zoomRelativeToFit, top: CGPoint(x: desktopView.bounds.midX, y: top))
    }

    private func updateLoupe() {
        let viewport: Viewport = engine.viewport
        let frame: CGRect = LoupeGeometry.frame(cursorView: engine.cursorViewPoint, bounds: desktopView.bounds,
                                                size: SessionViewController.loupeSize)
        loupeView.frame = frame
        let side: CGFloat = LoupeGeometry.sourceSide(loupeSize: frame.width, viewportScale: viewport.scale)
        let pixel: (x: Int, y: Int) = engine.cursorPixel
        let source: CGRect = LoupeGeometry.sourceRect(cursorPixel: pixel, remoteSize: viewport.remoteSize, side: side)
        loupeView.update(framebuffer: currentFramebuffer, source: source, cursorPixel: pixel)
    }

    private func giveFeedback(_ kind: PointerFeedback) {
        switch kind {
        case .click, .doubleClick, .rightClick:
            impact.impactOccurred()
        case .dragBegan, .dragEnded:
            impact.impactOccurred(intensity: 0.6)
        }
    }

    // MARK: - Controls

    private func perform(_ action: ControlAction) {
        guard controls.isEnabled(action) else { return }
        switch action {
        case .toggleCategory(let category):
            controls.toggle(category)
        case .click:
            apply(engine.click())
        case .doubleClick:
            apply(engine.doubleClick())
        case .rightClick:
            apply(engine.rightClick())
        case .swipeUp, .swipeDown:
            if let combo = action.keyCombo { session.sendKeyEvents(combo.keyEvents) }
        case .showKeyboard:
            _ = keyInput.becomeFirstResponder()
            view.setNeedsLayout()
        case .hideKeyboard:
            hideKeyboard()
        case .password:
            presentSecureEntry()
        case .zoomOut, .zoomIn:
            apply(engine.zoomStep(in: action == .zoomIn))
            showZoomBadge()
        case .toggleLock:
            setInputLocked(!session.isInputLocked)
        case .disconnect:
            closeTapped()
        case .key(let key):
            session.press(key)
        case .modifier(let modifier):
            session.tapModifier(modifier)
        }
        controls.performed(action)
        refreshControls()
    }

    /// Shows `controls` on the toolbar, the category row and the key strip.
    private func refreshControls() {
        toolbar.apply(controls)
        keyStrip.apply(controls)
        layoutCategoryRow()
    }

    /// The open category's keys, next to the toolbar (`CategoryRowLayout`); hidden when none is open.
    private func layoutCategoryRow() {
        guard let category = controls.openCategory, let layout = currentLayout, !toolbar.isHidden else {
            categoryRow.isHidden = true
            return
        }
        let placement: CategoryRowLayout.Placement = CategoryRowLayout.layout(category, in: layout)
        categoryRow.setActions(category.actions)
        categoryRow.apply(controls)
        categoryRow.frame = placement.row
        for key in placement.keys {
            categoryRow.key(for: key.action)?.frame = key.frame
        }
        categoryRow.isHidden = false
    }

    /// View-only mode on or off. Locking first lets go of everything held (a drag, hardware keys,
    /// latched modifiers; `SessionController.setInputLocked` releases the rest) and closes the soft
    /// keyboard and the category row; the gate itself is in `SessionController`.
    private func setInputLocked(_ locked: Bool) {
        if locked {
            releaseHardwareKeys()
            apply(engine.cancel())
            hideKeyboard()
            // Gestures already under way stop here.
            if oneFingerRoute == .trackpad { oneFingerRoute = .ignore }
            if scrollRoute == .trackpad { scrollRoute = .ignore }
        }
        session.setInputLocked(locked)
        router.inputLocked = locked
        controls.setInputLocked(locked)
        lockBadge.isHidden = !locked
    }

    private func hideKeyboard() {
        guard keyInput.isFirstResponder else { return }
        keyInput.resignFirstResponder()
        _ = becomeFirstResponder()
        view.setNeedsLayout()
    }

    // MARK: - Secure entry

    private func presentSecureEntry() {
        guard !session.isInputLocked else { return }
        let keyboardWasShown: Bool = keyInput.isFirstResponder
        let entry: SecureEntryViewController = SecureEntryViewController()
        entry.onSend = { [weak self] (text: String, pressReturn: Bool) -> Bool in
            guard let self = self else { return false }
            return self.session.typeSecret(text, thenReturn: pressReturn)
        }
        entry.onDismiss = { [weak self] in
            guard let self = self else { return }
            if keyboardWasShown {
                _ = self.keyInput.becomeFirstResponder()
            } else {
                _ = self.becomeFirstResponder()
            }
            self.view.setNeedsLayout()
        }
        entry.modalPresentationStyle = .pageSheet
        if let sheet = entry.sheetPresentationController {
            sheet.detents = [UISheetPresentationController.Detent.medium(), UISheetPresentationController.Detent.large()]
            sheet.prefersGrabberVisible = true
        }
        topPresenter().present(entry, animated: true, completion: nil)
    }

    private func topPresenter() -> UIViewController {
        var top: UIViewController = self
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }

    // MARK: - Hardware keyboard (when the session view controller is first responder)

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled: Set<UIPress> = handleHardwarePresses(presses, down: true)
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled: Set<UIPress> = handleHardwarePresses(presses, down: false)
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled: Set<UIPress> = handleHardwarePresses(presses, down: false)
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
    }

    private func handleHardwarePresses(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key else {
                unhandled.insert(press)
                continue
            }
            let usage: Int = key.keyCode.rawValue
            if down {
                // While the soft-keyboard responder is active, text keys already arrive through
                // `insertText` (and non-text keys through KeyInputView). Forwarding them here as well
                // would type every character twice, so only ⌘/⌃/⇧ and ⌘/⌃ shortcuts are taken here.
                if keyInput.isFirstResponder && !takesWhileTyping(key: key, usage: usage) {
                    unhandled.insert(press)
                    continue
                }
                guard session.state.isConnected, !session.isInputLocked else {
                    unhandled.insert(press)
                    continue
                }
                var keysyms: [UInt32] = []
                if let special = HardwareKeyMap.keysym(forHIDUsage: usage) {
                    keysyms = [special]
                } else {
                    let flags: UIKeyModifierFlags = key.modifierFlags
                    let held: Bool = flags.contains(.command) || flags.contains(.control) || flags.contains(.alternate)
                    keysyms = HardwareKeyMap.characterKeysyms(characters: key.characters,
                                                              charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                                                              commandControlOrOptionHeld: held)
                }
                if keysyms.isEmpty {
                    unhandled.insert(press)
                    continue
                }
                pressedHardwareKeys[usage] = keysyms
                session.sendKeyEvents(keysyms.map { (k: UInt32) -> KeyEvent in KeyEvent(keysym: k, down: true) })
            } else {
                if let keysyms = pressedHardwareKeys.removeValue(forKey: usage) {
                    session.sendKeyEvents(keysyms.reversed().map { (k: UInt32) -> KeyEvent in KeyEvent(keysym: k, down: false) })
                } else {
                    unhandled.insert(press)
                }
            }
        }
        return unhandled
    }

    /// Hardware presses the view controller forwards while `keyInput` is first responder: the ⌘, ⌃ and
    /// ⇧ modifiers themselves, and character keys with ⌘ or ⌃ held (those never reach `insertText`).
    /// ⌥ is left to the text path, which already delivers the composed character.
    private func takesWhileTyping(key: UIKey, usage: Int) -> Bool {
        switch usage {
        case 0xE0, 0xE4, 0xE1, 0xE5, 0xE3, 0xE7:
            return true
        default:
            if HardwareKeyMap.isModifier(usage: usage) { return false }
            let flags: UIKeyModifierFlags = key.modifierFlags
            return flags.contains(.command) || flags.contains(.control)
        }
    }

    /// Releases every hardware key still held on the Mac (backgrounding, closing).
    private func releaseHardwareKeys() {
        for (_, keysyms) in pressedHardwareKeys {
            session.sendKeyEvents(keysyms.reversed().map { (k: UInt32) -> KeyEvent in KeyEvent(keysym: k, down: false) })
        }
        pressedHardwareKeys.removeAll()
    }

    // MARK: - Notifications

    @objc private func appDidEnterBackground(_ notification: Notification) {
        releaseHardwareKeys()
        apply(engine.cancel())
        session.suspend()
    }

    @objc private func appWillEnterForeground(_ notification: Notification) {
        session.resume()
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let value = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let screenFrame: CGRect = value.cgRectValue
        let local: CGRect
        if let space = view.window?.windowScene?.screen.coordinateSpace {
            local = view.convert(screenFrame, from: space)
        } else {
            local = screenFrame
        }
        let height: CGFloat = (local.isEmpty || local.minY >= view.bounds.maxY) ? 0 : max(0, view.bounds.maxY - local.minY)
        if abs(height - keyboardHeight) > 0.5 {
            keyboardHeight = height
            view.setNeedsLayout()
        }
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        if keyboardHeight != 0 {
            keyboardHeight = 0
            view.setNeedsLayout()
        }
    }

    // MARK: - Loading and status overlay

    private func pictureDrawn(serial: Int) {
        guard serial == connectionSerial, session.state.isConnected, !pictureCurrent else { return }
        let first: Bool = !pictureOnScreen
        pictureCurrent = true
        pictureOnScreen = true
        SessionLog.picture.notice("first picture of this connection drawn")
        refreshOverlay()
        if first {
            showToast("已连接 \(sessionTitle)。单指滑动移动光标，轻点点击；双指滑动滚动，捏合缩放")
        }
    }

    /// Shows what `SessionOverlay` says for the current state; the views only display it.
    private func refreshOverlay() {
        let next: SessionOverlay = SessionOverlay.make(state: session.state, step: session.connectStep,
                                                       picture: session.picture,
                                                       pictureOnScreen: pictureOnScreen, pictureCurrent: pictureCurrent,
                                                       inputReady: session.isInputReady)
        guard next != overlay else { return }
        overlay = next
        #if DEBUG || TESTHOOKS
        NSLog("DuoVNC overlay %@ %@", String(describing: next.placement), next.title)
        #endif
        if next.placement == .cover {
            cover.show(next)
            coverFader.set(true, delay: 0)
        } else {
            coverFader.set(false, delay: 0, fadeOut: 0.3)
        }
        if next.placement == .card {
            hud.show(next)
            hudFader.set(true, delay: next.appearanceDelay)
        } else {
            hudFader.set(false, delay: 0)
        }
        if next.placement == .hint {
            preparingHint.show(next)
            layoutPreparingHint()
            hintFader.set(true, delay: next.appearanceDelay)
        } else {
            hintFader.set(false, delay: 0)
        }
        toolbar.isUserInteractionEnabled = next.toolbarEnabled
        UIView.animate(withDuration: 0.2) {
            self.toolbar.alpha = next.toolbarEnabled ? 1 : 0.4
        }
    }

    private func layoutPreparingHint() {
        let size: CGSize = preparingHint.sizeThatFits(desktopView.bounds.size)
        // Bottom-right corner: clear of the toast at the top and of a centred Dock.
        preparingHint.frame = CGRect(x: desktopView.bounds.width - size.width - 10,
                                     y: desktopView.bounds.height - size.height - 10,
                                     width: size.width, height: size.height)
    }

    // MARK: - Toast

    private func showToast(_ text: String) {
        toastGeneration += 1
        let generation: Int = toastGeneration
        toastLabel.text = text
        layoutToast()
        UIView.animate(withDuration: 0.2) {
            self.toastLabel.alpha = 1
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self = self, self.toastGeneration == generation else { return }
            UIView.animate(withDuration: 0.3) {
                self.toastLabel.alpha = 0
            }
        }
    }

    private func layoutToast() {
        let maxWidth: CGFloat = max(80, desktopView.bounds.width - 40)
        let fitted: CGSize = toastLabel.sizeThatFits(CGSize(width: maxWidth - 24, height: CGFloat.greatestFiniteMagnitude))
        let width: CGFloat = min(maxWidth, fitted.width + 24)
        let height: CGFloat = fitted.height + 14
        // At the top of the fitted screen (below a camera), not at the top of the display area.
        let top: CGFloat = (currentLayout.map { $0.fitRect.minY - $0.displayRect.minY } ?? 0) + 12
        toastLabel.frame = CGRect(x: (desktopView.bounds.width - width) / 2, y: top, width: width, height: height)
    }

    // MARK: - SessionControllerDelegate

    func session(_ session: SessionController, didChangeState state: SessionState) {
        if case .connecting = state {
            connectionSerial += 1
            pictureCurrent = false
            pictureRequested = false
        } else if !state.isConnected {
            pictureCurrent = false
            pictureRequested = false
        }
        refreshOverlay()
        if !state.isConnected {
            // A drop in the middle of a drag must not leave the engine thinking a button is held.
            releaseHardwareKeys()
            apply(engine.cancel())
        }
        if case .connected = state, !hasConnectedOnce {
            hasConnectedOnce = true
            // `.connected` = the server accepted the login (ServerInit received); the first frame may
            // still be on its way. That is when the host counts as connected for "上次连接".
            onConnected?()
            #if DEBUG || TESTHOOKS
            if session.endpoint.isDemo && ProcessInfo.processInfo.arguments.contains("-DuoVNCSelfTest") {
                runDemoSelfTest()
            }
            #endif
        }
    }

    func session(_ session: SessionController, didUpdate framebuffer: Framebuffer, rects: [RFBRect]) {
        currentFramebuffer = framebuffer
        framebufferView.update(from: framebuffer, rects: rects)
        if !pictureCurrent && !pictureRequested {
            pictureRequested = true
            let serial: Int = connectionSerial
            framebufferView.whenPictureDrawn { [weak self] in
                self?.pictureDrawn(serial: serial)
            }
        }
        if loupeVisible {
            updateLoupe()
        }
    }

    func session(_ session: SessionController, didChangeInputReady ready: Bool) {
        refreshOverlay()
        #if DEBUG || TESTHOOKS
        if ready { startPerfTapsIfRequested() }
        #endif
    }

    func session(_ session: SessionController, didChangeConnectStep step: ConnectStep) {
        refreshOverlay()
    }

    func session(_ session: SessionController, didChangePicture picture: PictureStatus) {
        refreshOverlay()
    }

    func session(_ session: SessionController, didResizeToWidth width: Int, height: Int) {
        let size: CGSize = CGSize(width: CGFloat(width), height: CGFloat(height))
        guard size.width > 0, size.height > 0 else { return }
        if size != remoteSize || engine.viewport.remoteSize != size {
            remoteSize = size
            apply(engine.setRemoteSize(size))
            view.setNeedsLayout()
        }
    }

    func session(_ session: SessionController, didChangeCursor cursor: RFBCursor) {
        cursorView.setRemoteCursor(cursor)
        syncViewport()
    }

    func sessionDidRingBell(_ session: SessionController) {
        notificationFeedback.notificationOccurred(.warning)
    }

    func session(_ session: SessionController, didReceiveClipboard text: String) {
        // The session controls offer no clipboard actions.
    }

    func session(_ session: SessionController, didChangeModifiers latch: ModifierLatch) {
        controls.latch = latch
        refreshControls()
    }

    func session(_ session: SessionController, confirmNewHostKey fingerprint: String) async -> Bool {
        if isShutDown { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            // A newer attempt (e.g. the Mac timed out while the old alert was open) supersedes the old
            // question: answer it "no" and take its alert down, so its buttons can never answer this one.
            let previous: UIAlertController? = self.hostKeyAlert
            self.resolveHostKeyDecision(false)
            self.pendingHostKeyDecision = continuation
            let message: String = "第一次连接这台 Mac。它的密钥指纹（SHA-256）是：\n\n\(HostKeyTrust.formatted(fingerprint))\n\n如果这是你自己的 Mac（通过 Tailscale 或家里网络），可以信任。以后指纹变了会阻止连接并提示你。"
            let alert: UIAlertController = UIAlertController(title: "信任这台 Mac？", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: { [weak self, weak alert] (_: UIAlertAction) in
                guard let self = self, let alert = alert, self.hostKeyAlert === alert else { return }
                self.hostKeyAlert = nil
                self.resolveHostKeyDecision(false)
            }))
            alert.addAction(UIAlertAction(title: "信任并连接", style: .default, handler: { [weak self, weak alert] (_: UIAlertAction) in
                guard let self = self, let alert = alert, self.hostKeyAlert === alert else { return }
                self.hostKeyAlert = nil
                self.resolveHostKeyDecision(true)
            }))
            self.hostKeyAlert = alert
            if let previous = previous, previous.presentingViewController != nil {
                previous.dismiss(animated: false, completion: { [weak self] in
                    guard let self = self, self.hostKeyAlert === alert else { return }
                    self.topPresenter().present(alert, animated: true, completion: nil)
                })
            } else {
                self.topPresenter().present(alert, animated: true, completion: nil)
            }
        }
    }

    func session(_ session: SessionController, didPinHostKeyFor host: SavedHost) {
        onPinHost?(host)
        showToast("已记住这台 Mac 的指纹")
    }

    #if DEBUG || TESTHOOKS
    /// Development aid for `scripts/perf.sh` (`-DuoVNCPerfTaps N`, optionally `-DuoVNCPerfTapDelay S`
    /// and `-DuoVNCPerfTapInterval S`): once input is being delivered, waits S seconds (default 3), then
    /// taps N times at the cursor, S seconds apart (default 1), through the same path as a real tap
    /// (`PointerEngine` → `SessionController` → `InputPacer`). Works with any server; once per screen.
    private func startPerfTapsIfRequested() {
        let defaults: UserDefaults = UserDefaults.standard
        let count: Int = defaults.integer(forKey: "DuoVNCPerfTaps")
        guard count > 0, !perfTapsStarted else { return }
        perfTapsStarted = true
        let delay: Double = defaults.object(forKey: "DuoVNCPerfTapDelay") == nil ? 3 : defaults.double(forKey: "DuoVNCPerfTapDelay")
        let interval: Double = defaults.object(forKey: "DuoVNCPerfTapInterval") == nil ? 1 : defaults.double(forKey: "DuoVNCPerfTapInterval")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            for _ in 0..<count {
                guard let self = self, !self.isShutDown else { return }
                let t: TimeInterval = ProcessInfo.processInfo.systemUptime
                let p: CGPoint = CGPoint(x: 20, y: 20)
                self.apply(self.engine.oneFingerBegan(TouchSample(location: p, timestamp: t)))
                self.apply(self.engine.oneFingerEnded(TouchSample(location: p, timestamp: t + 0.05)))
                try? await Task.sleep(nanoseconds: UInt64(max(0.4, interval) * 1_000_000_000))
            }
        }
    }

    /// Development aid (demo mode + `-DuoVNCSelfTest`): drives the real input path without touches —
    /// moves the cursor onto the demo desktop's dock with a slow trackpad stroke, taps to click there,
    /// latches ⇧ for one key, and types text, so a screenshot shows hits and typed characters.
    private func runDemoSelfTest() {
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
            self.perform(ControlAction.modifier(.shift))
            self.session.typeText("duo VNC 1+1=2")
            self.session.press(SpecialKey.returnKey)
            _ = self.session.typeSecret("p@ss", thenReturn: false)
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

    /// Answers the pending trust question. An alert still on screen (superseded, or the session
    /// closing) is only forgotten here; the caller dismisses it if needed.
    private func resolveHostKeyDecision(_ accepted: Bool) {
        let pending: CheckedContinuation<Bool, Never>? = pendingHostKeyDecision
        pendingHostKeyDecision = nil
        hostKeyAlert = nil
        pending?.resume(returning: accepted)
    }
}

#if DEBUG
/// Gesture-script playback (see GestureScriptPlayer.swift): the same entry points the recognizers use.
extension SessionViewController: GestureScriptHost {
    var scriptRootView: UIView { rootView }
    var scriptInputReady: Bool { session.isInputReady }
    var scriptInputIdle: Bool { session.isInputReady && session.pacer.pendingCount == 0 }

    func scriptAnchor(_ name: String) -> CGPoint? {
        guard let layout = currentLayout else { return nil }
        func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        if name == "desktop" {
            return layout.fitRect.isEmpty ? nil : center(layout.fitRect)
        }
        if name == "touchpad" {
            // The touchpad panel (laptop posture), or else the largest blank part of the display area
            // outside the fitted screen (it takes the same trackpad gestures).
            var pieces: [CGRect] = layout.touchpadRects
            if pieces.isEmpty {
                pieces = [layout.displayRect]
                for hole in [layout.fitRect.insetBy(dx: -8, dy: -8)] + layout.blockedRects {
                    pieces = SessionLayout.subtract(hole, from: pieces)
                }
                pieces = SessionLayout.merge(pieces)
            }
            return pieces.filter { $0.width >= 44 && $0.height >= 44 }
                .max { $0.width * $0.height < $1.width * $1.height }.map(center)
        }
        if name.hasPrefix("button:") {
            // A key of the toolbar or of the open category row, by `ControlAction.id`.
            let id: String = String(name.dropFirst(7))
            for container in [toolbar, categoryRow] where !container.isHidden {
                if let key = container.keys.first(where: { $0.action.id == id }) {
                    return center(key.convert(key.bounds, to: rootView))
                }
            }
        }
        return nil
    }

    func scriptStripKey(_ name: String) -> UIControl? {
        guard name.hasPrefix("strip:"), keyInput.isFirstResponder else { return nil }
        let id: String = String(name.dropFirst(6))
        return (KeyStripContent.scrolling + KeyStripContent.pinned).first { $0.id == id }.flatMap { keyStrip.key(for: $0) }
    }

    func scriptProbe(_ name: String) -> String {
        switch name {
        case "cursor-visible":
            return String(desktopView.bounds.contains(engine.cursorViewPoint))
        case "zoom":
            return ZoomSteps.label(engine.viewport.zoomRelativeToFit)
        default:
            return "unknown"
        }
    }

    func scriptAcceptsPointerTouch(at point: CGPoint) -> Bool {
        acceptsPointerTouch(on: rootView.hitTest(point, with: nil), at: point)
    }

    func scriptOneFinger(_ state: UIGestureRecognizer.State, at point: CGPoint, timestamp: TimeInterval) {
        deliverOneFinger(state, TouchSample(location: rootView.convert(point, to: desktopView), timestamp: timestamp),
                         rootPoint: point)
    }

    func scriptTwoFingerTap(_ recognizer: UITapGestureRecognizer) { handleTwoFingerTap(recognizer) }
    func scriptScroll(_ recognizer: UIPanGestureRecognizer) { handleScroll(recognizer) }
    func scriptPinch(_ recognizer: UIPinchGestureRecognizer) { handlePinch(recognizer) }
    func scriptMarker(_ text: String) {
        // Markers delimit scenarios on the wire, so they pass a lock (the UI stays locked).
        let locked: Bool = session.isInputLocked
        if locked { session.setInputLocked(false) }
        session.sendClipboard(text)
        if locked { session.setInputLocked(true) }
    }
}
#endif
