import Foundation
import CoreGraphics
import os
import RFBCore
import RFBMedia
import RFBMockServer
import DuoVNCKit

/// Receives session callbacks on the main actor.
@MainActor
public protocol SessionControllerDelegate: AnyObject {
    func session(_ session: SessionController, didChangeState state: SessionState)
    /// After a FramebufferUpdate was decoded into `framebuffer` (which changes object on reconnect).
    func session(_ session: SessionController, didUpdate framebuffer: Framebuffer, rects: [RFBRect])
    /// The remote screen size, on connect and on DesktopSize.
    func session(_ session: SessionController, didResizeToWidth width: Int, height: Int)
    func session(_ session: SessionController, didChangeCursor cursor: RFBCursor)
    func sessionDidRingBell(_ session: SessionController)
    func session(_ session: SessionController, didChangeModifiers latch: ModifierLatch)
    /// First connection to a host that presents a key (type 33): show the fingerprint and ask.
    func session(_ session: SessionController, confirmNewHostKey fingerprint: String) async -> Bool
    /// The user trusted a new key; persist `host` (its `knownHostKeySHA256` is set).
    func session(_ session: SessionController, didPinHostKeyFor host: SavedHost)
    /// Input delivery started (true) or is being held (false): the Mac ignores input for a moment
    /// after connecting, so early input waits in a queue. Optional.
    func session(_ session: SessionController, didChangeInputReady ready: Bool)
    /// A connection attempt moved on (see `ConnectStep`). Optional.
    func session(_ session: SessionController, didChangeConnectStep step: ConnectStep)
    /// What the current connection has delivered of the picture changed (see `PictureStatus`). Optional.
    func session(_ session: SessionController, didChangePicture picture: PictureStatus)
    /// A connection that showed a real picture is ending (closed, suspended for the background, or
    /// lost): its last picture, shrunk. Only while `capturesPreview` is on. Optional.
    func session(_ session: SessionController, didCapturePreview preview: DesktopPreview)
    /// The Mac's sound changed state (see `SessionController.soundEnabled`). Optional.
    func session(_ session: SessionController, didChangeSound status: SoundStatus)
}

public extension SessionControllerDelegate {
    func session(_ session: SessionController, didChangeInputReady ready: Bool) {}
    func session(_ session: SessionController, didChangeConnectStep step: ConnectStep) {}
    func session(_ session: SessionController, didChangePicture picture: PictureStatus) {}
    func session(_ session: SessionController, didCapturePreview preview: DesktopPreview) {}
    func session(_ session: SessionController, didChangeSound status: SoundStatus) {}
}

/// One remote-desktop session: connection lifecycle, automatic reconnect, host-key trust, and input.
///
/// Runs on the main actor; the RFB client does its I/O on its own tasks. Every connection attempt has
/// a generation number, and callbacks from an older attempt are ignored, so suspend/resume/retry can
/// never mix two connections. Text passed to `typeEntry` (passwords, dictation) is only turned into key
/// events; it is never logged, stored, or sent as clipboard text.
@MainActor
public final class SessionController {
    public let endpoint: SessionEndpoint
    /// The saved host (remote endpoints), updated when a host key gets pinned.
    public private(set) var host: SavedHost?
    public weak var delegate: SessionControllerDelegate?

    public private(set) var state: SessionState = .idle {
        didSet {
            if state != oldValue { delegate?.session(self, didChangeState: state) }
        }
    }
    public private(set) var serverInfo: ServerInfo?
    /// Progress of the current attempt while `state` is `.connecting`; `.reaching` at its start.
    public private(set) var connectStep: ConnectStep = .reaching {
        didSet {
            if connectStep != oldValue { delegate?.session(self, didChangeConnectStep: connectStep) }
        }
    }
    /// What the current connection has delivered of the picture; `.awaiting` at the start of each attempt.
    public private(set) var picture: PictureStatus = .awaiting {
        didSet {
            if picture != oldValue {
                SessionLog.picture.notice("picture \(String(describing: self.picture), privacy: .public) (connection \(self.generation))")
                diagnostics?.record(.picture(connection: generation, status: picture))
                delegate?.session(self, didChangePicture: picture)
            }
        }
    }
    /// How long after ServerInit a connection may go without pixels before the whole picture is
    /// requested again and `picture` turns `.overdue`.
    public var pictureDeadline: TimeInterval = 5
    /// How long a picture may stay all black after it arrived before the session acts: a fresh
    /// connection while `blankReconnectAvailable`, else one more request for the whole picture. Long
    /// enough for a display that is waking up, short against the user's wait.
    public var blankDeadline: TimeInterval = 2
    /// Whether a picture that stays black still gets one fresh connection of its own. macOS Screen
    /// Sharing can hand the first connection after a quiet spell an all-black picture and never send
    /// the real one on that connection, not even for a repeated full request, while a new connection
    /// gets it at once (measured against macOS 27, see docs). One such reconnect per user action
    /// (connect, 重试, return from the background, reload), so a display that really is black (asleep)
    /// does not make the session reconnect over and over.
    public private(set) var blankReconnectAvailable: Bool = true
    /// Whether an ending connection hands its last picture to the delegate as a `DesktopPreview`.
    public var capturesPreview: Bool = false
    /// An owner check for `typeSavedPassword` is under way (a second press is ignored).
    private var isCheckingOwner: Bool = false
    public private(set) var modifiers = ModifierLatch() {
        didSet {
            if modifiers != oldValue { delegate?.session(self, didChangeModifiers: modifiers) }
        }
    }
    public private(set) var reconnectPolicy: ReconnectPolicy
    /// The live client (nil between connections).
    public private(set) var client: RFBClient?
    /// Mac → phone clipboard: copies on the Mac go to `phonePasteboard` (see `startMacClipboardWatching`).
    /// Read when a connection's input opens.
    public var copiesMacClipboardToPhone: Bool = false
    public var phonePasteboard: (any PhonePasteboard)?
    var macClipboardSync = MacClipboardSync()
    /// Try to play the Mac's sound (macOS Screen Sharing with a Mac account login; see
    /// `SessionController+Sound`). Off by default: then the connection is exactly as without sound.
    /// Read at each connection.
    public var soundEnabled: Bool = false
    /// The per-Mac start history that keeps sound from making the Mac's media daemon throttle. Sound
    /// is never tried without it.
    public var soundStarts: SoundStartStore?
    /// Also receives the sound: interleaved stereo Float32 at 48 kHz, 480 frames at a time, on a background
    /// queue (tests; the app plays from `soundBuffer`).
    public var soundOutput: (@Sendable ([Float]) -> Void)?
    /// What the audio output plays from (`SoundPlayer`): filled as packets are decoded, its target
    /// following the measured jitter.
    public let soundBuffer = PlayoutBuffer()
    /// UDP ports the Mac sends audio and video to (fixed by macOS; tests use free ports).
    public var soundPorts: (audio: UInt16, video: UInt16) = (5900, 5901)
    /// How long after a sound offer the Mac may send no picture before the session reconnects without sound.
    public var soundStallLimit: TimeInterval = 45
    public var soundStatus: SoundStatus { sound.status }
    var sound = SoundSessionState()
    var soundClock: () -> Date = Date.init
    let inProcessSoundID = UUID()
    /// Performance numbers for the stats overlay; nil, and nothing is recorded, unless turned on with
    /// `setStatsEnabled`. Survives reconnects.
    public private(set) var stats: SessionStatsRecorder?
    /// Where the picture's life cycle is written for later inspection on the device (connections,
    /// updates, requests, status changes); nil records nothing.
    public var diagnostics: DiagnosticsLog? {
        didSet { client?.setUpdateObserver(updateObserver(for: client, connection: generation)) }
    }

    private var generation = 0
    /// `.framebufferUpdated` events of the current connection so far, and those that carried pixels.
    private var updatesReceived = 0
    private var pixelUpdatesReceived = 0
    /// Identifies the current connection attempt; it changes whenever one starts or is cancelled, and
    /// callbacks of an older one are ignored (the screen's `PictureDrawing` follows it too).
    public var connectionID: Int { generation }
    private var connectTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var hostKeyEvent: HostKeyEvent?
    private var inProcessServer: MockRFBServer?
    private var warmupElapsed = false
    private var warmupTask: Task<Void, Never>?
    private var pictureTask: Task<Void, Never>?
    private var blankTask: Task<Void, Never>?

    /// How long after ServerInit input is held back. macOS Screen Sharing silently drops clicks and
    /// keys sent during roughly the first 2 seconds of a session (measured on macOS 27.0.1), so the
    /// default for a remote Mac is 2.5 s; the in-process demo server needs none.
    public var inputWarmup: TimeInterval
    /// Orders, spaces and (until the warm-up is over and a frame arrived) holds all input.
    public private(set) lazy var pacer: InputPacer = InputPacer { [weak self] input in
        self?.deliver(input)
    }
    /// True once input is actually being delivered to the server.
    public var isInputReady: Bool { pacer.isOpen }
    /// View-only mode: while true no pointer, wheel, key or clipboard input leaves the controller;
    /// frames keep arriving. Survives reconnects; a new controller starts unlocked.
    public private(set) var isInputLocked: Bool = false
    /// What the current connection holds down (buttons, keys, which hardware key sent what): released
    /// when locking and before the connection is closed on purpose, forgotten when it ends.
    private var held = HeldInput()
    /// How long closing on purpose waits for the releases to be written before it closes anyway.
    public var releaseTimeout: TimeInterval = 1

    /// Pixel format asked of the server (画质: 完整 or 省流量). Read when a connection starts, so set it
    /// before `start()`; a change takes effect with the next connection.
    public var pixelFormat: WirePixelFormat = .bgrx8888

    public init(endpoint: SessionEndpoint, reconnectPolicy: ReconnectPolicy = ReconnectPolicy()) {
        self.endpoint = endpoint
        self.reconnectPolicy = reconnectPolicy
        if case .remote(let host, _) = endpoint {
            self.host = host
            self.inputWarmup = 2.5
        } else {
            self.inputWarmup = 0
        }
    }

    deinit {
        connectTask?.cancel()
        retryTask?.cancel()
        client?.disconnect()
    }

    // MARK: - Lifecycle

    /// Starts the first connection. Does nothing unless idle.
    public func start() {
        guard case .idle = state else { return }
        connect(cause: .start)
    }

    /// User-initiated retry from any state except closed: resets the backoff and the host-key event.
    public func retryNow() {
        if case .closed = state { return }
        reconnectPolicy.reset()
        hostKeyEvent = nil
        connect(cause: .retry)
    }

    /// App went to the background: drop the connection on purpose (the last frame stays on screen).
    public func suspend() {
        switch state {
        case .connecting, .connected, .waitingToReconnect:
            invalidate(ending: .suspended)
            state = .suspended
        default:
            break
        }
    }

    /// App returned to the foreground: reconnect if suspended or waiting/failed for a transient reason.
    public func resume() {
        switch state {
        case .suspended, .waitingToReconnect:
            reconnectPolicy.reset()
            connect(cause: .resume)
        case .failed(let f) where f.kind == .transient:
            reconnectPolicy.reset()
            connect(cause: .resume)
        default:
            break
        }
    }

    /// The network path became usable again: retry at once instead of waiting for the backoff.
    public func networkBecameAvailable() {
        switch state {
        case .waitingToReconnect:
            connect(cause: .network)
        case .failed(let f) where f.kind == .transient:
            reconnectPolicy.reset()
            connect(cause: .network)
        default:
            break
        }
    }

    /// Ends the session for good.
    public func close() {
        invalidate(ending: .closed)
        modifiers.reset()
        state = .closed
    }

    /// Cancels timers and the current connection; stale callbacks are ignored afterwards. Whatever the
    /// connection still holds down on the Mac is released first (see `closeReleasingHeld`).
    private func invalidate(ending cause: PictureEvent.EndCause) {
        if client != nil { recordEnd(cause) }
        soundConnectionEnded()
        generation &+= 1
        retryTask?.cancel()
        retryTask = nil
        connectTask?.cancel()
        connectTask = nil
        pictureTask?.cancel()
        pictureTask = nil
        blankTask?.cancel()
        blankTask = nil
        if let client {
            // Updates still in flight belong to a connection that is over: keep them out of the stats
            // and the diagnostics.
            client.setUpdateObserver(nil)
            capturePreview(of: client)
            closeReleasingHeld(client)
        }
        client = nil
        closeInputGate()
    }

    private func recordEnd(_ cause: PictureEvent.EndCause) {
        diagnostics?.record(.ended(connection: generation, cause: cause, updates: updatesReceived,
                                   pixelUpdates: pixelUpdatesReceived))
    }

    /// Hands the ending connection's picture to the delegate when previews are wanted and the
    /// connection showed a real picture: `picture` is `.shown` and the screen is not black right now
    /// (a display that went to sleep since).
    private func capturePreview(of client: RFBClient) {
        guard capturesPreview, picture == .shown, !client.framebuffer.looksBlack(),
              let preview = DesktopPreview(framebuffer: client.framebuffer) else { return }
        delegate?.session(self, didCapturePreview: preview)
    }

    /// Closes `client`, first letting go of what it holds down on the Mac (a dragging button, keys).
    ///
    /// The releases go straight to the client, not through the pacer, whose queue is dropped right
    /// after; they keep the pacer's spacing (`buttonChangeInterval` before the button release,
    /// `keyInterval` before each key release) and the connection is closed only once they are written,
    /// or after `releaseTimeout`. Nothing is released while input was never delivered (the gate was
    /// closed, so the Mac holds nothing).
    private func closeReleasingHeld(_ client: RFBClient) {
        let releases: [PacedInput] = pacer.isOpen && state.isConnected ? held.delivered.releases : []
        held.clear()
        guard !releases.isEmpty else {
            client.disconnect()
            return
        }
        let timing: InputPacer.Timing = pacer.timing
        let timeout: TimeInterval = releaseTimeout
        Task { @MainActor in
            for input in releases {
                let wait: TimeInterval
                switch input {
                case .pointer: wait = timing.buttonChangeInterval
                case .key: wait = timing.keyInterval
                case .scroll: wait = 0
                }
                try? await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1_000_000_000))
                Self.send(input, via: client)
            }
            await client.disconnect(afterSendingWithin: timeout)
        }
    }

    /// Stops input delivery and drops whatever is still queued, so input meant for one connection
    /// (a password, a click) is never replayed into the next one.
    private func closeInputGate() {
        warmupTask?.cancel()
        warmupTask = nil
        warmupElapsed = false
        let wasOpen = pacer.isOpen
        pacer.reset()
        held.clear()
        if wasOpen { delegate?.session(self, didChangeInputReady: false) }
    }

    /// The current connection has delivered pixels (input waits for them, see `inputWarmup`).
    private var hasPixels: Bool { picture == .shown || picture == .blank }

    private func openInputGateIfReady(generation gen: Int) {
        guard gen == generation, state.isConnected, hasPixels, warmupElapsed, !pacer.isOpen else { return }
        pacer.isOpen = true
        delegate?.session(self, didChangeInputReady: true)
        startMacClipboardWatching()
        startSoundIfReady(generation: gen)
    }

    private func deliver(_ input: PacedInput) {
        guard let client, state.isConnected else { return }
        held.delivered.record(input)
        Self.send(input, via: client)
        stats?.inputSent(input, at: PerfClock.now())
    }

    /// Turns the stats overlay's recording on (a fresh `stats`) or off (`stats` becomes nil).
    public func setStatsEnabled(_ enabled: Bool) {
        guard enabled != (stats != nil) else { return }
        stats = enabled ? SessionStatsRecorder() : nil
        client?.setUpdateObserver(updateObserver(for: client, connection: generation))
    }

    /// What watches `client`'s updates as they are decoded: the stats overlay and the diagnostics.
    private func updateObserver(for client: RFBClient?, connection: Int) -> (@Sendable (RFBUpdateTiming) -> Void)? {
        let stats = self.stats, diagnostics = self.diagnostics
        guard stats != nil || diagnostics != nil, let framebuffer = client?.framebuffer else { return nil }
        return { timing in
            stats?.record(timing, connection: connection)
            if let diagnostics {
                let size = framebuffer.size
                diagnostics.record(.update(connection: connection, sequence: timing.sequence, pixels: timing.pixels,
                                           screen: size.width * size.height, nextFull: timing.followedByFullRequest))
            }
        }
    }

    /// The stats overlay's numbers now; nil while recording is off.
    public func statsSummary() -> SessionStats.Summary? {
        guard let stats else { return nil }
        let size = client?.framebuffer.size ?? (width: 0, height: 0)
        var summary = stats.summary(now: PerfClock.now(), remoteWidth: size.width, remoteHeight: size.height)
        summary.pixelFormat = client?.configuration.pixelFormat ?? pixelFormat
        return summary
    }

    private static func send(_ input: PacedInput, via client: RFBClient) {
        let signposter: OSSignposter = PerfSignposts.input
        switch input {
        case .key(let keysym, let down):
            signposter.emitEvent(PerfSignposts.sent, "key")
            client.sendKey(keysym: keysym, down: down)
        case .pointer(let x, let y, let buttons):
            signposter.emitEvent(PerfSignposts.sent, "pointer buttons=\(buttons)")
            client.sendPointer(x: x, y: y, buttons: RFBButtonMask(rawValue: buttons))
        case .scroll(let x, let y, let dx, let dy, let buttons):
            signposter.emitEvent(PerfSignposts.sent, "scroll")
            client.sendScroll(x: x, y: y, deltaX: dx, deltaY: dy, buttons: RFBButtonMask(rawValue: buttons))
        }
    }

    private func connect(cause: PictureEvent.ConnectCause) {
        if cause != .blankPicture && cause != .backoff { blankReconnectAvailable = true }
        invalidate(ending: .replaced)
        let gen = generation
        updatesReceived = 0
        pixelUpdatesReceived = 0
        hostKeyEvent = nil
        connectStep = .reaching
        picture = .awaiting
        state = .connecting(attempt: reconnectPolicy.attempts)
        diagnostics?.record(.connecting(connection: gen, attempt: reconnectPolicy.attempts, cause: cause))

        let greeted: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.serverGreeted(generation: gen) }
        }
        let newClient: RFBClient
        switch endpoint {
        case .remote(_, let credential):
            let h = host ?? SavedHost(displayName: "", host: "")
            var cfg = RFBClientConfiguration.standard(host: h.host, port: h.port, credential: credential,
                                                      hostKeyVerifier: makeVerifier(generation: gen))
            cfg.greetingObserver = greeted
            cfg.pixelFormat = pixelFormat
            cfg.appleEncryptedSession = soundWanted()
            newClient = RFBClient(configuration: cfg)
        case .inProcess(let mockConfiguration, let credential):
            let server: MockRFBServer
            if let existing = inProcessServer {
                server = existing
            } else {
                server = MockRFBServer(configuration: mockConfiguration)
                inProcessServer = server
            }
            let (serverEnd, clientEnd) = PipeByteStream.makePair()
            Task.detached {
                await server.serve(stream: serverEnd)
            }
            var cfg = RFBClientConfiguration.standard(host: "demo", credential: credential)
            cfg.greetingObserver = greeted
            cfg.pixelFormat = pixelFormat
            cfg.appleEncryptedSession = soundWanted()
            newClient = RFBClient(configuration: cfg, stream: clientEnd)
        }
        newClient.setUpdateObserver(updateObserver(for: newClient, connection: gen))
        client = newClient

        connectTask = Task { [weak self] in
            let info: ServerInfo
            do {
                info = try await newClient.connect()
            } catch {
                self?.connectionEnded(RFBClient.describe(error), generation: gen)
                return
            }
            guard let accepted = self?.didConnect(info, generation: gen), accepted else {
                newClient.disconnect()
                return
            }
            for await event in newClient.events {
                guard let me = self else {
                    newClient.disconnect()
                    return
                }
                me.handle(event, from: newClient, generation: gen)
            }
        }
    }

    private func serverGreeted(generation gen: Int) {
        guard gen == generation, case .connecting = state else { return }
        connectStep = .loggingIn
    }

    private func didConnect(_ info: ServerInfo, generation gen: Int) -> Bool {
        guard gen == generation else { return false }
        serverInfo = info
        diagnostics?.record(.connected(connection: gen, width: info.width, height: info.height))
        state = .connected(info)
        delegate?.session(self, didResizeToWidth: info.width, height: info.height)
        warmupTask?.cancel()
        let warmup = max(0, inputWarmup)
        if warmup == 0 {
            warmupElapsed = true
        } else {
            warmupElapsed = false
            warmupTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(warmup * 1_000_000_000))
                if Task.isCancelled { return }
                guard let me = self, gen == me.generation else { return }
                me.warmupElapsed = true
                me.openInputGateIfReady(generation: gen)
            }
        }
        let deadline = max(0, pictureDeadline)
        pictureTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
            if Task.isCancelled { return }
            self?.pictureDeadlinePassed(generation: gen)
        }
        return true
    }

    /// No pixels in time: ask for the whole picture again (a server that answered the first request
    /// without pixels sends it now).
    private func pictureDeadlinePassed(generation gen: Int) {
        guard gen == generation, state.isConnected, picture == .awaiting else { return }
        SessionLog.picture.notice("no pixels after \(self.pictureDeadline, format: .fixed(precision: 1)) s; requesting the whole picture again")
        picture = .overdue
        diagnostics?.record(.requested(connection: gen, cause: .deadline))
        client?.requestFullUpdate()
    }

    /// The picture turned all black: give it `blankDeadline` to come alive.
    private func startBlankDeadline(generation gen: Int) {
        guard blankTask == nil else { return }
        let deadline = max(0, blankDeadline)
        blankTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
            if Task.isCancelled { return }
            self?.blankDeadlinePassed(generation: gen)
        }
    }

    /// Still all black: a fresh connection once (see `blankReconnectAvailable`), else ask this one for
    /// the whole picture again (a display that woke up since sends its picture).
    private func blankDeadlinePassed(generation gen: Int) {
        guard gen == generation, state.isConnected, picture == .blank else { return }
        if blankReconnectAvailable {
            SessionLog.picture.notice("picture still black after \(self.blankDeadline, format: .fixed(precision: 1)) s; opening a fresh connection")
            blankReconnectAvailable = false
            connect(cause: .blankPicture)
        } else {
            SessionLog.picture.notice("picture still black after \(self.blankDeadline, format: .fixed(precision: 1)) s; requesting the whole picture again")
            diagnostics?.record(.requested(connection: gen, cause: .deadline))
            client?.requestFullUpdate()
        }
    }

    private func handle(_ event: RFBEvent, from source: RFBClient, generation gen: Int) {
        guard gen == generation else { return }
        switch event {
        case .framebufferUpdated(let rects):
            // The n-th event is the client's update with sequence n (`RFBUpdateTiming.sequence`).
            updatesReceived += 1
            soundNotePicture()
            stats?.handedToScreen(SessionStats.UpdateID(connection: gen, sequence: updatesReceived))
            // Only pixels make a picture; a cursor-only update leaves the framebuffer as it was.
            guard !rects.isEmpty else { return }
            pixelUpdatesReceived += 1
            let first = !hasPixels
            if picture != .shown {
                picture = source.framebuffer.looksBlack() ? .blank : .shown
                if picture == .blank { startBlankDeadline(generation: gen) }
            }
            if first {
                // Only a session that actually delivered a frame counts as a success for the backoff,
                // so a server that accepts and drops at once does not retry at full speed forever.
                reconnectPolicy.reset()
                openInputGateIfReady(generation: gen)
            }
            delegate?.session(self, didUpdate: source.framebuffer, rects: rects)
        case .desktopResized(let w, let h):
            delegate?.session(self, didResizeToWidth: w, height: h)
        case .cursorChanged(let c):
            delegate?.session(self, didChangeCursor: c)
        case .bell:
            delegate?.sessionDidRingBell(self)
        case .clipboard(let text):
            macClipboardArrived(text, on: source)
        case .macClipboardChanged:
            macClipboardChanged(on: source)
        case .appleMedia(let payload):
            soundMediaMessage(payload, generation: gen)
        case .closed(let error):
            // nil = closed by us; that path already moved the state on.
            if let error { connectionEnded(error, generation: gen) }
        }
    }

    private func connectionEnded(_ error: RFBError, generation gen: Int) {
        guard gen == generation else { return }
        soundConnectionEnded()
        soundConnectionFailed(error, hadPicture: hasPixels)
        let lost = SessionErrorDescription.describe(error, hostKeyEvent: hostKeyEvent).kind == .transient
        recordEnd(lost ? .lost : .failed)
        if let client { capturePreview(of: client) }
        client?.disconnect()
        client = nil
        connectTask = nil
        closeInputGate()
        let failure = SessionErrorDescription.describe(error, hostKeyEvent: hostKeyEvent)
        if let delay = reconnectPolicy.nextDelay(after: failure.kind) {
            state = .waitingToReconnect(attempt: reconnectPolicy.attempts, delay: delay, reason: failure.message)
            retryTask = Task { [weak self] in
                let nanos = UInt64(max(0, delay) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                if Task.isCancelled { return }
                self?.retryAfterDelay(generation: gen)
            }
        } else {
            state = .failed(failure.afterReconnectsGaveUp())
        }
    }

    /// The Mac stopped sending pictures after a sound offer (see `soundStallLimit`): a fresh connection,
    /// without sound.
    func reconnectAfterSoundStall() {
        connect(cause: .soundStalled)
    }

    /// Input is being delivered on the current connection.
    var inputReady: Bool { pacer.isOpen }

    private func retryAfterDelay(generation gen: Int) {
        guard gen == generation, case .waitingToReconnect = state else { return }
        connect(cause: .backoff)
    }

    // MARK: - Host key (TOFU)

    private func makeVerifier(generation gen: Int) -> @Sendable (Data) async -> Bool {
        return { [weak self] publicKeyDER in
            guard let controller = self else { return false }
            return await controller.verifyHostKey(publicKeyDER, generation: gen)
        }
    }

    /// Checks a presented type 33 key against the pinned fingerprint; asks the delegate on first use.
    func verifyHostKey(_ publicKeyDER: Data, generation gen: Int) async -> Bool {
        guard gen == generation, let current = host else { return false }
        let fingerprint = AppleRSASecurityHandler.sha256Fingerprint(of: publicKeyDER)
        switch HostKeyTrust.evaluate(pinned: current.knownHostKeySHA256, presented: fingerprint) {
        case .trusted:
            return true
        case .mismatch:
            hostKeyEvent = .mismatch(presented: fingerprint)
            return false
        case .firstUse:
            guard let delegate else {
                hostKeyEvent = .declined
                return false
            }
            let accepted = await delegate.session(self, confirmNewHostKey: fingerprint)
            guard accepted, var updated = host else {
                if gen == generation { hostKeyEvent = .declined }
                return false
            }
            // The user approved this exact fingerprint: pin it even if the attempt that asked is
            // gone (the Mac timed out while the alert was open), so the retry does not ask again.
            if updated.knownHostKeySHA256 == nil {
                updated.knownHostKeySHA256 = fingerprint
                host = updated
                delegate.session(self, didPinHostKeyFor: updated)
            }
            return gen == generation && updated.knownHostKeySHA256 == fingerprint
        }
    }

    // MARK: - Input

    /// Locks or unlocks input (view-only mode). Locking first releases whatever is still held: a mouse
    /// button (pointer event with no buttons at the last position), keys queued down without their
    /// release, and latched modifiers; those releases are still delivered, nothing queued after them is.
    public func setInputLocked(_ locked: Bool) {
        guard locked != isInputLocked else { return }
        if locked {
            for release in held.queued.releases { enqueue(release) }
            held.forgetHardwareKeys()
            resetModifiers()
        }
        isInputLocked = locked
    }

    /// The single gate every input passes on its way to the pacer: nothing gets through while locked.
    private func enqueue(_ input: PacedInput) {
        guard !isInputLocked else { return }
        held.queued.record(input)
        pacer.enqueue(input)
    }

    /// Sends the network actions (`.sendPointer`, `.sendScroll`, `.sendKeys`) of a `PointerEngine`
    /// result; the UI handles the others. Dropped while not connected or locked; held in order until
    /// input is ready.
    public func apply(_ actions: [PointerAction]) {
        guard client != nil, state.isConnected else { return }
        for action in actions {
            switch action {
            case .sendPointer(let x, let y, let buttons):
                enqueue(.pointer(x: x, y: y, buttons: buttons.rawValue))
            case .sendScroll(let x, let y, let dx, let dy, let buttons):
                enqueue(.scroll(x: x, y: y, deltaX: dx, deltaY: dy, buttons: buttons.rawValue))
            case .sendKeys(let combo):
                send(combo.keyEvents)
            case .viewportChanged, .loupe, .feedback:
                break
            }
        }
    }

    /// Types text (soft keyboard), one keypress per character, each wrapped with the latched modifiers.
    public func typeText(_ text: String) {
        guard state.isConnected, !isInputLocked else { return }
        var latch = modifiers
        for group in KeyMapper.keystrokeGroups(for: text) {
            send(latch.wrap(group))
        }
        modifiers = latch
    }

    /// Types the text of an entry sheet (password, one-time code, dictation) as it is, without latched
    /// modifiers: one keypress per character, line breaks as Return, optionally followed by Return.
    /// Returns false (and sends nothing) when not connected or locked. The text is never logged.
    @discardableResult
    public func typeEntry(_ text: String, thenReturn: Bool) -> Bool {
        guard state.isConnected, client != nil, !isInputLocked else { return false }
        send(KeyMapper.keystrokes(for: text))
        if thenReturn { send(KeyMapper.keystroke(for: .returnKey)) }
        return true
    }

    /// The 密码 key: after the phone's owner confirms (Face ID or the device passcode), types the Mac
    /// account password this session logged in with, then Return, through `typeEntry`. Nothing is
    /// asked while nothing could be sent; nothing is sent unless the check confirms. The password is
    /// read only after the check and never logged.
    public func typeSavedPassword(macName: String, authenticator: OwnerAuthenticator) async -> SavedPasswordResult {
        guard SavedPassword.loginPassword(of: endpoint) != nil else { return .manualEntry }
        guard state.isConnected, client != nil, !isInputLocked else { return .notSent }
        guard !isCheckingOwner else { return .notConfirmed }
        isCheckingOwner = true
        let check: OwnerCheck = await authenticator.checkOwner(reason: SavedPassword.reason(macName: macName))
        isCheckingOwner = false
        switch check {
        case .refused: return .notConfirmed
        case .unavailable: return .manualEntry
        case .confirmed: break
        }
        // The connection may have ended or been locked while the prompt was up: typeEntry checks again.
        guard let password = SavedPassword.loginPassword(of: endpoint),
              typeEntry(password, thenReturn: true) else { return .notSent }
        return .typed
    }

    /// Presses a special key, wrapped with the latched modifiers.
    public func press(_ key: SpecialKey) {
        guard state.isConnected, !isInputLocked else { return }
        var latch = modifiers
        send(latch.wrap(KeyMapper.keystroke(for: key)))
        modifiers = latch
    }

    /// Sends key events as they are (hardware keyboard: modifiers arrive as their own events).
    public func sendKeyEvents(_ events: [KeyEvent]) {
        guard state.isConnected else { return }
        send(events)
    }

    /// A hardware key went down and sends `keysyms`. Remembered under its HID `usage`, so that its
    /// release sends the same keysyms, and released when the session locks or closes. Returns false
    /// (nothing sent) while not connected or locked.
    @discardableResult
    public func hardwareKeyDown(usage: Int, keysyms: [UInt32]) -> Bool {
        guard state.isConnected, client != nil, !isInputLocked, !keysyms.isEmpty else { return false }
        held.hardwareKeyDown(usage: usage, keysyms: keysyms)
        send(keysyms.map { KeyEvent(keysym: $0, down: true) })
        return true
    }

    /// A hardware key went up: releases what its press sent. Returns false when its press was not
    /// sent (or was already released by a lock or the end of the connection).
    @discardableResult
    public func hardwareKeyUp(usage: Int) -> Bool {
        guard let keysyms = held.hardwareKeyUp(usage: usage) else { return false }
        send(keysyms.reversed().map { KeyEvent(keysym: $0, down: false) })
        return true
    }

    /// Whether the hardware key `usage` is held down on the Mac.
    public func isHardwareKeyDown(usage: Int) -> Bool {
        held.hardwareKeys[usage] != nil
    }

    /// Toolbar modifier tap: off → one-shot → locked → off.
    public func tapModifier(_ key: ModifierKey) {
        guard !isInputLocked else { return }
        var latch = modifiers
        latch.tap(key)
        modifiers = latch
    }

    public func resetModifiers() {
        var latch = modifiers
        latch.reset()
        modifiers = latch
    }

    /// Test marker (gesture scripts): clipboard text (ClientCutText) that delimits scenarios on the
    /// wire. Goes straight to the client, also while locked, since it is not user input.
    public func sendTestMarker(_ text: String) {
        guard state.isConnected else { return }
        client?.sendClipboard(text)
    }

    /// The user asked for the picture again (tapping the black-picture hint). A picture that is black
    /// or missing gets a fresh connection, because the server that sent it may not send the real one
    /// on this connection (see `blankReconnectAvailable`); a shown picture is asked for whole again.
    public func reloadPicture() {
        guard state.isConnected else { return }
        switch picture {
        case .blank, .awaiting, .overdue:
            connect(cause: .reload)
        case .shown:
            diagnostics?.record(.requested(connection: generation, cause: .reload))
            client?.requestFullUpdate()
        }
    }

    private func send(_ events: [KeyEvent]) {
        guard client != nil else { return }
        for e in events { enqueue(.key(keysym: e.keysym, down: e.down)) }
    }
}

extension RFBClient {
    /// Any error from `connect()` as an `RFBError`.
    static func describe(_ error: Error) -> RFBError {
        if let e = error as? RFBError { return e }
        if error is CancellationError { return .connectionClosed }
        return .connectionFailed(String(describing: error))
    }
}

// MARK: - Test hooks

extension SessionController {
    var testInProcessServer: MockRFBServer? { inProcessServer }
    var testGeneration: Int { generation }
    var testHostKeyEvent: HostKeyEvent? { hostKeyEvent }
}
