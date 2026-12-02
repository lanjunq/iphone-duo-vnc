import Foundation

/// One event on the way from connecting to a picture on screen, for the on-device diagnostics file
/// (`DiagnosticsLog`). The vocabulary is fixed: no host names, addresses, user names, error texts from
/// the server, picture content or typed text can get into a line.
public enum PictureEvent: Equatable, Sendable {
    /// The app's life cycle, as the session screen sees it.
    public enum AppPhase: String, Sendable {
        case background, foreground, active, inactive
    }

    /// Why a connection attempt started.
    public enum ConnectCause: String, Sendable {
        /// The session opened.
        case start
        /// The user tapped 重试.
        case retry
        /// Back from the background.
        case resume
        /// The network came back.
        case network
        /// The automatic retry after a transient failure.
        case backoff
        /// A fresh connection because the picture stayed black (see `SessionController.pictureDeadline`).
        case blankPicture = "blank-picture"
        /// A fresh connection without sound because the Mac stopped sending pictures after a sound offer.
        case soundStalled = "sound-stalled"
        /// The user asked to reload the picture while it was black or missing.
        case reload
    }

    /// Why a connection ended.
    public enum EndCause: String, Sendable {
        case suspended, closed, replaced, lost, failed
    }

    /// Why the session asked for the whole picture on its own (the client's own requests are part of
    /// `update`).
    public enum RequestCause: String, Sendable {
        case deadline, reload
    }

    /// What the screen did with the picture (reported by the app).
    public enum ScreenEvent: Equatable, Sendable {
        /// A texture of this size was created (first frame, size change, or a rebuild).
        case textureCreated(width: Int, height: Int)
        /// The drawable size of the Metal view changed (pixels).
        case drawableSize(width: Int, height: Int)
        /// A draw was asked for but could not run: no drawable or render pass, the layer has no size.
        case drawSkipped(reason: String)
        /// The GPU did not run a frame (for example work submitted from the background).
        case drawFailed(status: Int)
        /// The current connection's first frame was drawn (`first`: the first frame of the session).
        case pictureDrawn(connection: Int, first: Bool)
        /// The texture is rebuilt from the framebuffer and redrawn (user reload).
        case rebuilt
        /// The last frame is drawn again because the app became active.
        case redrawOnActive
    }

    /// The Picture in Picture experiment (设置 > 试验：切到后台时画中画), reported by the app. Only fixed
    /// words and numbers: no error texts, no picture content.
    public enum PiPEvent: Equatable, Sendable {
        /// Why the session was not, or no longer, kept open for PiP (the normal background rule applies).
        public enum Fallback: String, Sendable {
            /// PiP did not start within the grace period after entering the background.
            case notStarted = "not-started"
            /// PiP reported that it could not start.
            case failed
            /// The user closed the PiP window while the app was in the background.
            case closed
            /// The setting is on but the device has no PiP (the simulator, for one): the session was
            /// never kept.
            case unsupported
        }

        /// The session screen set PiP up: whether the device supports it, whether the Debug stand-in is used.
        case available(supported: Bool, simulated: Bool)
        /// Automatic start allowed (connected with a picture) or not.
        case armed(Bool)
        /// The app went to the background: `kept` true keeps the session open for PiP, false disconnects.
        case background(kept: Bool)
        case willStart
        case started
        /// PiP could not start; `code` is the error's code (AVKit's, no text).
        case failedToStart(code: Int)
        /// Once a minute while the session is kept in the background: minutes so far, whether PiP is up,
        /// frames fed and their mean conversion time in the last minute.
        case holding(minutes: Int, active: Bool, frames: Int, convertMilliseconds: Int)
        /// The window's play / pause button (pause freezes the picture).
        case playing(Bool)
        /// The window's size changed (pixels).
        case renderSize(width: Int, height: Int)
        /// The user tapped the window's button that returns to the app.
        case restore
        /// The window went away (`restoring`: because of a return to the app).
        case stopped(restoring: Bool)
        case fallback(Fallback)
        /// The app is back in the foreground after `seconds` with the session kept open.
        case returned(seconds: Int)
    }

    /// The Mac's sound (see `SessionController+Sound`). Only fixed words and numbers.
    public enum SoundEvent: Equatable, Sendable {
        /// The connection asks for the encrypted session that sound needs.
        case requested
        /// Sound was wanted but the start limit held it back (`quick-reconnect` or `too-many`, with the
        /// seconds until a start is allowed again).
        case limited(reason: String, waitSeconds: Int)
        case offered
        /// The Mac answered after this many milliseconds.
        case answered(milliseconds: Int)
        /// The Mac refused the offer with this error type and sub-code.
        case refused(type: Int, subCode: Int)
        /// The first authentic audio packet, this many milliseconds after the offer.
        case firstAudio(milliseconds: Int)
        /// Once a minute while sound plays: packets in the last minute, lost / reordered / late packets,
        /// output underruns so far, the playout buffer's depth and target.
        case minute(packets: Int, lost: Int, reordered: Int, late: Int, underruns: Int, depthMilliseconds: Int,
                    targetMilliseconds: Int, jitterMilliseconds: Int)
        /// Sound ended on this connection (`connection-ended`, `no-answer`, `no-audio`, `refused`,
        /// `unexpected-video`, `local-error`, `stalled`, `encrypted-session-failed`).
        case ended(reason: String)
    }

    case app(AppPhase)
    case pip(PiPEvent)
    case sound(connection: Int, SoundEvent)
    case connecting(connection: Int, attempt: Int, cause: ConnectCause)
    case connected(connection: Int, width: Int, height: Int)
    /// `updates`: updates received, `pixelUpdates`: those with pixels.
    case ended(connection: Int, cause: EndCause, updates: Int, pixelUpdates: Int)
    case requested(connection: Int, cause: RequestCause)
    /// A FramebufferUpdate: `pixels` in real rects (0 = cursor or size only), `screen` the framebuffer
    /// area, `nextFull` whether the client's next request asks for the whole picture.
    case update(connection: Int, sequence: Int, pixels: Int, screen: Int, nextFull: Bool)
    case picture(connection: Int, status: PictureStatus)
    /// The overlay changed (`SessionOverlay.placement`, and what it is about).
    case overlay(placement: SessionOverlay.Placement, about: String)
    case screen(ScreenEvent)

    /// The line's text after the timestamp.
    public var text: String {
        switch self {
        case .app(let phase):
            return "app \(phase.rawValue)"
        case .pip(let event):
            return "pip " + event.text
        case .sound(let c, let event):
            switch event {
            case .requested: return "c\(c) sound requested"
            case .limited(let reason, let wait): return "c\(c) sound limited reason=\(reason) wait=\(wait)s"
            case .offered: return "c\(c) sound offered"
            case .answered(let ms): return "c\(c) sound answered after=\(ms)ms"
            case .refused(let type, let sub): return "c\(c) sound refused type=\(type) sub=\(sub)"
            case .firstAudio(let ms): return "c\(c) sound first-audio after=\(ms)ms"
            case .minute(let p, let lost, let re, let late, let under, let depth, let target, let jitter):
                return "c\(c) sound minute packets=\(p) lost=\(lost) reordered=\(re) late=\(late) underruns=\(under) depth=\(depth)ms target=\(target)ms jitter=\(jitter)ms"
            case .ended(let reason): return "c\(c) sound ended reason=\(reason)"
            }
        case .connecting(let c, let attempt, let cause):
            return "c\(c) connecting attempt=\(attempt) cause=\(cause.rawValue)"
        case .connected(let c, let w, let h):
            return "c\(c) connected \(w)x\(h)"
        case .ended(let c, let cause, let updates, let pixelUpdates):
            return "c\(c) ended cause=\(cause.rawValue) updates=\(updates) withPixels=\(pixelUpdates)"
        case .requested(let c, let cause):
            return "c\(c) request full cause=\(cause.rawValue)"
        case .update(let c, let seq, let pixels, let screen, let nextFull):
            let share: String = screen > 0 ? String(format: "%.1f%%", Double(pixels) / Double(screen) * 100) : "?"
            return "c\(c) update #\(seq) pixels=\(pixels) (\(share)) next=\(nextFull ? "full" : "incremental")"
        case .picture(let c, let status):
            return "c\(c) picture \(status)"
        case .overlay(let placement, let about):
            return "overlay \(placement) \(about)"
        case .screen(let event):
            switch event {
            case .textureCreated(let w, let h): return "screen texture \(w)x\(h)"
            case .drawableSize(let w, let h): return "screen drawable \(w)x\(h)"
            case .drawSkipped(let reason): return "screen draw skipped: \(reason)"
            case .drawFailed(let status): return "screen draw failed status=\(status)"
            case .pictureDrawn(let c, let first): return "c\(c) screen picture drawn\(first ? " (first of session)" : "")"
            case .rebuilt: return "screen texture rebuilt"
            case .redrawOnActive: return "screen redraw on active"
            }
        }
    }
}

extension PictureEvent.PiPEvent {
    var text: String {
        func yesNo(_ b: Bool) -> String { b ? "yes" : "no" }
        switch self {
        case .available(let supported, let simulated):
            return "supported=\(yesNo(supported)) simulated=\(yesNo(simulated))"
        case .armed(let armed): return armed ? "armed" : "disarmed"
        case .background(let kept): return kept ? "background: session kept" : "background: not armed, disconnecting"
        case .willStart: return "will start"
        case .started: return "started"
        case .failedToStart(let code): return "failed to start code=\(code)"
        case .holding(let minutes, let active, let frames, let ms):
            return "holding \(minutes) min active=\(yesNo(active)) frames=\(frames) convert=\(ms)ms"
        case .playing(let playing): return playing ? "play" : "pause"
        case .renderSize(let w, let h): return "window \(w)x\(h)"
        case .restore: return "restore to app"
        case .stopped(let restoring): return "stopped restoring=\(yesNo(restoring))"
        case .fallback(let reason): return "fallback to disconnect: \(reason.rawValue)"
        case .returned(let seconds): return "returned after \(seconds) s"
        }
    }
}

/// Decides which updates get a line of their own, so a busy desktop (ten updates a second) does not
/// push the interesting part out of the file: the first `leading` updates of every connection, and the
/// `afterFull` updates that follow a request for the whole picture. The rest only count toward the
/// connection's `ended` line.
public struct UpdateLogFilter: Equatable, Sendable {
    public var leading: Int
    public var afterFull: Int
    private var connection: Int = -1
    private var fullOwed: Int = 0

    public init(leading: Int = 30, afterFull: Int = 3) {
        self.leading = leading
        self.afterFull = afterFull
    }

    /// The session asked for the whole picture on `connection`.
    public mutating func requestedFull(connection c: Int) {
        if c != connection { connection = c }
        fullOwed = afterFull
    }

    /// Whether the update gets its own line.
    public mutating func shouldLog(connection c: Int, sequence: Int, nextFull: Bool) -> Bool {
        if c != connection {
            connection = c
            fullOwed = 0
        }
        var log: Bool = sequence <= leading
        if fullOwed > 0 {
            fullOwed -= 1
            log = true
        }
        if nextFull { fullOwed = afterFull }
        return log
    }
}

/// The on-device diagnostics file: the last `capacity` picture events, one timestamped line each, kept
/// across launches in every build (Release included) so a black screen on the phone can be explained
/// afterwards (`scripts/pull-diagnostics.sh`). Lines are appended to the file as they come, on a
/// background queue; the file is cut back to `capacity` lines whenever it reaches twice that.
public final class DiagnosticsLog: @unchecked Sendable {
    public let capacity: Int
    public let url: URL?
    private let queue: DispatchQueue = DispatchQueue(label: "com.lanjunq.duovnc.diagnostics", qos: .utility)
    private let clock: @Sendable () -> Date
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    // Queue only.
    private var lines: [String] = []
    private var linesInFile: Int = 0
    private var handle: FileHandle?
    private var filter = UpdateLogFilter()

    /// `url` nil keeps the lines in memory only (tests, previews).
    public init(url: URL?, capacity: Int = 500, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.url = url
        self.capacity = max(1, capacity)
        self.clock = clock
        queue.async { self.open() }
    }

    deinit {
        try? handle?.close()
    }

    /// Records `event` (any thread). Updates go through `UpdateLogFilter`.
    public func record(_ event: PictureEvent) {
        let date: Date = clock()
        queue.async {
            switch event {
            case .update(let c, let seq, _, _, let nextFull):
                guard self.filter.shouldLog(connection: c, sequence: seq, nextFull: nextFull) else { return }
            case .requested(let c, _):
                self.filter.requestedFull(connection: c)
            default:
                break
            }
            self.append("\(self.formatter.string(from: date)) \(event.text)")
        }
    }

    /// The lines kept now, oldest first (waits for pending writes).
    public var contents: [String] {
        queue.sync { lines }
    }

    /// Waits until every recorded event is written.
    public func flush() {
        queue.sync {}
    }

    private func open() {
        guard let url else { return }
        let dir: URL = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            lines = Array(text.split(separator: "\n", omittingEmptySubsequences: true).suffix(capacity).map(String.init))
        }
        rewrite()
    }

    private func append(_ line: String) {
        lines.append(line)
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
        guard url != nil else { return }
        if linesInFile + 1 >= capacity * 2 {
            rewrite()
            return
        }
        handle?.write(Data((line + "\n").utf8))
        linesInFile += 1
    }

    /// Replaces the file with the kept lines and reopens it for appending.
    private func rewrite() {
        guard let url else { return }
        try? handle?.close()
        handle = nil
        let text: String = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        do {
            try Data(text.utf8).write(to: url, options: [.atomic])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable: URL = url
            try? mutable.setResourceValues(values)
            let h: FileHandle = try FileHandle(forWritingTo: url)
            try h.seekToEnd()
            handle = h
            linesInFile = lines.count
        } catch {
            handle = nil
        }
    }
}

extension SessionState {
    /// The state's name without its payload (no server name, no error text), for diagnostics.
    public var diagnosticName: String {
        switch self {
        case .idle: return "idle"
        case .connecting(let attempt): return "connecting(\(attempt))"
        case .connected: return "connected"
        case .waitingToReconnect(let attempt, _, _): return "waiting(\(attempt))"
        case .suspended: return "suspended"
        case .failed(let failure): return "failed(\(failure.kind))"
        case .closed: return "closed"
        }
    }
}
