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

    case app(AppPhase)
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
