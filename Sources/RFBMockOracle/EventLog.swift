import Foundation
import RFBMockServer

/// One line of the mock server's JSONL event log.
///
/// Only connection lifecycle and client input are logged; SetPixelFormat, SetEncodings and
/// FramebufferUpdateRequest are protocol noise and left out. Field set per `type`:
/// - `version`: `text` (client version line); `security`: `value`; `auth`: `ok`; `init`: `shared`
/// - `pointer`: `x`, `y`, `buttons` (RFB button mask: 1 left, 2 middle, 4 right, 8/16/32/64 wheel)
/// - `key`: `keysym`, `down`; `cuttext`: `text`; `disconnect`: `text` (reason, absent for a clean EOF)
public struct OracleEvent: Codable, Equatable, Sendable {
    /// 1-based position in the log.
    public var seq: Int
    /// Seconds since the server started, from a monotonic clock.
    public var t: Double
    public var type: String
    public var x: Int?
    public var y: Int?
    public var buttons: Int?
    public var keysym: Int?
    public var down: Bool?
    public var text: String?
    public var value: Int?
    public var ok: Bool?
    public var shared: Bool?

    public init(seq: Int, t: Double, type: String, x: Int? = nil, y: Int? = nil, buttons: Int? = nil,
                keysym: Int? = nil, down: Bool? = nil, text: String? = nil, value: Int? = nil,
                ok: Bool? = nil, shared: Bool? = nil) {
        self.seq = seq
        self.t = t
        self.type = type
        self.x = x
        self.y = y
        self.buttons = buttons
        self.keysym = keysym
        self.down = down
        self.text = text
        self.value = value
        self.ok = ok
        self.shared = shared
    }

    /// The log line for `event`, or nil for events that are not logged.
    public init?(_ event: MockEvent, seq: Int, t: Double) {
        switch event {
        case .clientVersion(let v): self.init(seq: seq, t: t, type: "version", text: v)
        case .securitySelected(let s): self.init(seq: seq, t: t, type: "security", value: Int(s))
        case .authentication(let ok): self.init(seq: seq, t: t, type: "auth", ok: ok)
        case .clientInit(let shared): self.init(seq: seq, t: t, type: "init", shared: shared)
        case .pointer(let x, let y, let b): self.init(seq: seq, t: t, type: "pointer", x: x, y: y, buttons: Int(b.rawValue))
        case .key(let k, let down): self.init(seq: seq, t: t, type: "key", keysym: Int(k), down: down)
        case .cutText(let s): self.init(seq: seq, t: t, type: "cuttext", text: s)
        case .macClipboardRequest: self.init(seq: seq, t: t, type: "macclip-request")
        case .macClipboard(let s): self.init(seq: seq, t: t, type: "macclip", text: s)
        case .macClipboardWatch(let on): self.init(seq: seq, t: t, type: "macclip-watch", ok: on)
        case .clientInitFlags(let f): self.init(seq: seq, t: t, type: "init-flags", value: Int(f))
        case .encryptedSession: self.init(seq: seq, t: t, type: "encrypted")
        case .mediaOffer(let a, _): self.init(seq: seq, t: t, type: "media-offer", value: a)
        case .disconnected(let reason): self.init(seq: seq, t: t, type: "disconnect", text: reason)
        case .setPixelFormat, .setEncodings, .updateRequest: return nil
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    /// One JSON object, no trailing newline.
    public func jsonLine() throws -> String {
        String(decoding: try OracleEvent.encoder.encode(self), as: UTF8.self)
    }

    /// Parses a JSONL log; blank lines are skipped. Throws on the first malformed line.
    public static func parseLog(_ text: String) throws -> [OracleEvent] {
        let decoder = JSONDecoder()
        var out: [OracleEvent] = []
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            do {
                out.append(try decoder.decode(OracleEvent.self, from: Data(trimmed.utf8)))
            } catch {
                throw OracleError("event log line \(i + 1) is not a valid event: \(error)")
            }
        }
        return out
    }
}

/// Appends `OracleEvent` lines to a file as events arrive. Each line goes out with a single
/// unbuffered write, so a reader sees complete lines without waiting for the server to exit.
public final class EventLogWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private let start: UInt64
    private var seq = 0

    /// Creates (or truncates) the file at `path`.
    public init(path: String) throws {
        guard FileManager.default.createFile(atPath: path, contents: nil) else {
            throw OracleError("cannot create \(path)")
        }
        handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        start = DispatchTime.now().uptimeNanoseconds
    }

    deinit { try? handle.close() }

    /// Logs `event` (ignored if it is not a logged kind). Thread-safe.
    public func record(_ event: MockEvent) {
        let now: UInt64 = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            let t: Double = (Double(now &- start) / 1_000_000).rounded() / 1_000
            guard let e = OracleEvent(event, seq: seq + 1, t: t), let line = try? e.jsonLine() else { return }
            seq += 1
            handle.write(Data((line + "\n").utf8))
        }
    }
}
