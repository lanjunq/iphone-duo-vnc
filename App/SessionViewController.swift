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

/// The full-screen remote desktop: Metal framebuffer + local cursor + loupe, pointer input
/// (`PointerInputController`) → `SessionController`, and the toolbar. All layout decisions come from
/// DuoVNCKit (`SessionLayout`, `ToolbarLayout`, `LoupeGeometry`); this class only wires UIKit to them.
final class SessionViewController: UIViewController, SessionControllerDelegate {
    var onClose: (() -> Void)?
    var onConnected: (() -> Void)?
    var onPinHost: ((SavedHost) -> Void)?
    /// Receives the last picture of each connection that ends (see `SessionController.capturesPreview`);
    /// nil = no preview is made.
    var onPreview: ((DesktopPreview) -> Void)? {
        didSet { session.capturesPreview = onPreview != nil }
    }

    private let session: SessionController
    private let sessionTitle: String
    private let settings: SessionSettings
    #if EXPERIMENTS
    /// Experiment: Picture in Picture while in the background (nil unless turned on in 设置).
    private let pip: SessionPictureInPicture?
    /// The lock state to restore when the app returns after the session was kept open for PiP.
    private var lockBeforePiP: Bool?
    #endif
    /// Gestures → `PointerEngine` → session, and the pointer's views (set up in `viewDidLoad`).
    private var pointer: PointerInputController!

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
    /// The stats overlay; only while 显示性能数据 is on.
    private var statsView: StatsOverlayView?
    private let hud: ConnectionHUDView = ConnectionHUDView(card: true)
    /// The loading screen until the first picture is drawn (see `SessionOverlay`).
    private let cover: ConnectionCoverView
    private let preparingHint: PreparingHintView = PreparingHintView(frame: .zero)
    private lazy var coverFader: OverlayFader = OverlayFader(view: cover)
    private lazy var hudFader: OverlayFader = OverlayFader(view: hud)
    private lazy var hintFader: OverlayFader = OverlayFader(view: preparingHint)
    private var overlay: SessionOverlay?
    /// What the screen has drawn of the picture (`SessionOverlay` input).
    private var drawing: PictureDrawing = PictureDrawing()
    private let keyInput: KeyInputView = KeyInputView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private let toastLabel: UILabel = UILabel(frame: .zero)
    /// Thin line around the remote screen's edge, following zoom and pan.
    private let screenBorderView: UIView = UIView(frame: .zero)
    /// Small lock mark shown while input is locked (view-only mode).
    private let lockBadge: UIImageView = UIImageView(image: UIImage(systemName: "lock.fill"))
    private let networkMonitor: NetworkMonitor = NetworkMonitor()
    private let ownerAuthenticator: DeviceOwnerAuthenticator = DeviceOwnerAuthenticator()
    private var hingeInteraction: AnyObject?
    /// Current layout (desktop, buttons, touchpad pieces), from `SessionLayout`.
    private var currentLayout: SessionLayout?
    /// Backgrounds of the touchpad pieces outside the desktop (decoration only; touches are handled by
    /// the recognizers on the root view).
    private var touchpadViews: [UIView] = []

    private var keyboardHeight: CGFloat = 0
    private var pendingHostKeyDecision: CheckedContinuation<Bool, Never>?
    /// The trust alert that `pendingHostKeyDecision` belongs to (nil once answered or superseded).
    private var hostKeyAlert: UIAlertController?
    private var isShutDown: Bool = false
    private var hasConnectedOnce: Bool = false
    private var toastGeneration: Int = 0
    /// Plays the Mac's sound (hosts with 播放 Mac 的声音 on); runs only while sound is playing.
    private var soundPlayer: SoundPlayer?
    /// The dictation panel's unsent text, kept while this screen lives; never written to disk.
    private var dictationDraft: String = ""

    private let notificationFeedback: UINotificationFeedbackGenerator = UINotificationFeedbackGenerator()

    private static let lockBadgeSide: CGFloat = 28

    init(endpoint: SessionEndpoint, title: String, settings: SessionSettings) {
        self.session = SessionController(endpoint: endpoint)
        self.session.pixelFormat = settings.pixelFormat
        self.sessionTitle = title
        self.settings = settings
        self.cover = ConnectionCoverView(hostName: title)
        #if EXPERIMENTS
        self.pip = settings.pictureInPicture ? SessionPictureInPicture() : nil
        #endif
        super.init(nibName: nil, bundle: nil)
        session.delegate = self
        session.diagnostics = DiagnosticsLog.app
        framebufferView.diagnostics = DiagnosticsLog.app
        session.copiesMacClipboardToPhone = settings.copiesMacClipboard
        session.phonePasteboard = SystemPasteboard()
        if case .remote(let host, _) = endpoint, host.playsMacSound {
            session.soundEnabled = true
            session.soundStarts = SoundStartStore.app
            soundPlayer = SoundPlayer(buffer: session.soundBuffer)
        }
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
        screenBorderView.layer.borderWidth = PointerInputController.screenBorderWidth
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
        preparingHint.onReload = { [weak self] in
            self?.reloadPicture()
        }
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
        if settings.showsStats {
            session.setStatsEnabled(true)
            framebufferView.stats = session.stats
            let stats: StatsOverlayView = StatsOverlayView(summary: { [weak self] in self?.session.statsSummary() })
            desktopView.addSubview(stats)
            statsView = stats
        }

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
        keyInput.onHardwareKeyDown = { [weak self] (usage: Int, keysym: UInt32) in
            self?.session.hardwareKeyDown(usage: usage, keysyms: [keysym])
        }
        keyInput.onHardwareKeyUp = { [weak self] (usage: Int) -> Bool in
            self?.session.hardwareKeyUp(usage: usage) ?? false
        }

        pointer = PointerInputController(
            session: session,
            views: PointerInputController.Views(root: rootView, desktop: desktopView, framebuffer: framebufferView,
                                                cursor: cursorView, screenBorder: screenBorderView, loupe: loupeView,
                                                zoomBadge: zoomBadge),
            naturalScrolling: settings.naturalScrolling)
        pointer.isTouchBlocked = { [weak self] (touched: UIView?) -> Bool in
            guard let self = self else { return true }
            // Nothing to point at behind the loading screen; leave the HUD's buttons alone.
            if self.overlay?.placement == .cover { return true }
            if !self.hud.isHidden, let touched, touched.isDescendant(of: self.hud) { return true }
            if self.preparingHint.offersReload, !self.preparingHint.isHidden, let touched,
               touched.isDescendant(of: self.preparingHint) { return true }
            return false
        }
        pointer.onZoomLimits = { [weak self] (canZoomIn: Bool, canZoomOut: Bool) in
            guard let self = self, self.controls.canZoomIn != canZoomIn || self.controls.canZoomOut != canZoomOut else { return }
            self.controls.canZoomIn = canZoomIn
            self.controls.canZoomOut = canZoomOut
            self.refreshControls()
        }
        pointer.onTrackpadTap = { [weak self] in
            guard let self = self, self.controls.trackpadTapped() else { return }
            self.refreshControls()
        }
        pointer.overlayKeepOut = { [weak self] () -> CGRect? in
            guard let self = self, let layout = self.currentLayout else { return nil }
            return self.statsPanelFrame(in: layout)
        }
        pointer.installGestures()

        let center: NotificationCenter = NotificationCenter.default
        center.addObserver(self, selector: #selector(appDidEnterBackground(_:)),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillEnterForeground(_:)),
                           name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive(_:)),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillResignActive(_:)),
                           name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)),
                           name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide(_:)),
                           name: UIResponder.keyboardWillHideNotification, object: nil)

        networkMonitor.onPathUsable = { [weak self] in
            self?.session.networkBecameAvailable()
        }
        networkMonitor.start()

        #if EXPERIMENTS
        pip?.install(in: desktopView)
        #endif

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
        pointer.prepareFeedback()
        session.start()
        #if DEBUG || TESTHOOKS
        DebugOrientation.apply(to: view.window?.windowScene)
        #endif
        #if DEBUG
        GestureScriptPlayer.startIfRequested(host: self)
        #endif
    }

    override var canBecomeFirstResponder: Bool { true }

    /// No system editing gestures (three-finger swipe to undo / redo, three-finger pinch to copy /
    /// paste, the editing menu they bring up) while the soft keyboard is up: three fingers are the
    /// trackpad's multi-finger swipes here, and the text input only ever holds unfinished composition.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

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
        // The session releases whatever is held on the Mac before it disconnects; the engine only
        // forgets its gesture.
        session.close()
        #if EXPERIMENTS
        stopSoundOutput()
        pip?.stop()
        #endif
        pointer.stop()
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
        let remoteSize: CGSize = pointer.remoteSize
        let aspect: CGFloat = remoteSize.height > 0 ? remoteSize.width / remoteSize.height : 16.0 / 9.0
        let input: LayoutEngine.Input = LayoutEngine.Input(
            bounds: view.bounds,
            safeAreaInsets: LayoutInsets(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right),
            obstructedRects: regions.occlusions,
            remoteAspectRatio: aspect,
            keyboardHeight: keyboardHeight)
        // With the soft keyboard up the layout hides the toolbar; the key strip above the keyboard takes over.
        let layout: SessionLayout = SessionLayout.make(input, divisions: regions.activeDivisions,
                                                       items: ToolbarItem.layoutItems, keyboardUp: keyInput.isFirstResponder)
        currentLayout = layout
        let output: LayoutEngine.Output = layout.screen

        // The desktop view covers the whole display area; the fitted screen is centered in the fit area.
        let display: CGRect = layout.displayRect
        desktopView.frame = display
        framebufferView.frame = desktopView.bounds
        cursorView.frame = desktopView.bounds
        toolbar.frame = output.toolbarFrame
        toolbar.isHidden = layout.toolbarHidden
        for key in ToolbarItem.keyFrames(layout.buttons, axis: output.axis) {
            toolbar.key(for: key.action)?.frame = key.frame
        }
        layoutCategoryRow()
        layoutTouchpadViews(layout.touchpadRects)
        cover.frame = view.bounds
        cover.contentFrame = layout.visiblePicture
        layoutPreparingHint()
        lockBadge.frame = layout.lockBadgeFrame(side: SessionViewController.lockBadgeSide)
        pointer.setLayout(layout)
        statsView?.place(in: layout)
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
            + " fit=\(r(currentLayout?.fitRect ?? .zero)) picture=\(r(currentLayout?.pictureRect ?? .zero))"
            + " toolbar=\(r(output.toolbarFrame))"
            + " laptop=\(currentLayout?.isLaptopPosture ?? false)"
            + " touchpad=[\((currentLayout?.touchpadRects ?? []).map(r).joined(separator: "; "))]"
            + " keysFit=\(currentLayout?.buttons.fits ?? true)"
        guard line != lastLayoutLog else { return }
        lastLayoutLog = line
        // Also to the unified log, so a run started without the launch argument (e.g. from the simulator
        // control tool) can be read back with `log show`.
        NSLog("DuoVNC %@", line)
        guard DebugLaunch.layoutLog else { return }
        print(line)
        fflush(stdout)
    }
    #endif

    // MARK: - Controls

    private func perform(_ action: ControlAction) {
        guard controls.isEnabled(action) else { return }
        switch action {
        case .toggleCategory(let category):
            controls.toggle(category)
        case .click:
            pointer.click()
        case .doubleClick:
            pointer.doubleClick()
        case .rightClick:
            pointer.rightClick()
        case .swipeUp, .swipeDown:
            if let combo = action.keyCombo { session.sendKeyEvents(combo.keyEvents) }
        case .showKeyboard:
            _ = keyInput.becomeFirstResponder()
            view.setNeedsLayout()
        case .hideKeyboard:
            hideKeyboard()
        case .password:
            typeSavedPassword()
        case .manualPassword:
            presentSecureEntry()
        case .dictation:
            presentDictation()
        case .zoomOut, .zoomIn:
            pointer.zoomStep(in: action == .zoomIn)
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

    /// View-only mode on or off. Locking ends the gesture under way and closes the soft keyboard and
    /// the category row; `SessionController` owns the lock (the gate) and releases what is held.
    private func setInputLocked(_ locked: Bool) {
        if locked {
            pointer.inputWillLock()
            hideKeyboard()
        }
        session.setInputLocked(locked)
        refreshLock()
    }

    /// Shows the session's lock on the controls and the lock mark.
    private func refreshLock() {
        let locked: Bool = session.isInputLocked
        if controls.inputLocked != locked {
            controls.setInputLocked(locked)
            refreshControls()
        }
        lockBadge.isHidden = !locked
    }

    private func hideKeyboard() {
        guard keyInput.isFirstResponder else { return }
        keyInput.resignFirstResponder()
        _ = becomeFirstResponder()
        view.setNeedsLayout()
    }

    // MARK: - Entry sheets (password, dictation)

    /// 密码: Face ID, then this Mac's saved login password and Return; the manual field when no Mac
    /// login password is saved or the phone cannot check its owner.
    private func typeSavedPassword() {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let result: SavedPasswordResult = await self.session.typeSavedPassword(macName: self.sessionTitle,
                                                                                   authenticator: self.ownerAuthenticator)
            guard !self.isShutDown else { return }
            switch result {
            case .typed, .notConfirmed:
                break
            case .manualEntry:
                self.presentSecureEntry()
            case .notSent:
                self.showToast("没有填入密码：还没连上 Mac，或输入已锁定。")
            }
        }
    }

    private func presentSecureEntry() {
        guard !session.isInputLocked else { return }
        let entry: SecureEntryViewController = SecureEntryViewController()
        entry.onSend = { [weak self] (text: String, pressReturn: Bool) -> Bool in
            guard let self = self else { return false }
            return self.session.typeEntry(text, thenReturn: pressReturn)
        }
        entry.onDismiss = focusRestorer()
        presentEntrySheet(entry)
    }

    /// The dictation panel, holding the draft left from the last time it closed (this screen only).
    private func presentDictation() {
        guard !session.isInputLocked else { return }
        let panel: DictationViewController = DictationViewController(draft: dictationDraft)
        panel.onSend = { [weak self] (text: String, pressReturn: Bool) -> Bool in
            guard let self = self else { return false }
            return self.session.typeEntry(text, thenReturn: pressReturn)
        }
        let restoreFocus: () -> Void = focusRestorer()
        panel.onDismiss = { [weak self] (draft: String) in
            self?.dictationDraft = draft
            restoreFocus()
        }
        presentEntrySheet(panel)
    }

    /// What an entry sheet does when it closes: gives focus back to the soft keyboard if it was up,
    /// otherwise to the session screen (hardware keyboard).
    private func focusRestorer() -> () -> Void {
        let keyboardWasShown: Bool = keyInput.isFirstResponder
        return { [weak self] in
            guard let self = self else { return }
            if keyboardWasShown {
                _ = self.keyInput.becomeFirstResponder()
            } else {
                _ = self.becomeFirstResponder()
            }
            self.view.setNeedsLayout()
        }
    }

    private func presentEntrySheet(_ entry: UIViewController) {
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
                // `insertText` (and non-text keys through KeyInputView); the split is
                // `HardwareKeyMap.sessionKeysyms`.
                let flags: UIKeyModifierFlags = key.modifierFlags
                let hardware = HardwareKeyMap.Press(usage: usage, characters: key.characters,
                                                    charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                                                    command: flags.contains(.command), control: flags.contains(.control),
                                                    option: flags.contains(.alternate))
                let keysyms: [UInt32] = HardwareKeyMap.sessionKeysyms(for: hardware, softKeyboardUp: keyInput.isFirstResponder)
                guard !keysyms.isEmpty, session.state.isConnected, !session.isInputLocked else {
                    unhandled.insert(press)
                    continue
                }
                session.hardwareKeyDown(usage: usage, keysyms: keysyms)
            } else if !session.hardwareKeyUp(usage: usage) {
                unhandled.insert(press)
            }
        }
        return unhandled
    }

    // MARK: - Notifications

    @objc private func appDidEnterBackground(_ notification: Notification) {
        DiagnosticsLog.app.record(.app(.background))
        #if EXPERIMENTS
        if let pip, pip.appDidEnterBackground(onGiveUp: { [weak self] in self?.suspendForBackground() }) {
            holdInputForPiP()
            return
        }
        #endif
        suspendForBackground()
    }

    /// The background rule: drop the connection (the session releases whatever is held on the Mac first).
    private func suspendForBackground() {
        session.suspend()
        pointer.cancel()
    }

    #if EXPERIMENTS
    /// The session stays connected behind the PiP window: release what is held on the Mac and take no
    /// input (the same gate as view-only mode) until the app is back.
    private func holdInputForPiP() {
        pointer.cancel()
        if lockBeforePiP == nil { lockBeforePiP = session.isInputLocked }
        session.setInputLocked(true)
    }
    #endif

    @objc private func appWillEnterForeground(_ notification: Notification) {
        DiagnosticsLog.app.record(.app(.foreground))
        #if EXPERIMENTS
        if let pip {
            if let pending = pip.appWillEnterForeground() {
                // Updates that arrived behind the PiP window were not drawn: upload the whole frame.
                showUpdate(pending, rects: [])
                framebufferView.rebuild()
            }
            if let locked = lockBeforePiP {
                lockBeforePiP = nil
                session.setInputLocked(locked)
                refreshLock()
            }
        }
        #endif
        session.resume()
    }

    @objc private func appDidBecomeActive(_ notification: Notification) {
        DiagnosticsLog.app.record(.app(.active))
        // Drawing is on demand: show the last frame again in case the layer lost it in the background.
        framebufferView.redraw()
    }

    @objc private func appWillResignActive(_ notification: Notification) {
        DiagnosticsLog.app.record(.app(.inactive))
    }

    /// The black-picture hint was tapped: rebuild the texture from what arrived and get the picture again.
    private func reloadPicture() {
        framebufferView.rebuild()
        session.reloadPicture()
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

    private func pictureDrawn(connection: Int) {
        let drawn: PictureDrawing.Drawn = drawing.drawn(connection: connection, isConnected: session.state.isConnected)
        guard drawn != .ignored else { return }
        SessionLog.picture.notice("first picture of this connection drawn")
        DiagnosticsLog.app.record(.screen(.pictureDrawn(connection: connection, first: drawn == .first)))
        refreshOverlay()
        if drawn == .first {
            showToast("已连接 \(sessionTitle)。单指滑动移动光标，轻点点击；双指滑动滚动，捏合缩放")
        }
    }

    /// Shows what `SessionOverlay` says for the current state; the views only display it.
    private func refreshOverlay() {
        let next: SessionOverlay = SessionOverlay.make(state: session.state, step: session.connectStep,
                                                       picture: session.picture,
                                                       pictureOnScreen: drawing.onScreen, pictureCurrent: drawing.current,
                                                       inputReady: session.isInputReady,
                                                       blankReconnectPending: session.blankReconnectAvailable)
        guard next != overlay else { return }
        if next.placement != overlay?.placement || next.title != overlay?.title || next.offersReload != overlay?.offersReload {
            DiagnosticsLog.app.record(.overlay(placement: next.placement,
                                               about: "\(session.state.diagnosticName) picture=\(session.picture)\(next.offersReload ? " reload" : "")"))
        }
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
        if session.picture == .blank {
            // Over a black picture the hint sits in the middle, where it is seen at once.
            preparingHint.frame = CGRect(x: (desktopView.bounds.width - size.width) / 2,
                                         y: (desktopView.bounds.height - size.height) / 2,
                                         width: size.width, height: size.height)
            return
        }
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
        let pictureWidth: CGFloat = currentLayout.map { $0.visiblePicture.width } ?? 0
        let maxWidth: CGFloat = max(80, (pictureWidth > 0 ? pictureWidth : desktopView.bounds.width) - 40)
        let fitted: CGSize = toastLabel.sizeThatFits(CGSize(width: maxWidth - 24, height: CGFloat.greatestFiniteMagnitude))
        let size: CGSize = CGSize(width: min(maxWidth, fitted.width + 24), height: fitted.height + 14)
        guard let layout = currentLayout else {
            toastLabel.frame = CGRect(x: (desktopView.bounds.width - size.width) / 2, y: 12, width: size.width, height: size.height)
            return
        }
        // At the top of the picture as shown (below a camera), clear of the stats panel.
        let origin: CGPoint = layout.displayRect.origin
        let frame: CGRect = layout.topOverlayFrame(size: size, keepOut: statsPanelFrame(in: layout))
        toastLabel.frame = frame.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    /// The stats panel's frame in container coordinates while it shows, for the overlays that keep clear of it.
    private func statsPanelFrame(in layout: SessionLayout) -> CGRect? {
        guard let stats = statsView, !stats.isHidden else { return nil }
        return stats.frame.offsetBy(dx: layout.displayRect.minX, dy: layout.displayRect.minY)
    }

    // MARK: - SessionControllerDelegate

    func session(_ session: SessionController, didChangeState state: SessionState) {
        #if EXPERIMENTS
        pip?.setLive(state.isConnected && session.picture == .shown)
        #endif
        drawing.stateChanged(state, connection: session.connectionID)
        refreshOverlay()
        if !state.isConnected {
            // A drop in the middle of a drag must not leave the engine thinking a button is held.
            pointer.cancel()
        }
        if case .connected = state, !hasConnectedOnce {
            hasConnectedOnce = true
            // `.connected` = the server accepted the login (ServerInit received); the first frame may
            // still be on its way. That is when the host counts as connected for "上次连接".
            onConnected?()
            #if DEBUG || TESTHOOKS
            if session.endpoint.isDemo && DebugLaunch.selfTest {
                pointer.runDemoSelfTest(perform: { [weak self] (action: ControlAction) in self?.perform(action) })
            }
            #endif
        }
    }

    func session(_ session: SessionController, didUpdate framebuffer: Framebuffer, rects: [RFBRect]) {
        #if EXPERIMENTS
        if let pip {
            pip.framebufferUpdated(framebuffer)
            // No Metal work in the background; the frame is drawn when the app returns.
            if pip.holdsDrawing { return }
        }
        #endif
        showUpdate(framebuffer, rects: rects)
    }

    private func showUpdate(_ framebuffer: Framebuffer, rects: [RFBRect]) {
        framebufferView.update(from: framebuffer, rects: rects)
        if let connection = drawing.frameArrived() {
            framebufferView.whenPictureDrawn { [weak self] in
                self?.pictureDrawn(connection: connection)
            }
        }
        pointer.framebufferUpdated(framebuffer)
    }

    func session(_ session: SessionController, didChangeInputReady ready: Bool) {
        refreshOverlay()
        #if DEBUG || TESTHOOKS
        if ready { pointer.startPerfTapsIfRequested() }
        #endif
    }

    func session(_ session: SessionController, didChangeConnectStep step: ConnectStep) {
        refreshOverlay()
    }

    func session(_ session: SessionController, didChangePicture picture: PictureStatus) {
        #if EXPERIMENTS
        pip?.setLive(session.state.isConnected && picture == .shown)
        #endif
        refreshOverlay()
    }

    func session(_ session: SessionController, didCapturePreview preview: DesktopPreview) {
        onPreview?(preview)
    }

    func session(_ session: SessionController, didResizeToWidth width: Int, height: Int) {
        if pointer.setRemoteSize(CGSize(width: CGFloat(width), height: CGFloat(height))) {
            view.setNeedsLayout()
        }
    }

    func session(_ session: SessionController, didChangeCursor cursor: RFBCursor) {
        pointer.cursorChanged(cursor)
    }

    func sessionDidRingBell(_ session: SessionController) {
        notificationFeedback.notificationOccurred(.warning)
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

    func session(_ session: SessionController, didChangeSound status: SoundStatus) {
        switch status {
        case .playing:
            startSoundOutput()
        case .limited(.tooMany):
            stopSoundOutput()
            showToast("最近声音开得太频繁，这次没有声音，几分钟后重新连接会恢复")
        case .limited(.quickReconnect):
            stopSoundOutput()
            showToast("刚断开不久，这次没有声音，稍后重新连接会恢复")
        case .stalled:
            stopSoundOutput()
            showToast("Mac 迟迟没有响应声音，已不带声音重新连接")
        default:
            stopSoundOutput()
        }
    }

    private func startSoundOutput() {
        guard let soundPlayer, !soundPlayer.isPlaying, AudioSessionOwner.shared.claim(.macSound) else { return }
        do {
            try soundPlayer.start()
        } catch {
            AudioSessionOwner.shared.release(.macSound)
        }
    }

    private func stopSoundOutput() {
        guard let soundPlayer, soundPlayer.isPlaying else { return }
        soundPlayer.stop()
        AudioSessionOwner.shared.release(.macSound)
    }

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
    var scriptPointer: GestureScriptPointer { pointer }
    var scriptInputReady: Bool { session.isInputReady }
    var scriptInputIdle: Bool { session.isInputReady && session.pacer.pendingCount == 0 }

    func scriptAnchor(_ name: String) -> CGPoint? {
        guard let layout = currentLayout else { return nil }
        func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        if name == "desktop" {
            return layout.visiblePicture.isEmpty ? nil : center(layout.visiblePicture)
        }
        if name == "touchpad" {
            return layout.trackpadAnchor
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

    func scriptMarker(_ text: String) {
        session.sendTestMarker(text)
    }
}
#endif
