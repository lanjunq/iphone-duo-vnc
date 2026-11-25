import Foundation

/// A failed check or an unusable log. `description` is the message to print.
public struct OracleError: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// A remote pixel position.
public struct OraclePoint: Equatable, Sendable, CustomStringConvertible {
    public var x: Int
    public var y: Int
    public init(_ x: Int, _ y: Int) { self.x = x; self.y = y }
    public var description: String { "(\(x),\(y))" }
}

/// A mouse button (wheel bits are reported as `scroll` steps instead).
public enum OracleButton: String, CaseIterable, Sendable {
    case left, middle, right

    public var mask: Int {
        switch self {
        case .left: return 1
        case .middle: return 2
        case .right: return 4
        }
    }
}

/// The event log reduced to what a gesture means: runs of pointer moves are merged, button mask
/// changes become press / release, wheel bits become scroll.
public enum OracleStep: Equatable, Sendable, CustomStringConvertible {
    /// `count` consecutive pointer events without a button change; `held` is the button mask held
    /// meanwhile (0 = plain move, else a drag).
    case move(count: Int, from: OraclePoint, to: OraclePoint, held: Int)
    case press(OracleButton, OraclePoint)
    case release(OracleButton, OraclePoint)
    /// `count` consecutive wheel clicks in one direction (up, down, left, right).
    case scroll(direction: String, at: OraclePoint, count: Int)
    case key(keysym: Int, down: Bool)
    case cutText(String)
    /// A client connected (its version line arrived).
    case connect
    case disconnect(String?)

    public var description: String {
        switch self {
        case .move(let n, let a, let b, let held):
            return held == 0 ? "move x\(n) \(a)->\(b)" : "drag-move x\(n) \(a)->\(b) held=\(held)"
        case .press(let b, let p): return "press \(b.rawValue) \(p)"
        case .release(let b, let p): return "release \(b.rawValue) \(p)"
        case .scroll(let d, let p, let n): return "scroll \(d) x\(n) \(p)"
        case .key(let k, let down): return "key 0x\(String(k, radix: 16)) \(down ? "down" : "up")"
        case .cutText(let s): return "cuttext \(s.count) chars"
        case .connect: return "connect"
        case .disconnect(let r): return r.map { "disconnect: \($0)" } ?? "disconnect"
        }
    }
}

/// A button press inside the window, with its log time (seconds).
public struct OraclePress: Equatable, Sendable {
    public var button: OracleButton
    public var at: OraclePoint
    public var t: Double
}

/// The reduced log after a starting point (`from` = number of log lines to skip, `to` = the first
/// line no longer included), plus the pointer state the skipped lines left behind.
public struct OracleTimeline: Sendable {
    public let steps: [OracleStep]
    /// Last pointer position before the window (nil if none was sent on the current connection).
    public let cursorBefore: OraclePoint?
    /// Button mask held when the window starts.
    public let heldBefore: Int
    /// Button mask held when the window ends.
    public let heldAfter: Int
    /// Position of the first and the last pointer event inside the window.
    public let firstPointer: OraclePoint?
    public let lastPointer: OraclePoint?
    /// Every button press inside the window, in order.
    public let presses: [OraclePress]

    public init(events: [OracleEvent], from: Int = 0, to: Int? = nil) {
        var steps: [OracleStep] = []
        var pos: OraclePoint? = nil
        var buttons: Int = 0
        var cursorBefore: OraclePoint? = nil
        var heldBefore: Int = 0
        var inWindow: Bool = false
        var firstPointer: OraclePoint? = nil
        var pressList: [OraclePress] = []
        for e in events {
            if let to, e.seq >= to { break }
            if !inWindow && e.seq > from {
                inWindow = true
                cursorBefore = pos
                heldBefore = buttons & 0x07
            }
            var out: [OracleStep] = []
            switch e.type {
            case "version":
                pos = nil
                buttons = 0
                out.append(.connect)
            case "disconnect":
                out.append(.disconnect(e.text))
            case "key":
                out.append(.key(keysym: e.keysym ?? 0, down: e.down ?? false))
            case "cuttext":
                out.append(.cutText(e.text ?? ""))
            case "pointer":
                let p = OraclePoint(e.x ?? 0, e.y ?? 0)
                let b: Int = e.buttons ?? 0
                let base: Int = b & 0x07, prevBase: Int = buttons & 0x07
                let wheel: Int = b & 0x78, prevWheel: Int = buttons & 0x78
                if p != pos || (base == prevBase && wheel == 0 && prevWheel == 0) {
                    out.append(.move(count: 1, from: pos ?? p, to: p, held: prevBase))
                }
                for button in OracleButton.allCases where base & button.mask != 0 && prevBase & button.mask == 0 {
                    out.append(.press(button, p))
                    if inWindow { pressList.append(OraclePress(button: button, at: p, t: e.t)) }
                }
                for button in OracleButton.allCases where base & button.mask == 0 && prevBase & button.mask != 0 {
                    out.append(.release(button, p))
                }
                let names: [(Int, String)] = [(8, "up"), (16, "down"), (32, "left"), (64, "right")]
                for (bit, name) in names where wheel & bit != 0 && prevWheel & bit == 0 {
                    out.append(.scroll(direction: name, at: p, count: 1))
                }
                pos = p
                buttons = b
                if inWindow && firstPointer == nil { firstPointer = p }
            default:
                break // security, auth, init: not part of a gesture
            }
            guard inWindow else { continue }
            for s in out { OracleTimeline.append(s, to: &steps) }
        }
        if !inWindow {
            cursorBefore = pos
            heldBefore = buttons & 0x07
        }
        self.steps = steps
        self.cursorBefore = cursorBefore
        self.heldBefore = heldBefore
        self.heldAfter = buttons & 0x07
        self.firstPointer = firstPointer
        self.lastPointer = inWindow && firstPointer != nil ? pos : nil
        self.presses = pressList
    }

    private static func append(_ s: OracleStep, to steps: inout [OracleStep]) {
        if case .move(let n2, _, let to2, let held2) = s, case .move(let n1, let from1, _, let held1)? = steps.last,
           held1 == held2 {
            steps[steps.count - 1] = .move(count: n1 + n2, from: from1, to: to2, held: held1)
            return
        }
        if case .scroll(let d2, let p2, let n2) = s, case .scroll(let d1, let p1, let n1)? = steps.last, d1 == d2, p1 == p2 {
            steps[steps.count - 1] = .scroll(direction: d1, at: p1, count: n1 + n2)
            return
        }
        steps.append(s)
    }

    /// One step per line.
    public var summary: String { steps.map(\.description).joined(separator: "\n") }

    // MARK: Checks

    /// Names accepted by `check(_:arguments:)`.
    public static let checkNames: [String] = ["moves-only", "no-buttons", "no-keys", "clicks", "right-click", "drag"]
        + OracleTimeline.gestureCheckNames

    /// Runs a named check. Returns a one-line pass message; throws `OracleError` with the reason on failure.
    /// - `moves-only`: at least one plain move that changes the position, no buttons, scroll or keys.
    /// - `no-buttons`: no press, release or scroll. `no-keys`: no key events.
    /// - `clicks [N] [left|middle|right]` (default 1 left): N press/release pairs of that button and
    ///   nothing else, every pointer event at the cursor position the window started with.
    /// - `right-click`: `clicks 1 right`.
    /// - `drag`: a left press at the starting cursor position, moves with left held that change the
    ///   position, a release where the moves ended; before it only left clicks at the cursor (the tap
    ///   of a tap-and-a-half clicks); no other buttons or keys.
    public func check(_ name: String, arguments: [String] = []) throws -> String {
        switch name {
        case "moves-only": return try checkMovesOnly()
        case "no-buttons":
            try requireNoButtons()
            return "no buttons"
        case "no-keys":
            try requireNoKeys()
            return "no keys"
        case "clicks":
            var count: Int = 1
            var button: OracleButton = .left
            for a in arguments {
                if let n = Int(a), n > 0 { count = n }
                else if let b = OracleButton(rawValue: a) { button = b }
                else { throw OracleError("clicks: unknown argument \(a)") }
            }
            return try checkClicks(count, button)
        case "right-click": return try checkClicks(1, .right)
        case "drag": return try checkDrag()
        case _ where OracleTimeline.gestureCheckNames.contains(name):
            return try gestureCheck(name, arguments: arguments)
        default:
            throw OracleError("unknown check \(name) (known: \(OracleTimeline.checkNames.joined(separator: ", ")))")
        }
    }

    private var pressSteps: [(OracleButton, OraclePoint)] {
        steps.compactMap { if case .press(let b, let p) = $0 { return (b, p) }; return nil }
    }
    private var releaseSteps: [(OracleButton, OraclePoint)] {
        steps.compactMap { if case .release(let b, let p) = $0 { return (b, p) }; return nil }
    }
    var pointerPositions: [OraclePoint] {
        steps.flatMap { (s: OracleStep) -> [OraclePoint] in
            switch s {
            case .move(_, let a, let b, _): return [a, b]
            case .press(_, let p), .release(_, let p), .scroll(_, let p, _): return [p]
            default: return []
            }
        }
    }

    func requireNoKeys() throws {
        let keys: Int = steps.filter { if case .key = $0 { return true }; return false }.count
        if keys > 0 { throw OracleError("expected no key events, got \(keys)") }
    }

    func requireNoButtons() throws {
        if heldBefore != 0 { throw OracleError("button mask \(heldBefore) already held when the window starts") }
        for s in steps {
            switch s {
            case .press, .release, .scroll: throw OracleError("expected no buttons, got \(s)")
            default: continue
            }
        }
    }

    private func checkMovesOnly() throws -> String {
        try requireNoButtons()
        try requireNoKeys()
        let moves: [(Int, OraclePoint, OraclePoint)] = steps.compactMap {
            if case .move(let n, let a, let b, _) = $0 { return (n, a, b) }; return nil
        }
        let total: Int = moves.reduce(0) { $0 + $1.0 }
        guard let first = moves.first, let last = moves.last, first.1 != last.2 else {
            throw OracleError("expected pointer moves that change the position, got \(total) move events")
        }
        return "\(total) move events \(first.1)->\(last.2), no buttons, no keys"
    }

    /// The cursor position a gesture should act at: where the window started, else the first pointer event.
    var reference: OraclePoint? { cursorBefore ?? pointerPositions.first }

    private func checkClicks(_ count: Int, _ button: OracleButton) throws -> String {
        try requireNoKeys()
        if heldBefore != 0 { throw OracleError("button mask \(heldBefore) already held when the window starts") }
        let p = pressSteps, r = releaseSteps
        guard p.count == count, r.count == count, p.allSatisfy({ $0.0 == button }), r.allSatisfy({ $0.0 == button }) else {
            throw OracleError("expected \(count) \(button.rawValue) click(s), got presses [\(p.map { "\($0.0.rawValue) \($0.1)" }.joined(separator: ", "))] and \(r.count) release(s)")
        }
        // Press and release must alternate with nothing held in between other than the button itself.
        var held: Bool = false
        for s in steps {
            switch s {
            case .press:
                if held { throw OracleError("press while the button is still held") }
                held = true
            case .release:
                held = false
            case .move(_, let a, let b, let h) where h != 0:
                if a != b { throw OracleError("cursor moved while the button was held: \(s)") }
            case .scroll:
                throw OracleError("unexpected scroll: \(s)")
            default:
                continue
            }
        }
        guard let at = reference else { throw OracleError("no pointer events") }
        if let off = pointerPositions.first(where: { $0 != at }) {
            throw OracleError("expected every pointer event at the cursor \(at), got one at \(off)")
        }
        return "\(count) \(button.rawValue) click(s) at \(at)"
    }

    private func checkDrag() throws -> String {
        try requireNoKeys()
        if heldBefore != 0 { throw OracleError("button mask \(heldBefore) already held when the window starts") }
        let p = pressSteps, r = releaseSteps
        guard !p.isEmpty, p.count == r.count, p.allSatisfy({ $0.0 == .left }), r.allSatisfy({ $0.0 == .left }) else {
            throw OracleError("expected left presses and releases in pairs, got \(p.count) press(es) and \(r.count) release(s)")
        }
        guard let start = reference else { throw OracleError("no pointer events") }
        guard let pressIndex = steps.lastIndex(where: { if case .press = $0 { return true }; return false }),
              let releaseIndex = steps.lastIndex(where: { if case .release = $0 { return true }; return false }),
              pressIndex < releaseIndex else {
            throw OracleError("release before press")
        }
        // Everything before the drag's press stays at the cursor: no moves, only the clicks of the taps
        // that led into the drag (tap-and-a-half clicks on the first tap).
        for s in steps[..<pressIndex] {
            switch s {
            case .move(_, let a, let b, _) where a != start || b != start:
                throw OracleError("cursor moved before the press: \(s)")
            case .press(_, let q) where q != start, .release(_, let q) where q != start:
                throw OracleError("click away from the cursor \(start) before the drag: \(s)")
            case .scroll:
                throw OracleError("unexpected scroll: \(s)")
            default:
                continue
            }
        }
        if p[p.count - 1].1 != start { throw OracleError("press at \(p[p.count - 1].1), expected the cursor position \(start)") }
        var dragEnd: OraclePoint = start
        var dragEvents: Int = 0
        for s in steps[(pressIndex + 1)..<releaseIndex] {
            switch s {
            case .move(let n, _, let b, let h) where h == OracleButton.left.mask:
                dragEnd = b
                dragEvents += n
            case .scroll:
                throw OracleError("unexpected scroll during the drag: \(s)")
            default:
                continue
            }
        }
        if dragEnd == start { throw OracleError("no movement while the left button was held") }
        if r[r.count - 1].1 != dragEnd { throw OracleError("release at \(r[r.count - 1].1), expected where the drag ended \(dragEnd)") }
        let clicks: String = p.count > 1 ? " after \(p.count - 1) click(s) at the cursor" : ""
        return "drag \(start)->\(dragEnd) with \(dragEvents) move events" + clicks
    }
}
