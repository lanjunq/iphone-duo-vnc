import Foundation

// Gesture regression: a declarative list of scenarios (`GestureScenarioFile`, JSON) is expanded into a
// timed touch timeline (`GesturePlayback`) that the Debug app's gesture-script player feeds into its
// gesture handlers. The player brackets every scenario with clipboard markers on the wire, so the
// mock server's event log can be cut into one window per scenario and checked (`GestureRegression`).

// MARK: - Scenarios (what a person writes)

/// The scenario list file.
public struct GestureScenarioFile: Codable, Equatable, Sendable {
    public var scenarios: [GestureScenario]
    public init(scenarios: [GestureScenario]) { self.scenarios = scenarios }

    public static func load(_ data: Data) throws -> GestureScenarioFile {
        do {
            return try JSONDecoder().decode(GestureScenarioFile.self, from: data)
        } catch {
            throw OracleError("scenario file is not valid: \(error)")
        }
    }
}

/// One scenario: touches to play and the checks its window of the event log must pass.
public struct GestureScenario: Codable, Equatable, Sendable {
    public var name: String
    /// What the scenario verifies (for people; not used).
    public var about: String?
    /// Played before the window opens (not checked), e.g. to put the cursor somewhere first.
    public var setup: [GestureOp]?
    /// The gesture under test.
    public var gesture: [GestureOp]
    /// Checks, each `[name, args...]`: any `OracleTimeline.check` name, `faster-than SCENARIO RATIO`
    /// (this window's cursor travel is at least RATIO times that of SCENARIO's window), or
    /// `probe NAME VALUE` (the app's answer to probe NAME after the gesture is VALUE).
    public var expect: [[String]]
    /// App state the player reports after the gesture, outside the window (`GestureMarker.probe`):
    /// `cursor-visible` (`true` when the local cursor lies inside the visible part of the desktop).
    public var probes: [String]?

    public init(name: String, about: String? = nil, setup: [GestureOp]? = nil, gesture: [GestureOp], expect: [[String]],
                probes: [String]? = nil) {
        self.name = name
        self.about = about
        self.setup = setup
        self.gesture = gesture
        self.expect = expect
        self.probes = probes
    }
}

/// One step of a scenario. Points are an anchor (`at`) plus an `offset` in view points:
/// `desktop` (center of the desktop), `touchpad` (center of the largest touchpad piece outside the
/// desktop) or `button:<toolbar command>` (center of that toolbar button, e.g. `button:escape`).
///
/// - `tap`: one finger down and up in place (`duration`, default 0.08 s).
/// - `hold`: one finger down for `duration` seconds, wobbling by 2 pt (within the tap slop), then up.
/// - `swipe`: one finger moves by `by` in `duration` seconds at constant speed, sampled at 120 Hz,
///   then lifts; `end: "cancel"` cancels the touch (system interruption) instead of lifting.
/// - `wait`: nothing for `duration` seconds.
/// - `two-finger-tap`: two fingers `spread` pt apart (default 40) tap (`duration`, default 0.1 s).
/// - `two-finger-swipe`: two fingers move by `by` in `duration` seconds; `end: "hold"` leaves them
///   down and the scroll running (for a following `multi-finger-swipe` with `from: "scroll"`).
/// - `pinch`: two fingers spread to `scale` times their distance (default 80 pt) in `duration` seconds.
/// - `multi-finger-swipe`: `fingers` fingers (default 3) in a row `spread` pt wide (default 80) move
///   by `by` in `duration` seconds, then lift. `from: "scroll"`: the extra fingers join two that are
///   already scrolling, which keep reporting their scroll until they lift too.
/// - `multi-finger-tap`: `fingers` fingers (default 3) down and up in place (`duration`, default 0.1 s).
/// Two- and multi-finger steps start, as on a real screen, with the first finger landing alone and
/// being cancelled when the second one lands.
public struct GestureOp: Codable, Equatable, Sendable {
    public var op: String
    public var at: String?
    public var offset: [Double]?
    public var by: [Double]?
    public var duration: Double?
    public var scale: Double?
    public var spread: Double?
    public var end: String?
    public var fingers: Int?
    public var from: String?

    public init(op: String, at: String? = nil, offset: [Double]? = nil, by: [Double]? = nil, duration: Double? = nil,
                scale: Double? = nil, spread: Double? = nil, end: String? = nil, fingers: Int? = nil, from: String? = nil) {
        self.op = op
        self.at = at
        self.offset = offset
        self.by = by
        self.duration = duration
        self.scale = scale
        self.spread = spread
        self.end = end
        self.fingers = fingers
        self.from = from
    }
}

// MARK: - Playback (what the app plays)

/// The timeline handed to the app (environment variable `DUOVNC_GESTURE_SCRIPT`). The app decodes
/// the same JSON shape with its own copy of these fields (App/GestureScriptPlayer.swift).
public struct GesturePlayback: Codable, Equatable, Sendable {
    public struct Scenario: Codable, Equatable, Sendable {
        public var name: String
        public var setup: [GestureEvent]
        public var gesture: [GestureEvent]
        public var probes: [String]?
    }
    public var scenarios: [Scenario]
}

/// One timed input event. `t` is seconds from the start of its phase (setup or gesture).
/// `kind`: `one` (one-finger stream), `two-tap`, `scroll` (two-finger drag), `pinch` or `multi`
/// (the stream of `fingers` fingers, three or more).
/// `phase`: `began`, `moved`, `ended` or `cancelled` (`two-tap` only has `ended`).
/// The point (`at` + `x`, `y`) is the finger, or the centroid of the fingers, which lie in a row
/// `spread` pt wide.
public struct GestureEvent: Codable, Equatable, Sendable {
    public var t: Double
    public var kind: String
    public var phase: String
    public var at: String
    public var x: Double
    public var y: Double
    public var spread: Double?
    public var scale: Double?
    public var fingers: Int?
}

public enum GestureExpansion {
    /// Touch sampling rate of the swipes (a 120 Hz display reports touches at this rate).
    public static let sampleRate: Double = 120

    public static func playback(_ file: GestureScenarioFile) throws -> GesturePlayback {
        var names: Set<String> = []
        var out: [GesturePlayback.Scenario] = []
        for s in file.scenarios {
            guard !s.name.isEmpty, s.name.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else {
                throw OracleError("scenario name \"\(s.name)\" must be non-empty ASCII without spaces")
            }
            guard names.insert(s.name).inserted else { throw OracleError("duplicate scenario \(s.name)") }
            out.append(GesturePlayback.Scenario(name: s.name, setup: try events(s.setup ?? [], scenario: s.name),
                                                gesture: try events(s.gesture, scenario: s.name), probes: s.probes))
        }
        return GesturePlayback(scenarios: out)
    }

    /// Expands steps into timed events, back to back from t = 0.
    public static func events(_ ops: [GestureOp], scenario: String = "") throws -> [GestureEvent] {
        var out: [GestureEvent] = []
        var t: Double = 0
        let dt: Double = 1 / sampleRate
        for op in ops {
            func fail(_ why: String) -> OracleError { OracleError("\(scenario): \(op.op): \(why)") }
            let anchor: String = op.at ?? "desktop"
            let off: [Double] = op.offset ?? [0, 0]
            guard off.count == 2 else { throw fail("offset needs [x, y]") }
            let x0: Double = off[0], y0: Double = off[1]
            func ev(_ time: Double, _ kind: String, _ phase: String, _ x: Double, _ y: Double,
                    spread: Double? = nil, scale: Double? = nil, fingers: Int? = nil) -> GestureEvent {
                GestureEvent(t: (time * 10000).rounded() / 10000, kind: kind, phase: phase, at: anchor,
                             x: (x * 100).rounded() / 100, y: (y * 100).rounded() / 100, spread: spread, scale: scale,
                             fingers: fingers)
            }
            func fingerCount() throws -> Int {
                let n: Int = op.fingers ?? 3
                guard n >= 3 else { throw fail("fingers must be at least 3") }
                return n
            }
            func by() throws -> (Double, Double) {
                guard let b = op.by, b.count == 2 else { throw fail("needs by: [dx, dy]") }
                return (b[0], b[1])
            }
            func duration(_ value: Double?) throws -> Double {
                guard let d = op.duration ?? value, d.isFinite, d > 0 else { throw fail("needs a positive duration") }
                return d
            }
            /// The first finger of a two-finger gesture lands alone and is cancelled when the second lands.
            func firstFinger(_ spread: Double) {
                out.append(ev(t, "one", "began", x0 - spread / 2, y0))
                out.append(ev(t + 0.016, "one", "cancelled", x0 - spread / 2, y0))
            }
            switch op.op {
            case "tap":
                let d: Double = try duration(0.08)
                out.append(ev(t, "one", "began", x0, y0))
                out.append(ev(t + d, "one", "ended", x0, y0))
                t += d
            case "hold":
                let d: Double = try duration(nil)
                out.append(ev(t, "one", "began", x0, y0))
                out.append(ev(t + d * 0.3, "one", "moved", x0 + 2, y0))
                out.append(ev(t + d * 0.6, "one", "moved", x0 + 1, y0 - 1))
                out.append(ev(t + d, "one", "ended", x0 + 1, y0 - 1))
                t += d
            case "swipe":
                let d: Double = try duration(nil)
                let (dx, dy): (Double, Double) = try by()
                let n: Int = max(1, Int((d * sampleRate).rounded()))
                out.append(ev(t, "one", "began", x0, y0))
                for k in 1...n {
                    let f: Double = Double(k) / Double(n)
                    out.append(ev(t + Double(k) * d / Double(n), "one", "moved", x0 + dx * f, y0 + dy * f))
                }
                let phase: String
                switch op.end ?? "lift" {
                case "lift": phase = "ended"
                case "cancel": phase = "cancelled"
                default: throw fail("end must be lift or cancel")
                }
                out.append(ev(t + d + dt, "one", phase, x0 + dx, y0 + dy))
                t += d + dt
            case "wait":
                t += try duration(nil)
            case "two-finger-tap":
                let d: Double = try duration(0.1)
                let spread: Double = op.spread ?? 40
                firstFinger(spread)
                out.append(ev(t + d, "two-tap", "ended", x0, y0, spread: spread))
                t += d
            case "two-finger-swipe":
                let d: Double = try duration(nil)
                let (dx, dy): (Double, Double) = try by()
                let spread: Double = op.spread ?? 40
                let n: Int = max(1, Int((d * sampleRate).rounded()))
                firstFinger(spread)
                let start: Double = t + 0.033
                out.append(ev(start, "scroll", "began", x0, y0, spread: spread))
                for k in 1...n {
                    let f: Double = Double(k) / Double(n)
                    out.append(ev(start + Double(k) * d / Double(n), "scroll", "moved", x0 + dx * f, y0 + dy * f, spread: spread))
                }
                switch op.end ?? "lift" {
                case "lift": out.append(ev(start + d + dt, "scroll", "ended", x0 + dx, y0 + dy, spread: spread))
                case "hold": break
                default: throw fail("end must be lift or hold")
                }
                t = start + d + dt
            case "multi-finger-swipe":
                let d: Double = try duration(nil)
                let (dx, dy): (Double, Double) = try by()
                let fingers: Int = try fingerCount()
                let spread: Double = op.spread ?? 80
                let n: Int = max(1, Int((d * sampleRate).rounded()))
                let withScroll: Bool
                switch op.from {
                case nil: withScroll = false
                case "scroll": withScroll = true
                default: throw fail("from must be scroll")
                }
                if !withScroll { firstFinger(spread) }
                let start: Double = withScroll ? t : t + 0.033
                out.append(ev(start, "multi", "began", x0, y0, spread: spread, fingers: fingers))
                for k in 1...n {
                    let f: Double = Double(k) / Double(n)
                    let time: Double = start + Double(k) * d / Double(n)
                    out.append(ev(time, "multi", "moved", x0 + dx * f, y0 + dy * f, spread: spread, fingers: fingers))
                    if withScroll { out.append(ev(time, "scroll", "moved", x0 + dx * f, y0 + dy * f)) }
                }
                out.append(ev(start + d + dt, "multi", "ended", x0 + dx, y0 + dy, spread: spread, fingers: 0))
                if withScroll { out.append(ev(start + d + dt, "scroll", "ended", x0 + dx, y0 + dy)) }
                t = start + d + dt
            case "multi-finger-tap":
                let d: Double = try duration(0.1)
                let fingers: Int = try fingerCount()
                let spread: Double = op.spread ?? 80
                firstFinger(spread)
                out.append(ev(t + 0.033, "multi", "began", x0, y0, spread: spread, fingers: fingers))
                out.append(ev(t + d, "multi", "ended", x0, y0, spread: spread, fingers: 0))
                t += d
            case "pinch":
                let d: Double = try duration(nil)
                guard let scale = op.scale, scale.isFinite, scale > 0 else { throw fail("needs a positive scale") }
                let spread: Double = op.spread ?? 80
                let n: Int = max(1, Int((d * sampleRate).rounded()))
                firstFinger(spread)
                let start: Double = t + 0.033
                out.append(ev(start, "pinch", "began", x0, y0, spread: spread, scale: 1))
                for k in 1...n {
                    let s: Double = 1 + (scale - 1) * Double(k) / Double(n)
                    out.append(ev(start + Double(k) * d / Double(n), "pinch", "moved", x0, y0, spread: spread * s, scale: s))
                }
                out.append(ev(start + d + dt, "pinch", "ended", x0, y0, spread: spread * scale, scale: scale))
                t = start + d + dt
            default:
                throw fail("unknown step (tap, hold, swipe, wait, two-finger-tap, two-finger-swipe, pinch, multi-finger-swipe, multi-finger-tap)")
            }
        }
        return out
    }
}

// MARK: - Evaluation

/// Clipboard texts the app's player sends around each scenario.
public enum GestureMarker {
    public static let prefix: String = "gesture-script "
    public static func begin(_ name: String) -> String { prefix + "begin " + name }
    public static func end(_ name: String) -> String { prefix + "end " + name }
    /// Sent instead of playing a scenario the app cannot play (e.g. an anchor that is not on screen).
    public static func error(_ name: String) -> String { prefix + "error " + name + ": " }
    public static let done: String = prefix + "done"
    /// The app's answer to a probe, sent after the scenario's end marker.
    public static func probe(_ name: String, _ probe: String, _ value: String) -> String {
        prefix + "probe " + name + " " + probe + "=" + value
    }
}

public struct GestureResult: Equatable, Sendable {
    public var name: String
    public var passed: Bool
    /// One line per check (`PASS ...` / `FAIL ...`), or why the window could not be found.
    public var lines: [String]
    /// The reduced steps of the window (empty when it was not found).
    public var steps: [String]
    public var cursorBefore: String?
}

public enum GestureRegression {
    /// Cuts `events` into one window per scenario (between its begin and end markers) and runs the
    /// scenario's checks on it.
    public static func evaluate(_ file: GestureScenarioFile, events: [OracleEvent]) -> [GestureResult] {
        var begin: [String: Int] = [:], end: [String: Int] = [:], errors: [String: String] = [:]
        var probes: [String: [String: String]] = [:]
        for e in events where e.type == "cuttext" {
            guard let text = e.text, text.hasPrefix(GestureMarker.prefix) else { continue }
            let rest: Substring = text.dropFirst(GestureMarker.prefix.count)
            if rest.hasPrefix("begin ") { begin[String(rest.dropFirst(6))] = e.seq }
            else if rest.hasPrefix("end ") { end[String(rest.dropFirst(4))] = e.seq }
            else if rest.hasPrefix("probe ") {
                let parts: [Substring] = rest.dropFirst(6).split(separator: " ", maxSplits: 1)
                if parts.count == 2, let eq = parts[1].firstIndex(of: "=") {
                    probes[String(parts[0]), default: [:]][String(parts[1][..<eq])] = String(parts[1][parts[1].index(after: eq)...])
                }
            }
            else if rest.hasPrefix("error ") {
                let body: Substring = rest.dropFirst(6)
                if let colon = body.range(of: ": ") {
                    errors[String(body[..<colon.lowerBound])] = String(body[colon.upperBound...])
                }
            }
        }
        var timelines: [String: OracleTimeline] = [:]
        for s in file.scenarios {
            if let b = begin[s.name], let e = end[s.name], b < e {
                timelines[s.name] = OracleTimeline(events: events, from: b, to: e)
            }
        }
        return file.scenarios.map { (s: GestureScenario) -> GestureResult in
            guard let timeline = timelines[s.name] else {
                let why: String = errors[s.name].map { "app could not play it: \($0)" }
                    ?? "no begin/end markers in the event log (the app did not play it)"
                return GestureResult(name: s.name, passed: false, lines: ["FAIL \(why)"], steps: [], cursorBefore: nil)
            }
            var lines: [String] = []
            var passed: Bool = !s.expect.isEmpty
            if s.expect.isEmpty { lines.append("FAIL no checks") }
            for check in s.expect {
                guard let name = check.first else { continue }
                let args: [String] = Array(check.dropFirst())
                let label: String = check.joined(separator: " ")
                do {
                    let message: String
                    if name == "faster-than" {
                        message = try fasterThan(timeline, args, timelines)
                    } else if name == "probe" {
                        guard args.count == 2 else { throw OracleError("probe needs NAME VALUE") }
                        guard let got = probes[s.name]?[args[0]] else { throw OracleError("the app did not answer probe \(args[0])") }
                        if got != args[1] { throw OracleError("probe \(args[0]) is \(got), expected \(args[1])") }
                        message = "\(args[0]) = \(got)"
                    } else {
                        message = try timeline.check(name, arguments: args)
                    }
                    lines.append("PASS \(label): \(message)")
                } catch {
                    passed = false
                    lines.append("FAIL \(label): \(error)")
                }
            }
            return GestureResult(name: s.name, passed: passed, lines: lines, steps: timeline.steps.map(\.description),
                                 cursorBefore: timeline.cursorBefore?.description)
        }
    }

    private static func fasterThan(_ timeline: OracleTimeline, _ args: [String],
                                   _ all: [String: OracleTimeline]) throws -> String {
        guard args.count == 2, let ratio = Double(args[1]), ratio > 0 else {
            throw OracleError("faster-than needs SCENARIO RATIO")
        }
        guard let other = all[args[0]] else { throw OracleError("no window for scenario \(args[0])") }
        let mine: Double = timeline.travel, theirs: Double = other.travel
        guard theirs > 0 else { throw OracleError("\(args[0]) did not move the cursor") }
        let actual: Double = mine / theirs
        let text: String = String(format: "travel %.0f px vs %.0f px in %@ (x%.1f, need x%.1f)", mine, theirs, args[0], actual, ratio)
        if actual < ratio { throw OracleError(text) }
        return text
    }

    /// The report: one block per scenario, failures with their reduced steps, and a total line.
    public static func report(_ results: [GestureResult], verbose: Bool = false) -> String {
        var out: [String] = []
        let width: Int = results.map(\.name.count).max() ?? 0
        for r in results {
            out.append("\(r.passed ? "PASS" : "FAIL")  \(r.name.padding(toLength: width, withPad: " ", startingAt: 0))")
            if !r.passed || verbose {
                for line in r.lines { out.append("      \(line)") }
            }
            if !r.passed {
                if let c = r.cursorBefore { out.append("      cursor before: \(c)") }
                out.append(r.steps.isEmpty ? "      steps: none" : "      steps:")
                for s in r.steps { out.append("        \(s)") }
            }
        }
        let passed: Int = results.filter(\.passed).count
        out.append("\(passed)/\(results.count) scenarios passed")
        return out.joined(separator: "\n")
    }
}
