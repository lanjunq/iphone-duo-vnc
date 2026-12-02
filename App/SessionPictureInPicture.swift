// Experiment (spec/picture-in-picture.md): only in builds with EXPERIMENTS (Debug, Profile, Experimental).
#if EXPERIMENTS
import AVFoundation
import AVKit
import Accelerate
import CoreMedia
import CoreVideo
import UIKit
import os
import RFBCore
import DuoVNCSession

/// Experiment (设置 > 试验：切到后台时画中画, off by default): mirrors the session's picture into a
/// system Picture in Picture window when the app goes to the background, and keeps the connection
/// open while that window is up.
///
/// How: an `AVSampleBufferDisplayLayer` sits behind the Metal view (same frame, covered by it) and is
/// fed scaled-down copies of the framebuffer as `CMSampleBuffer`s marked "display immediately". An
/// `AVPictureInPictureController` with a sample-buffer content source and
/// `canStartPictureInPictureAutomaticallyFromInline` turns that layer into the floating window when the
/// app leaves the foreground. PiP needs an active `.playback` audio session and the `audio` background
/// mode; no sound is ever played (`.mixWithOthers`, so other apps' audio is not interrupted).
///
/// The session screen talks to this class only; everything PiP-specific lives in this file.
@MainActor
final class SessionPictureInPicture: NSObject {
    nonisolated static let log: Logger = Logger(subsystem: "com.lanjunq.duovnc", category: "PiP")

    /// Longest edge, in pixels, of the frames fed to PiP. The window on a phone is at most a few hundred
    /// points wide (about 1200 px at 3x), so a 4K desktop is scaled down before it is handed over.
    nonisolated static let maxFeedEdge: Int = 1280
    /// Seconds between frames while the app is in the foreground: only keeps the layer primed so the
    /// window has a picture the instant PiP starts.
    static let foregroundInterval: TimeInterval = 1.0
    /// Seconds between frames while the PiP window is up (at most 5 frames a second, and only when the
    /// picture changed).
    static let pipInterval: TimeInterval = 0.2
    /// How long after entering the background the connection is kept waiting for PiP to start before
    /// the normal background rule (disconnect) applies.
    static let startGrace: TimeInterval = 2.0

    /// True when the device can show PiP at all (false in the iOS Simulator).
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    /// Debug and Profile only, for the simulator (which has no PiP): `DUOVNC_PIP_SIMULATE=1`
    /// (`DebugLaunch.pipSimulate`) shows the source layer as a small window in the corner and acts as if
    /// PiP started whenever the app goes to the background, so the feed and the kept-open session can be
    /// watched without a phone.
    static var simulates: Bool {
        #if DEBUG || TESTHOOKS
        return DebugLaunch.pipSimulate
        #else
        return false
        #endif
    }
    /// Seconds between lines of the unified-log heartbeat, and between the diagnostics file's.
    static let heartbeatLogInterval: Int = 10
    static let heartbeatDiagnosticsInterval: Int = 60
    private var simulated: Bool = false
    private var heartbeat: Task<Void, Never>?
    /// PiP can be used here: a real controller, or the simulator stand-in.
    private var available: Bool { controller != nil || simulated }

    private let hostView: SampleBufferHostView = SampleBufferHostView(frame: .zero)
    private var controller: AVPictureInPictureController?
    private let feeder: FrameFeeder
    private var live: Bool = false
    private var audioActive: Bool = false
    /// The user pressed pause in the window: the picture freezes (the connection stays).
    private var paused: Bool = false

    /// PiP is starting or showing.
    private(set) var isActive: Bool = false
    /// The app is in the background and the session is being kept open for PiP.
    private(set) var isHoldingSession: Bool = false
    /// Called once when a kept session should be dropped after all (PiP did not start, failed, or the
    /// user closed the window while the app is still in the background).
    private var giveUp: (() -> Void)?
    private var graceTask: Task<Void, Never>?
    private var restoring: Bool = false
    /// When the session started being kept in the background (system uptime).
    private var holdStarted: TimeInterval?

    private func record(_ event: PictureEvent.PiPEvent) {
        DiagnosticsLog.app.record(.pip(event))
    }

    /// The last framebuffer delivered while the session screen was not drawing (see `holdsDrawing`).
    private(set) var pendingFramebuffer: Framebuffer?

    override init() {
        feeder = FrameFeeder(layer: hostView.displayLayer)
        super.init()
    }

    // MARK: - Session screen hooks

    /// Puts the hidden source layer behind `view`'s subviews, filling it.
    func install(in view: UIView) {
        hostView.frame = view.bounds
        hostView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hostView.isUserInteractionEnabled = false
        view.insertSubview(hostView, at: 0)
        guard Self.isSupported else {
            Self.log.notice("DuoVNC pip unsupported on this device")
            if Self.simulates {
                simulated = true
                hostView.layer.borderColor = UIColor.systemYellow.cgColor
                hostView.layer.borderWidth = 2
                view.addSubview(hostView)
                hostView.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    hostView.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
                    hostView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
                    hostView.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.4),
                    hostView.heightAnchor.constraint(equalTo: hostView.widthAnchor, multiplier: 10.0 / 16.0),
                ])
                Self.log.notice("DuoVNC pip simulated")
            }
            record(.available(supported: false, simulated: simulated))
            return
        }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: hostView.displayLayer,
                                                                 playbackDelegate: self)
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        pip.requiresLinearPlayback = true
        pip.canStartPictureInPictureAutomaticallyFromInline = false
        controller = pip
        Self.log.notice("DuoVNC pip installed")
        record(.available(supported: true, simulated: false))
    }

    /// The session is connected with a picture (`true`) or not. PiP may start automatically only while live.
    func setLive(_ isLive: Bool) {
        guard isLive != live else { return }
        live = isLive
        if isLive { activateAudio() }
        controller?.canStartPictureInPictureAutomaticallyFromInline = isLive
        Self.log.notice("DuoVNC pip live=\(isLive)")
        if available { record(.armed(isLive)) }
    }

    /// While true the session screen should not touch Metal (the app is in the background with PiP up);
    /// updates go to `pendingFramebuffer` and are drawn on return.
    var holdsDrawing: Bool { isHoldingSession }

    /// Every framebuffer update. Feeds the PiP layer at the current pace.
    func framebufferUpdated(_ framebuffer: Framebuffer) {
        if holdsDrawing { pendingFramebuffer = framebuffer }
        guard available, !paused else { return }
        feeder.submit(framebuffer, interval: isActive ? Self.pipInterval : Self.foregroundInterval)
    }

    /// The app entered the background. Returns true when the session should stay connected for PiP;
    /// `onGiveUp` then runs later if PiP does not come up or is closed while still in the background.
    func appDidEnterBackground(onGiveUp: @escaping () -> Void) -> Bool {
        guard available, live, simulated || controller?.canStartPictureInPictureAutomaticallyFromInline == true else {
            if available { record(.background(kept: false)) } else { record(.fallback(.unsupported)) }
            return false
        }
        record(.background(kept: true))
        isHoldingSession = true
        holdStarted = ProcessInfo.processInfo.systemUptime
        giveUp = onGiveUp
        startHeartbeat()
        if simulated {
            isActive = true
            return true
        }
        if !isActive {
            graceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.startGrace * 1_000_000_000))
                guard let self, !Task.isCancelled, self.isHoldingSession, !self.isActive else { return }
                Self.log.notice("DuoVNC pip did not start within the grace period")
                self.dropSession(.notStarted)
            }
        }
        return true
    }

    /// The app is coming back. Returns the framebuffer held back while not drawing, if any.
    func appWillEnterForeground() -> Framebuffer? {
        graceTask?.cancel()
        graceTask = nil
        if isHoldingSession, let started = holdStarted {
            record(.returned(seconds: Int(ProcessInfo.processInfo.systemUptime - started)))
        }
        holdStarted = nil
        isHoldingSession = false
        giveUp = nil
        heartbeat?.cancel()
        heartbeat = nil
        if simulated { isActive = false }
        if isActive, !restoring { controller?.stopPictureInPicture() }
        let pending: Framebuffer? = pendingFramebuffer
        pendingFramebuffer = nil
        return pending
    }

    /// The session screen is closing for good.
    func stop() {
        graceTask?.cancel()
        giveUp = nil
        isHoldingSession = false
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        if isActive { controller?.stopPictureInPicture() }
        controller = nil
        heartbeat?.cancel()
        feeder.cancel()
        deactivateAudio()
    }

    // MARK: - Private

    /// While the session is kept in the background: a unified-log line every `heartbeatLogInterval`
    /// seconds and a diagnostics line every minute, so both show how long the process really kept
    /// running (the lines stop when the system suspends it).
    private func startHeartbeat() {
        heartbeat?.cancel()
        _ = feeder.takeStats()
        let started: Double = ProcessInfo.processInfo.systemUptime
        heartbeat = Task { @MainActor [weak self] in
            var lastLog: Int = -1
            var lastMinute: Int = 0
            while !Task.isCancelled, let self, self.isHoldingSession {
                let t: Int = Int(ProcessInfo.processInfo.systemUptime - started)
                if t / Self.heartbeatLogInterval != lastLog {
                    lastLog = t / Self.heartbeatLogInterval
                    Self.log.notice("DuoVNC pip holding \(t) s, active=\(self.isActive)")
                }
                let minute: Int = t / Self.heartbeatDiagnosticsInterval
                if minute > lastMinute {
                    lastMinute = minute
                    let stats = self.feeder.takeStats()
                    self.record(.holding(minutes: minute, active: self.isActive, frames: stats.frames,
                                         convertMilliseconds: stats.convertMilliseconds))
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func dropSession(_ reason: PictureEvent.PiPEvent.Fallback) {
        record(.fallback(reason))
        holdStarted = nil
        graceTask?.cancel()
        graceTask = nil
        let action = giveUp
        giveUp = nil
        isHoldingSession = false
        heartbeat?.cancel()
        heartbeat = nil
        action?()
    }

    /// PiP needs an active playback session; mixing keeps other apps' audio playing. Nothing is played.
    private func activateAudio() {
        guard available, !audioActive else { return }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try audio.setActive(true)
            audioActive = true
        } catch {
            Self.log.error("DuoVNC pip audio session failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func deactivateAudio() {
        guard audioActive else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        audioActive = false
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension SessionPictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = true
            restoring = false
            graceTask?.cancel()
            graceTask = nil
            Self.log.notice("DuoVNC pip will start")
            record(.willStart)
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            Self.log.notice("DuoVNC pip started")
            record(.started)
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated {
            Self.log.error("DuoVNC pip failed to start: \(error.localizedDescription, privacy: .public)")
            record(.failedToStart(code: (error as NSError).code))
            isActive = false
            if isHoldingSession { dropSession(.failed) }
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = false
            paused = false
            Self.log.notice("DuoVNC pip stopped (restoring=\(self.restoring))")
            record(.stopped(restoring: restoring))
            // Closed from the window (not "back to the app") while still in the background: the
            // normal background rule applies from here.
            if isHoldingSession, !restoring { dropSession(.closed) }
            restoring = false
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        MainActor.assumeIsolated {
            restoring = true
            Self.log.notice("DuoVNC pip restore")
            record(.restore)
        }
        completionHandler(true)
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension SessionPictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    /// Play / pause in the window: pause freezes the picture, play resumes it.
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        MainActor.assumeIsolated {
            paused = !playing
            Self.log.notice("DuoVNC pip setPlaying \(playing)")
            record(.playing(playing))
            controller.invalidatePlaybackState()
        }
    }

    /// Live content: an infinite duration makes the window show a live UI (no scrubber, no skip).
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { paused }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        Self.log.notice("DuoVNC pip render size \(newRenderSize.width)x\(newRenderSize.height)")
        DiagnosticsLog.app.record(.pip(.renderSize(width: Int(newRenderSize.width), height: Int(newRenderSize.height))))
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    nonisolated func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ controller: AVPictureInPictureController) -> Bool {
        false
    }
}

// MARK: - Source layer

/// A view whose layer is the `AVSampleBufferDisplayLayer` PiP takes its picture from.
private final class SampleBufferHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer {
        // swiftlint:disable:next force_cast
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        displayLayer.videoGravity = .resizeAspect
        backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

// MARK: - Frame conversion

/// Scales the framebuffer into pooled BGRA `CVPixelBuffer`s off the main thread and enqueues them as
/// "display immediately" sample buffers. At most one conversion runs at a time; updates arriving
/// meanwhile are coalesced into the next one, paced by `interval`.
private final class FrameFeeder: @unchecked Sendable {
    private let queue: DispatchQueue = DispatchQueue(label: "com.lanjunq.duovnc.pip-feed", qos: .utility)
    private let renderer: AVSampleBufferVideoRenderer
    private let lock: NSLock = NSLock()
    private var latest: Framebuffer?
    private var latestGeneration: UInt64 = 0
    private var fedGeneration: UInt64 = .max
    private var fedSource: ObjectIdentifier?
    private var scheduled: Bool = false
    private var lastFeed: TimeInterval = 0
    private var cancelled: Bool = false
    private var pool: CVPixelBufferPool?
    private var poolSize: (width: Int, height: Int) = (0, 0)
    // Cost accounting, logged every 50 frames.
    private var frames: Int = 0
    private var convertSeconds: Double = 0
    /// Time spent scaling, from taking the framebuffer's lock to the end of the scale (no lock wait).
    private var scaleSeconds: Double = 0
    /// Frames and conversion time since the last `takeStats` (under `lock`).
    private var periodFrames: Int = 0
    private var periodSeconds: Double = 0

    /// Frames fed and their mean conversion time (ms) since the last call.
    func takeStats() -> (frames: Int, convertMilliseconds: Int) {
        lock.withLock {
            let result = (periodFrames, periodFrames > 0 ? Int((periodSeconds / Double(periodFrames) * 1000).rounded()) : 0)
            periodFrames = 0
            periodSeconds = 0
            return result
        }
    }

    init(layer: AVSampleBufferDisplayLayer) {
        renderer = layer.sampleBufferRenderer
    }

    func submit(_ framebuffer: Framebuffer, interval: TimeInterval) {
        lock.lock()
        latest = framebuffer
        latestGeneration = framebuffer.generation
        let schedule: Bool = !scheduled && !cancelled
        if schedule { scheduled = true }
        let wait: TimeInterval = max(0, lastFeed + interval - ProcessInfo.processInfo.systemUptime)
        lock.unlock()
        guard schedule else { return }
        queue.asyncAfter(deadline: .now() + wait) { [self] in feed() }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            latest = nil
        }
        renderer.flush()
    }

    private func feed() {
        lock.lock()
        scheduled = false
        let source: Framebuffer? = cancelled ? nil : latest
        let generation: UInt64 = latestGeneration
        lastFeed = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        // A still desktop is not converted again.
        guard let source, generation != fedGeneration || ObjectIdentifier(source) != fedSource else { return }
        let start: Double = CACurrentMediaTime()
        guard let pixelBuffer = scaled(source), let sample = Self.sampleBuffer(for: pixelBuffer) else { return }
        fedGeneration = generation
        fedSource = ObjectIdentifier(source)
        if renderer.requiresFlushToResumeDecoding || renderer.status == .failed {
            // After the screen was locked the layer stops decoding until it is flushed.
            renderer.flush()
        }
        renderer.enqueue(sample)
        let elapsed: Double = CACurrentMediaTime() - start
        frames += 1
        convertSeconds += elapsed
        lock.withLock {
            periodFrames += 1
            periodSeconds += elapsed
        }
        if frames == 1 || frames % 50 == 0 {
            let w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer)
            let ms: Double = convertSeconds / Double(frames) * 1000
            let scaleMs: Double = scaleSeconds / Double(frames) * 1000
            let status: Int = renderer.status.rawValue
            let error: String = renderer.error?.localizedDescription ?? "none"
            SessionPictureInPicture.log.notice("DuoVNC pip fed \(self.frames) frames \(w)x\(h), mean convert \(ms, format: .fixed(precision: 2)) ms (scale \(scaleMs, format: .fixed(precision: 2)) ms), renderer status \(status) error \(error, privacy: .public)")
        }
    }

    /// The framebuffer scaled to fit `maxFeedEdge` (never up), aspect kept, even dimensions.
    private func scaled(_ framebuffer: Framebuffer) -> CVPixelBuffer? {
        framebuffer.withPixels { (pixels: UnsafeRawBufferPointer, width: Int, height: Int) -> CVPixelBuffer? in
            guard width > 0, height > 0, let base = pixels.baseAddress else { return nil }
            let scaleStart: Double = CACurrentMediaTime()
            defer { scaleSeconds += CACurrentMediaTime() - scaleStart }
            let longEdge: Int = max(width, height)
            let scale: Double = min(1, Double(SessionPictureInPicture.maxFeedEdge) / Double(longEdge))
            let outW: Int = max(2, Int((Double(width) * scale).rounded()) & ~1)
            let outH: Int = max(2, Int((Double(height) * scale).rounded()) & ~1)
            guard let pool = pool(width: outW, height: outH) else { return nil }
            var out: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else { return nil }
            CVPixelBufferLockBaseAddress(out, [])
            defer { CVPixelBufferUnlockBaseAddress(out, []) }
            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: base), height: vImagePixelCount(height),
                                    width: vImagePixelCount(width), rowBytes: width * 4)
            var dst = vImage_Buffer(data: CVPixelBufferGetBaseAddress(out), height: vImagePixelCount(outH),
                                    width: vImagePixelCount(outW), rowBytes: CVPixelBufferGetBytesPerRow(out))
            // Four 8-bit channels scale the same whatever their order (the framebuffer is BGRA, alpha 255).
            let error: vImage_Error = vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
            return error == kvImageNoError ? out : nil
        }
    }

    private func pool(width: Int, height: Int) -> CVPixelBufferPool? {
        if let pool, poolSize == (width, height) { return pool }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
        ]
        var created: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
        pool = created
        poolSize = (width, height)
        return created
    }

    private static func sampleBuffer(for pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                                                           formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                                                       formatDescription: format, sampleTiming: &timing,
                                                       sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}
#endif
