import Foundation
import RFBCore

/// Rolling-window performance numbers of one session, for the stats overlay (spec/performance-overlay.md).
///
/// Fed with timestamps (`PerfClock` seconds) from three places: the RFB client (one `RFBUpdateTiming`
/// per FramebufferUpdate), the session (input leaving for the server, updates handed to the screen)
/// and the Metal view (uploads and finished frames). `summary(now:remoteSize:)` turns the last `window` seconds into the overlay's
/// numbers and a one-line verdict. A value type without clocks or threads, so it is tested directly;
/// `SessionStatsRecorder` makes it safe to feed from several threads.
///
/// How the stages of one update are tied together:
/// - an update is "drawn" by the first finished frame committed after the screen got it: the session
///   reports each update it hands over (`handedToScreen`, by connection and sequence number), and a
///   frame carries the latest one it was committed with (`shown`); decode times are not compared with
///   commit times, since a busy main thread can commit frames between decoding and uploading;
/// - an input (button press, key down, scroll) is answered by the first update with pixels whose first
///   byte arrived after it, at most `inputMatchLimit` later; further inputs before that update are
///   part of the same wait.
public struct SessionStats: Sendable {
    /// Seconds of history the summary covers.
    public static let window: TimeInterval = 2
    /// An input not answered by an update within this time is forgotten (the click changed nothing).
    public static let inputMatchLimit: TimeInterval = 2
    /// Below this sum of the stage medians the verdict says nothing is slow.
    public static let fastTotal: TimeInterval = 0.05

    /// Where the time of an update goes, for the verdict.
    public enum Stage: Equatable, Sendable {
        /// Waiting for the bytes: the network or the server (request or input → last byte).
        case data
        /// Decoding the rects on the phone.
        case decode
        /// Decoded → frame finished on the GPU: main thread, texture upload, draw, GPU.
        case draw
    }

    public enum Verdict: Equatable, Sendable {
        /// No update with pixels in the window: the picture did not change.
        case idle
        /// Every stage is quick; `largest` is still the biggest one.
        case fine(largest: Stage)
        /// The stages add up to `fastTotal` or more; `largest` is where most of it goes.
        case slow(largest: Stage)
    }

    public struct Summary: Equatable, Sendable {
        public var framesPerSecond: Double = 0
        /// Every FramebufferUpdate, cursor-only ones included.
        public var updatesPerSecond: Double = 0
        public var bytesPerSecond: Double = 0
        /// Medians over the window; nil when there was no sample.
        public var requestToUpdate: TimeInterval?
        public var transfer: TimeInterval?
        public var decode: TimeInterval?
        public var upload: TimeInterval?
        public var draw: TimeInterval?
        public var gpu: TimeInterval?
        public var decodedToDrawn: TimeInterval?
        /// The latest input's time to the frame that showed its answer (kept beyond the window).
        public var inputToFrame: TimeInterval?
        public var remoteWidth: Int = 0
        public var remoteHeight: Int = 0
        /// The encoding that covered the most pixels in the latest update with pixels.
        public var encoding: Int32?
        public var verdict: Verdict = .idle

        public init() {}
    }

    /// Which update: the session's connection (`SessionController.connectionID`) and the update's
    /// `RFBUpdateTiming.sequence` on it.
    public struct UpdateID: Equatable, Sendable {
        public var connection: Int
        public var sequence: Int

        public init(connection: Int, sequence: Int) {
            self.connection = connection
            self.sequence = sequence
        }

        /// This update's pixels are in a frame that shows `shown`.
        func isShown(by shown: UpdateID) -> Bool { connection == shown.connection && sequence <= shown.sequence }
    }

    private struct Update {
        var id: UpdateID
        var timing: RFBUpdateTiming
        var inputAt: TimeInterval?
        var drawnAt: TimeInterval?
    }

    private struct Frame {
        var committedAt: TimeInterval
        var completedAt: TimeInterval
        var drawDuration: TimeInterval
    }

    private let startedAt: TimeInterval
    private var updates: [Update] = []
    private var frames: [Frame] = []
    private var uploads: [(at: TimeInterval, duration: TimeInterval)] = []
    private var pendingInputAt: TimeInterval?
    private var buttons: UInt8 = 0
    private var latestInputToFrame: TimeInterval?
    private var encoding: Int32?
    /// The latest update handed to the screen; a frame committed now shows it and every one before.
    public private(set) var shown: UpdateID?

    public init(startedAt: TimeInterval) {
        self.startedAt = startedAt
    }

    // MARK: - Feeding

    /// One FramebufferUpdate of the session's connection `connection` was decoded.
    public mutating func record(_ timing: RFBUpdateTiming, connection: Int) {
        var update = Update(id: UpdateID(connection: connection, sequence: timing.sequence), timing: timing)
        if timing.pixels > 0 {
            encoding = timing.encoding ?? encoding
            if let input = pendingInputAt, timing.firstByteAt >= input {
                if timing.firstByteAt - input <= Self.inputMatchLimit { update.inputAt = input }
                pendingInputAt = nil
            }
        }
        updates.append(update)
        prune(now: timing.decodedAt)
    }

    /// An input message left for the server. Only what is expected to change the picture starts a
    /// wait: a button press, a key going down, a scroll; moves and releases do not.
    public mutating func inputSent(_ input: PacedInput, at time: TimeInterval) {
        let changesPicture: Bool
        switch input {
        case .pointer(_, _, let b):
            changesPicture = b & ~buttons != 0
            buttons = b
        case .key(_, let down):
            changesPicture = down
        case .scroll:
            changesPicture = true
        }
        if changesPicture {
            if let pending = pendingInputAt, time - pending <= Self.inputMatchLimit { return }
            pendingInputAt = time
        }
    }

    /// The session handed this update to the screen (main thread, right before the upload).
    public mutating func handedToScreen(_ id: UpdateID) {
        shown = id
    }

    /// Dirty rects were copied into the texture (main thread).
    public mutating func uploaded(at time: TimeInterval, duration: TimeInterval) {
        uploads.append((time, duration))
    }

    /// A frame committed at `committedAt` (after `drawDuration` of encoding), showing the updates up
    /// to `shown` (the value of `shown` at commit), finished on the GPU.
    public mutating func frameDrawn(committedAt: TimeInterval, completedAt: TimeInterval, drawDuration: TimeInterval,
                                    shown: UpdateID?) {
        frames.append(Frame(committedAt: committedAt, completedAt: completedAt, drawDuration: drawDuration))
        guard let shown else { prune(now: completedAt); return }
        for i in updates.indices where updates[i].drawnAt == nil && updates[i].timing.pixels > 0
            && updates[i].id.isShown(by: shown) {
            updates[i].drawnAt = completedAt
            if let input = updates[i].inputAt { latestInputToFrame = completedAt - input }
        }
        prune(now: completedAt)
    }

    /// Drops what no summary can use any more (older than the window plus the input match limit).
    private mutating func prune(now: TimeInterval) {
        let horizon = now - Self.window - Self.inputMatchLimit
        updates.removeAll { $0.timing.decodedAt < horizon }
        frames.removeAll { $0.completedAt < horizon }
        uploads.removeAll { $0.at < horizon }
    }

    // MARK: - Summary

    public func summary(now: TimeInterval, remoteWidth: Int, remoteHeight: Int) -> Summary {
        let from = now - Self.window
        let span = max(0.001, min(Self.window, now - startedAt))
        let recent = updates.filter { $0.timing.decodedAt > from && $0.timing.decodedAt <= now }
        let recentFrames = frames.filter { $0.completedAt > from && $0.completedAt <= now }
        let pictures = recent.filter { $0.timing.pixels > 0 }

        var s = Summary()
        s.framesPerSecond = Double(recentFrames.count) / span
        s.updatesPerSecond = Double(recent.count) / span
        s.bytesPerSecond = Double(recent.reduce(0) { $0 + $1.timing.bytes }) / span
        s.requestToUpdate = Self.median(recent.compactMap { u in u.timing.requestedAt.map { u.timing.firstByteAt - $0 } })
        s.transfer = Self.median(pictures.map(\.timing.transferTime))
        s.decode = Self.median(pictures.map(\.timing.decodeTime))
        s.upload = Self.median(uploads.filter { $0.at > from && $0.at <= now }.map(\.duration))
        s.draw = Self.median(recentFrames.map(\.drawDuration))
        s.gpu = Self.median(recentFrames.map { $0.completedAt - $0.committedAt })
        s.decodedToDrawn = Self.median(pictures.compactMap { u in u.drawnAt.map { $0 - u.timing.decodedAt } })
        s.inputToFrame = latestInputToFrame
        s.remoteWidth = remoteWidth
        s.remoteHeight = remoteHeight
        s.encoding = encoding
        s.verdict = Self.verdict(pictures)
        return s
    }

    /// The verdict over the window's updates with pixels.
    ///
    /// - None: `.idle`.
    /// - When some of them answered an input and were drawn, only those count, and `data` is the
    ///   median of input → first byte plus the median transfer time. Otherwise every update with pixels
    ///   counts and `data` is the median transfer time alone: without an input, the wait for an
    ///   incremental update is mostly the screen not changing, not slowness.
    /// - `decode` and `draw` are the medians of decoding and of decoded → drawn (0 when none was drawn).
    /// - The largest stage wins (ties: data, then decode, then draw); `.fine` when the three add up to
    ///   less than `fastTotal`, else `.slow`.
    private static func verdict(_ pictures: [Update]) -> Verdict {
        guard !pictures.isEmpty else { return .idle }
        let answered = pictures.filter { $0.inputAt != nil && $0.drawnAt != nil }
        let basis = answered.isEmpty ? pictures : answered
        var data = median(basis.map(\.timing.transferTime)) ?? 0
        if !answered.isEmpty {
            data += median(answered.compactMap { u in u.inputAt.map { u.timing.firstByteAt - $0 } }) ?? 0
        }
        let decode = median(basis.map(\.timing.decodeTime)) ?? 0
        let draw = median(basis.compactMap { u in u.drawnAt.map { $0 - u.timing.decodedAt } }) ?? 0
        var largest: Stage = .data
        var most = data
        if decode > most { largest = .decode; most = decode }
        if draw > most { largest = .draw }
        return data + decode + draw < fastTotal ? .fine(largest: largest) : .slow(largest: largest)
    }

    static func median(_ values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
}

// MARK: - Text

public extension SessionStats.Summary {
    /// The overlay's lines (monospaced digits; no host name, address or user name).
    var lines: [String] {
        let fps = String(format: "%.0f", framesPerSecond)
        let ups = String(format: "%.0f", updatesPerSecond)
        let size = remoteWidth > 0 && remoteHeight > 0 ? "\(remoteWidth)×\(remoteHeight)" : "—"
        return [
            "\(fps) fps · 更新 \(ups)/s · \(Self.rate(bytesPerSecond))",
            "请求→更新 \(Self.ms(requestToUpdate)) · 传输 \(Self.ms(transfer)) · 解码 \(Self.ms(decode)) ms",
            "上传 \(Self.ms(upload)) · 绘制 \(Self.ms(draw)) · GPU \(Self.ms(gpu)) ms",
            "解码→画出 \(Self.ms(decodedToDrawn)) · 输入→画面 \(Self.ms(inputToFrame)) ms",
            "\(size) · \(Self.encodingName(encoding))",
            verdict.text,
        ]
    }

    static func ms(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        let value = seconds * 1000
        return value < 10 ? String(format: "%.1f", value) : String(format: "%.0f", value)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1_000_000 { return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000) }
        return String(format: "%.0f KB/s", bytesPerSecond / 1_000)
    }

    static func encodingName(_ encoding: Int32?) -> String {
        switch encoding {
        case nil: return "—"
        case RFBEncoding.raw: return "Raw"
        case RFBEncoding.copyRect: return "CopyRect"
        case RFBEncoding.rre: return "RRE"
        case RFBEncoding.hextile: return "Hextile"
        case RFBEncoding.zlib: return "Zlib"
        case RFBEncoding.tight: return "Tight"
        case RFBEncoding.zrle: return "ZRLE"
        case let other?: return "编码 \(other)"
        }
    }
}

public extension SessionStats.Verdict {
    var text: String {
        switch self {
        case .idle: return "画面没有变化"
        case .fine(let stage): return "各段都快，最大：\(stage.text)"
        case .slow(let stage): return "主要耗时：\(stage.text)"
        }
    }
}

public extension SessionStats.Stage {
    var text: String {
        switch self {
        case .data: return "等数据（网络或服务端）"
        case .decode: return "解码"
        case .draw: return "绘制"
        }
    }
}

/// `SessionStats` behind a lock, so the receive task, the main thread and the GPU's completion
/// handler can all feed it. Exists only while the overlay is on (see `SessionController.setStatsEnabled`).
public final class SessionStatsRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stats: SessionStats

    public init(startedAt: TimeInterval = PerfClock.now()) {
        stats = SessionStats(startedAt: startedAt)
    }

    public func record(_ timing: RFBUpdateTiming, connection: Int) {
        lock.withLock { stats.record(timing, connection: connection) }
    }
    public func handedToScreen(_ id: SessionStats.UpdateID) { lock.withLock { stats.handedToScreen(id) } }
    /// What a frame committed now shows (pass it to `frameDrawn`).
    public var shown: SessionStats.UpdateID? { lock.withLock { stats.shown } }
    public func inputSent(_ input: PacedInput, at time: TimeInterval) { lock.withLock { stats.inputSent(input, at: time) } }
    public func uploaded(at time: TimeInterval, duration: TimeInterval) {
        lock.withLock { stats.uploaded(at: time, duration: duration) }
    }
    public func frameDrawn(committedAt: TimeInterval, completedAt: TimeInterval, drawDuration: TimeInterval,
                           shown: SessionStats.UpdateID?) {
        lock.withLock {
            stats.frameDrawn(committedAt: committedAt, completedAt: completedAt, drawDuration: drawDuration, shown: shown)
        }
    }
    public func summary(now: TimeInterval, remoteWidth: Int, remoteHeight: Int) -> SessionStats.Summary {
        lock.withLock { stats.summary(now: now, remoteWidth: remoteWidth, remoteHeight: remoteHeight) }
    }
}
