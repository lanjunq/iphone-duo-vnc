import Foundation
import RFBCore

/// Rolling-window performance numbers of one session, for the stats overlay (spec/performance-overlay.md).
///
/// Fed with timestamps (`PerfClock` seconds) from three places: the RFB client (one `RFBUpdateTiming`
/// per FramebufferUpdate), the session (input leaving for the server, updates handed to the screen)
/// and the Metal view (finished frames). `summary(now:remoteWidth:remoteHeight:)` turns the last
/// `window` seconds into the overlay's numbers and a one-line verdict. A value type without clocks or threads, so it is tested directly;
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
        /// Bytes of every FramebufferUpdate, cursor-only ones included.
        public var bytesPerSecond: Double = 0
        /// The verdict's three stages (see `verdict`), medians over the window; nil without a sample.
        public var data: TimeInterval?
        public var decode: TimeInterval?
        public var draw: TimeInterval?
        /// The latest input's time to the frame that showed its answer (kept beyond the window), and
        /// when that frame finished.
        public var inputToFrame: TimeInterval?
        public var inputAnsweredAt: TimeInterval?
        public var remoteWidth: Int = 0
        public var remoteHeight: Int = 0
        /// The encoding that covered the most pixels in the latest update with pixels.
        public var encoding: Int32?
        /// The connection's pixel format; the 画面 row names it unless it is full colour.
        public var pixelFormat: WirePixelFormat = .bgrx8888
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

    private let startedAt: TimeInterval
    private var updates: [Update] = []
    /// When each frame finished on the GPU.
    private var frames: [TimeInterval] = []
    private var pendingInputAt: TimeInterval?
    private var buttons: UInt8 = 0
    private var latestInput: (toFrame: TimeInterval, answeredAt: TimeInterval)?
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

    /// A frame showing the updates up to `shown` (the value of `shown` when it was committed)
    /// finished on the GPU at `completedAt`.
    public mutating func frameDrawn(completedAt: TimeInterval, shown: UpdateID?) {
        frames.append(completedAt)
        guard let shown else { prune(now: completedAt); return }
        for i in updates.indices where updates[i].drawnAt == nil && updates[i].timing.pixels > 0
            && updates[i].id.isShown(by: shown) {
            updates[i].drawnAt = completedAt
            if let input = updates[i].inputAt { latestInput = (completedAt - input, completedAt) }
        }
        prune(now: completedAt)
    }

    /// Drops what no summary can use any more (older than the window plus the input match limit).
    private mutating func prune(now: TimeInterval) {
        let horizon = now - Self.window - Self.inputMatchLimit
        updates.removeAll { $0.timing.decodedAt < horizon }
        frames.removeAll { $0 < horizon }
    }

    // MARK: - Summary

    public func summary(now: TimeInterval, remoteWidth: Int, remoteHeight: Int) -> Summary {
        let from = now - Self.window
        let span = max(0.001, min(Self.window, now - startedAt))
        let recent = updates.filter { $0.timing.decodedAt > from && $0.timing.decodedAt <= now }
        let pictures = recent.filter { $0.timing.pixels > 0 }

        var s = Summary()
        s.framesPerSecond = Double(frames.filter { $0 > from && $0 <= now }.count) / span
        s.bytesPerSecond = Double(recent.reduce(0) { $0 + $1.timing.bytes }) / span
        Self.stages(pictures, into: &s)
        s.inputToFrame = latestInput?.toFrame
        s.inputAnsweredAt = latestInput?.answeredAt
        s.remoteWidth = remoteWidth
        s.remoteHeight = remoteHeight
        s.encoding = encoding
        return s
    }

    /// The three stages and the verdict over the window's updates with pixels.
    ///
    /// - None: no stage, `.idle`.
    /// - When some of them answered an input and were drawn, only those count, and `data` is the
    ///   median of input → first byte plus the median transfer time. Otherwise every update with pixels
    ///   counts and `data` is the median transfer time alone: without an input, the wait for an
    ///   incremental update is mostly the screen not changing, not slowness.
    /// - `decode` and `draw` are the medians of decoding and of decoded → drawn (nil when none was
    ///   drawn; 0 for the verdict).
    /// - The largest stage wins (ties: data, then decode, then draw); `.fine` when the three add up to
    ///   less than `fastTotal`, else `.slow`.
    private static func stages(_ pictures: [Update], into s: inout Summary) {
        guard !pictures.isEmpty else { s.verdict = .idle; return }
        let answered = pictures.filter { $0.inputAt != nil && $0.drawnAt != nil }
        let basis = answered.isEmpty ? pictures : answered
        var data = median(basis.map(\.timing.transferTime)) ?? 0
        if !answered.isEmpty {
            data += median(answered.compactMap { u in u.inputAt.map { u.timing.firstByteAt - $0 } }) ?? 0
        }
        let decode = median(basis.map(\.timing.decodeTime)) ?? 0
        let draw = median(basis.compactMap { u in u.drawnAt.map { $0 - u.timing.decodedAt } })
        s.data = data
        s.decode = decode
        s.draw = draw
        var largest: Stage = .data
        var most = data
        if decode > most { largest = .decode; most = decode }
        if (draw ?? 0) > most { largest = .draw }
        s.verdict = data + decode + (draw ?? 0) < fastTotal ? .fine(largest: largest) : .slow(largest: largest)
    }

    static func median(_ values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
}

// MARK: - Rows

public extension SessionStats.Summary {
    /// One line of the overlay: a label, then a number with its unit or a text. No host name,
    /// address or user name.
    struct Row: Equatable, Sendable {
        public enum Value: Equatable, Sendable {
            /// Digits (shown right-aligned, monospaced) and a short unit; `trend` names the row's curve.
            case number(String, unit: String, trend: StatsHistory.Metric?)
            /// Free text across the number, unit and curve columns.
            case text(String)
        }

        public var label: String
        public var value: Value

        public init(_ label: String, _ value: Value) {
            self.label = label
            self.value = value
        }
    }

    /// The overlay's rows, top to bottom. Times are in ms, the traffic in MB/s.
    var rows: [Row] {
        let size = remoteWidth > 0 && remoteHeight > 0 ? "\(remoteWidth)×\(remoteHeight)" : "—"
        return [
            Row(String(localized: "Frame rate", bundle: .module), .number(String(format: "%.0f", framesPerSecond), unit: "fps", trend: .framesPerSecond)),
            Row(String(localized: "Input→frame", bundle: .module), .number(Self.ms(inputToFrame), unit: "ms", trend: .inputToFrame)),
            Row(String(localized: "Data wait", bundle: .module), .number(Self.ms(data), unit: "ms", trend: .data)),
            Row(String(localized: "Decode", bundle: .module), .number(Self.ms(decode), unit: "ms", trend: nil)),
            Row(String(localized: "Draw", bundle: .module), .number(Self.ms(draw), unit: "ms", trend: nil)),
            Row(String(localized: "Traffic", bundle: .module), .number(Self.megabytes(bytesPerSecond), unit: "MB/s", trend: .bytesPerSecond)),
            Row(String(localized: "Picture", bundle: .module), .text("\(size) \(Self.encodingName(encoding))" + (Self.formatName(pixelFormat).map { " \($0)" } ?? ""))),
            Row(String(localized: "Verdict", bundle: .module), .text(verdict.text)),
        ]
    }

    static func ms(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        let value = seconds * 1000
        return value < 10 ? String(format: "%.1f", value) : String(format: "%.0f", value)
    }

    static func megabytes(_ bytesPerSecond: Double) -> String {
        let value = bytesPerSecond / 1_000_000
        return value < 10 ? String(format: "%.2f", value) : String(format: "%.1f", value)
    }

    /// The pixel format's name on the 画面 row; nil for the full-colour format, which goes unnamed.
    static func formatName(_ format: WirePixelFormat) -> String? {
        switch format {
        case .bgrx8888: return nil
        case .rgb565: return String(localized: "16-bit", bundle: .module)
        }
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
        case let other?: return String(localized: "Encoding \(String(other))", bundle: .module)
        }
    }
}

public extension SessionStats.Verdict {
    var text: String {
        switch self {
        case .idle: return String(localized: "Nothing changed", bundle: .module)
        case .fine(let stage): return String(localized: "All fast, largest: \(stage.text)", bundle: .module)
        case .slow(let stage): return String(localized: "Slowest: \(stage.text)", bundle: .module)
        }
    }
}

public extension SessionStats.Stage {
    var text: String {
        switch self {
        case .data: return String(localized: "Data wait", bundle: .module)
        case .decode: return String(localized: "Decode", bundle: .module)
        case .draw: return String(localized: "Draw", bundle: .module)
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
    public func frameDrawn(completedAt: TimeInterval, shown: SessionStats.UpdateID?) {
        lock.withLock { stats.frameDrawn(completedAt: completedAt, shown: shown) }
    }
    public func summary(now: TimeInterval, remoteWidth: Int, remoteHeight: Int) -> SessionStats.Summary {
        lock.withLock { stats.summary(now: now, remoteWidth: remoteWidth, remoteHeight: remoteHeight) }
    }
}
