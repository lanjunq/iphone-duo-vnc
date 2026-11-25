import Foundation

/// Checks used by the gesture regression (`GestureRegression`), on top of the basic ones in
/// `OracleTimeline.check(_:arguments:)`.
extension OracleTimeline {
    /// Names handled by `gestureCheck(_:arguments:)`.
    public static let gestureCheckNames: [String] = [
        "continuous", "press-interval", "scroll-only", "nothing", "released", "no-drag", "presses", "moved", "key-tap",
        "key-sequence",
    ]

    /// - `continuous [PX]` (default 24): the first pointer event of the window lies within PX pixels
    ///   (per axis) of the cursor position the window started with, i.e. touching down did not jump.
    /// - `press-interval MS`: at least two left presses, each within MS milliseconds of the previous one.
    /// - `scroll-only up|down|left|right`: wheel clicks, all in that direction; no button presses, no
    ///   cursor motion, no keys.
    /// - `nothing`: the window is empty (no pointer, key or clipboard event).
    /// - `released`: no mouse button and no key is still held when the window ends.
    /// - `no-drag`: the cursor never moves while a button is held.
    /// - `presses N [left|middle|right]` (default left): exactly N presses and N releases of that button.
    /// - `moved`: the cursor position changes.
    /// - `key-tap KEYSYM` (decimal or 0x hex): exactly that key pressed and released, nothing else.
    /// - `key-sequence KEYSYM+|KEYSYM- ...`: exactly these key downs (+) and ups (-) in this order,
    ///   nothing else (e.g. `0xffe3+ 0xff52+ 0xff52- 0xffe3-` for ⌃↑).
    func gestureCheck(_ name: String, arguments: [String]) throws -> String {
        switch name {
        case "continuous":
            let tolerance: Int = try intArgument(arguments.first, default: 24, name: name)
            guard let before = cursorBefore else {
                throw OracleError("no cursor position before the window (put a move in the scenario's setup)")
            }
            guard let first = firstPointer else { throw OracleError("no pointer events") }
            let dx: Int = abs(first.x - before.x), dy: Int = abs(first.y - before.y)
            if dx > tolerance || dy > tolerance {
                throw OracleError("first pointer event \(first) is \(max(dx, dy)) px from the cursor \(before), more than \(tolerance)")
            }
            return "first pointer event \(first) is \(max(dx, dy)) px from the cursor \(before)"

        case "press-interval":
            let limit: Int = try intArgument(arguments.first, default: 400, name: name)
            let lefts: [OraclePress] = presses.filter { $0.button == .left }
            guard lefts.count >= 2 else { throw OracleError("expected at least 2 left presses, got \(lefts.count)") }
            var gaps: [Int] = []
            for i in 1..<lefts.count { gaps.append(Int(((lefts[i].t - lefts[i - 1].t) * 1000).rounded())) }
            if let slow = gaps.first(where: { $0 > limit }) {
                throw OracleError("left presses \(slow) ms apart, more than \(limit) ms (gaps \(gaps.map(String.init).joined(separator: ", ")) ms)")
            }
            return "left presses \(gaps.map(String.init).joined(separator: ", ")) ms apart"

        case "scroll-only":
            guard let direction = arguments.first, ["up", "down", "left", "right"].contains(direction) else {
                throw OracleError("scroll-only needs up, down, left or right")
            }
            try requireNoKeys()
            var clicks: Int = 0
            for s in steps {
                switch s {
                case .scroll(let d, _, let n):
                    if d != direction { throw OracleError("expected only \(direction) scrolling, got \(s)") }
                    clicks += n
                case .press, .release:
                    throw OracleError("expected no button presses, got \(s)")
                case .move(_, let a, let b, _) where a != b:
                    throw OracleError("expected the cursor to stay, got \(s)")
                default:
                    continue
                }
            }
            if clicks == 0 { throw OracleError("expected wheel clicks, got none") }
            return "\(clicks) wheel click(s) \(direction), nothing else"

        case "nothing":
            if let s = steps.first { throw OracleError("expected no events, got \(steps.count) step(s) starting with \(s)") }
            return "no events"

        case "released":
            if heldAfter != 0 { throw OracleError("button mask \(heldAfter) still held when the window ends") }
            var down: Set<Int> = []
            for case .key(let k, let isDown) in steps {
                if isDown { down.insert(k) } else { down.remove(k) }
            }
            if let k = down.first { throw OracleError("key 0x\(String(k, radix: 16)) still held when the window ends") }
            return "no button or key held at the end"

        case "no-drag":
            for case .move(_, let a, let b, let held) in steps where held != 0 && a != b {
                throw OracleError("cursor moved with button mask \(held) held: \(a)->\(b)")
            }
            return "no motion with a button held"

        case "presses":
            let count: Int = try intArgument(arguments.first, default: 1, name: name)
            let button: OracleButton
            if arguments.count > 1 {
                guard let b = OracleButton(rawValue: arguments[1]) else { throw OracleError("presses: unknown button \(arguments[1])") }
                button = b
            } else {
                button = .left
            }
            let p: Int = presses.filter { $0.button == button }.count
            let r: Int = steps.filter { if case .release(let b, _) = $0 { return b == button }; return false }.count
            if p != count || r != count {
                throw OracleError("expected \(count) \(button.rawValue) press(es) and release(s), got \(p) and \(r)")
            }
            return "\(count) \(button.rawValue) press(es)"

        case "moved":
            guard let a = cursorBefore ?? firstPointer, let b = lastPointer, a != b else {
                throw OracleError("expected the cursor to move, it stayed at \(cursorBefore ?? firstPointer.map { $0 } ?? OraclePoint(0, 0))")
            }
            return "cursor \(a)->\(b)"

        case "key-tap":
            guard let text = arguments.first, let keysym = OracleTimeline.parseInt(text) else {
                throw OracleError("key-tap needs a keysym")
            }
            let expected: [OracleStep] = [.key(keysym: keysym, down: true), .key(keysym: keysym, down: false)]
            if steps != expected {
                throw OracleError("expected only key 0x\(String(keysym, radix: 16)) down and up, got \(steps.count) step(s)")
            }
            return "key 0x\(String(keysym, radix: 16)) down and up, no pointer events"

        case "key-sequence":
            var expected: [OracleStep] = []
            for token in arguments {
                guard let sign = token.last, sign == "+" || sign == "-",
                      let keysym = OracleTimeline.parseInt(String(token.dropLast())) else {
                    throw OracleError("key-sequence: \(token) is not KEYSYM+ or KEYSYM-")
                }
                expected.append(.key(keysym: keysym, down: sign == "+"))
            }
            if expected.isEmpty { throw OracleError("key-sequence needs at least one key") }
            if steps != expected {
                throw OracleError("expected \(arguments.joined(separator: " ")), got \(steps.map(\.description).joined(separator: ", "))")
            }
            return arguments.joined(separator: " ") + ", nothing else"

        default:
            throw OracleError("unknown check \(name)")
        }
    }

    /// Straight-line cursor travel over the window, in pixels: from the cursor position the window
    /// started with (or its first pointer event) to its last pointer event.
    public var travel: Double {
        guard let a = cursorBefore ?? firstPointer, let b = lastPointer else { return 0 }
        let dx: Double = Double(b.x - a.x), dy: Double = Double(b.y - a.y)
        return (dx * dx + dy * dy).squareRoot()
    }

    static func parseInt(_ text: String) -> Int? {
        if text.hasPrefix("0x") || text.hasPrefix("0X") { return Int(text.dropFirst(2), radix: 16) }
        return Int(text)
    }

    private func intArgument(_ text: String?, default value: Int, name: String) throws -> Int {
        guard let text else { return value }
        guard let n = OracleTimeline.parseInt(text), n >= 0 else { throw OracleError("\(name): \(text) is not a number") }
        return n
    }
}
