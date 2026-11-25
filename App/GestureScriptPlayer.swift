#if DEBUG
import UIKit
import UIKit.UIGestureRecognizerSubclass

// Gesture-script player (Debug builds only), driven by `scripts/gesture-regression.sh`.
//
// The environment variable `DUOVNC_GESTURE_SCRIPT` names a JSON timeline (the output of
// `rfbmock gestures expand`, shape documented in Sources/RFBMockOracle/GestureRegression.swift).
// Once the session delivers input, the player plays each scenario on the main thread at its real
// timing and feeds the events into the session screen's gesture handlers: the one-finger stream goes
// to the same call the `OneFingerTouchRecognizer` action makes, the multi-finger stream to the same
// call the `MultiFingerTouchRecognizer` action makes, and the two-finger tap, scroll and
// pinch handlers receive stand-in recognizers that report the scripted state, location, translation
// and scale. Every touch-down first goes through the same pointer-area filter as the real recognizers
// (`gestureRecognizer(_:shouldReceive:)`), and a touch that lands on a control taps that control.
// So the engine, the layout's area filter, the toolbar, input pacing and the network all run for real;
// UIKit's touch delivery and recognizer arbitration (which recognizer wins, the one-finger recognizer
// failing when a second finger lands) are not exercised.
//
// Each scenario is bracketed on the wire by clipboard markers (`GestureMarker`), sent only once the
// input pacer has delivered everything before them, so the server log can be cut per scenario.

/// What the session screen offers the player. Points are in the root view's coordinates.
protocol GestureScriptHost: AnyObject {
    var scriptRootView: UIView { get }
    /// The pointer input (gesture entry points and probes).
    var scriptPointer: GestureScriptPointer { get }
    /// True once input reaches the server and nothing is waiting in the pacer.
    var scriptInputIdle: Bool { get }
    var scriptInputReady: Bool { get }
    /// Center of an anchor: `desktop`, `touchpad`, `button:<ControlAction.id>` (a toolbar or category
    /// row key); nil if it is not on screen.
    func scriptAnchor(_ name: String) -> CGPoint?
    /// A key of the strip above the soft keyboard (`strip:<ControlAction.id>`), which lives in the
    /// keyboard's window rather than under the root view, so it is tapped directly.
    func scriptStripKey(_ name: String) -> UIControl?
    func scriptMarker(_ text: String)
}

/// The pointer input's part of the session screen (`PointerInputController`). Points are in the root
/// view's coordinates.
@MainActor
protocol GestureScriptPointer: AnyObject {
    /// The answer to a probe (`GestureScenario.probes`).
    func scriptProbe(_ name: String) -> String
    /// Whether a touch landing at `point` would reach the pointer recognizers.
    func scriptAcceptsPointerTouch(at point: CGPoint) -> Bool
    func scriptOneFinger(_ state: UIGestureRecognizer.State, at point: CGPoint, timestamp: TimeInterval)
    /// The multi-finger stream: `fingers` fingers down with their centroid at `point`.
    func scriptMultiFinger(_ state: UIGestureRecognizer.State, at point: CGPoint, fingers: Int, timestamp: TimeInterval)
    func scriptTwoFingerTap(_ recognizer: UITapGestureRecognizer)
    func scriptScroll(_ recognizer: UIPanGestureRecognizer)
    func scriptPinch(_ recognizer: UIPinchGestureRecognizer)
}

/// The timeline, decoded with the same field names as `GesturePlayback` in RFBMockOracle.
private struct ScriptPlayback: Decodable {
    struct Scenario: Decodable {
        var name: String
        var setup: [ScriptEvent]
        var gesture: [ScriptEvent]
        var probes: [String]?
    }
    var scenarios: [Scenario]
}

private struct ScriptEvent: Decodable {
    var t: Double
    var kind: String
    var phase: String
    var at: String
    var x: Double
    var y: Double
    var spread: Double?
    var scale: Double?
    var fingers: Int?
}

@MainActor
final class GestureScriptPlayer {
    private static var current: GestureScriptPlayer?

    private weak var host: GestureScriptHost?
    private let playback: ScriptPlayback
    /// Anchor centers, resolved once when playback starts.
    private var anchors: [String: CGPoint] = [:]

    /// Starts playback if `DUOVNC_GESTURE_SCRIPT` is set (once per process).
    static func startIfRequested(host: GestureScriptHost) {
        guard current == nil, let path = DebugLaunch.gestureScriptPath else { return }
        guard let data = FileManager.default.contents(atPath: path) else {
            log("cannot read \(path)")
            return
        }
        do {
            let playback: ScriptPlayback = try JSONDecoder().decode(ScriptPlayback.self, from: data)
            let player: GestureScriptPlayer = GestureScriptPlayer(host: host, playback: playback)
            current = player
            Task { @MainActor in await player.run() }
        } catch {
            log("invalid script: \(error)")
        }
    }

    private init(host: GestureScriptHost, playback: ScriptPlayback) {
        self.host = host
        self.playback = playback
    }

    private static func log(_ text: String) {
        NSLog("DuoVNC gesture-script: %@", text)
        print("gesture-script: \(text)")
        fflush(stdout)
    }

    private func run() async {
        // Wait for input to flow (connected, first frame, pacer gate open) and the layout to settle.
        for _ in 0..<600 {
            if host?.scriptInputReady == true { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard host?.scriptInputReady == true else {
            GestureScriptPlayer.log("input never became ready")
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        GestureScriptPlayer.log("playing \(playback.scenarios.count) scenarios")
        for scenario in playback.scenarios {
            guard let host else { return }
            let all: [ScriptEvent] = scenario.setup + scenario.gesture
            var missing: [String] = []
            // Keys of a category row or the key strip appear during the scenario; they are found when tapped.
            for name in Set(all.map(\.at)) where !name.hasPrefix("strip:") && !name.hasPrefix("button:") {
                if let p = host.scriptAnchor(name) { anchors[name] = p } else { missing.append(name) }
            }
            if !missing.isEmpty {
                await waitIdle()
                host.scriptMarker("gesture-script error \(scenario.name): anchor \(missing.sorted().joined(separator: ", ")) is not on screen")
                GestureScriptPlayer.log("\(scenario.name): skipped, anchor \(missing) is not on screen")
                continue
            }
            await play(scenario.setup)
            await waitIdle()
            host.scriptMarker("gesture-script begin \(scenario.name)")
            await play(scenario.gesture)
            await waitIdle()
            host.scriptMarker("gesture-script end \(scenario.name)")
            for probe in scenario.probes ?? [] {
                host.scriptMarker("gesture-script probe \(scenario.name) \(probe)=\(host.scriptPointer.scriptProbe(probe))")
            }
            GestureScriptPlayer.log("\(scenario.name): played")
        }
        await waitIdle()
        host?.scriptMarker("gesture-script done")
        GestureScriptPlayer.log("done")
    }

    /// Until the pacer has sent everything, then a quiet half second (longer than any gesture timeout
    /// of the engine, so the next scenario starts from a clean state).
    private func waitIdle() async {
        for _ in 0..<200 {
            if host?.scriptInputIdle != false { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        for _ in 0..<200 {
            if host?.scriptInputIdle != false { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - Playing

    private enum OneFingerTarget {
        case none
        case pointer
        case control(UIControl)
        case stripKey(UIControl)
    }

    private var oneFinger: OneFingerTarget = .none
    private var twoFingerAccepted: Bool = false
    private var multiFingerAccepted: Bool = false
    private let tap: ScriptedTapRecognizer = ScriptedTapRecognizer(target: nil, action: nil)
    private let pan: ScriptedPanRecognizer = ScriptedPanRecognizer(target: nil, action: nil)
    private let pinch: ScriptedPinchRecognizer = ScriptedPinchRecognizer(target: nil, action: nil)

    /// Plays events at their times relative to now; touch timestamps are the scripted times on the
    /// `UITouch.timestamp` clock (system uptime), so classification does not depend on scheduling jitter.
    private func play(_ events: [ScriptEvent]) async {
        let clock: ContinuousClock = ContinuousClock()
        let start: ContinuousClock.Instant = clock.now
        let base: TimeInterval = ProcessInfo.processInfo.systemUptime
        for event in events {
            let due: ContinuousClock.Instant = start + .milliseconds(Int64((event.t * 1000).rounded()))
            if due > clock.now { try? await Task.sleep(until: due, clock: clock) }
            dispatch(event, timestamp: base + event.t)
        }
    }

    private func point(_ e: ScriptEvent, dx: Double = 0) -> CGPoint {
        let a: CGPoint = anchors[e.at] ?? host?.scriptAnchor(e.at) ?? .zero
        return CGPoint(x: a.x + CGFloat(e.x + dx), y: a.y + CGFloat(e.y))
    }

    private func state(_ phase: String) -> UIGestureRecognizer.State {
        switch phase {
        case "began": return .began
        case "moved": return .changed
        case "ended": return .ended
        default: return .cancelled
        }
    }

    private func dispatch(_ e: ScriptEvent, timestamp: TimeInterval) {
        guard let host else { return }
        let p: CGPoint = point(e)
        let phase: UIGestureRecognizer.State = state(e.phase)
        switch e.kind {
        case "one":
            if phase == .began, e.at.hasPrefix("strip:") {
                // The strip is not under the root view: a tap on its key is delivered to the key.
                oneFinger = host.scriptStripKey(e.at).map { OneFingerTarget.stripKey($0) } ?? .none
            } else if phase == .began {
                if host.scriptPointer.scriptAcceptsPointerTouch(at: p) {
                    oneFinger = .pointer
                } else if let control = host.scriptRootView.hitTest(p, with: nil) as? UIControl, control.isEnabled {
                    oneFinger = .control(control)
                } else {
                    oneFinger = .none
                }
            }
            switch oneFinger {
            case .pointer:
                host.scriptPointer.scriptOneFinger(phase, at: p, timestamp: timestamp)
            case .control(let control):
                if phase == .ended && control.bounds.contains(control.convert(p, from: host.scriptRootView)) {
                    control.sendActions(for: .touchUpInside)
                }
            case .stripKey(let control):
                if phase == .ended && control.isEnabled { control.sendActions(for: .touchUpInside) }
            case .none:
                break
            }
            if phase == .ended || phase == .cancelled { oneFinger = .none }
        case "multi":
            let fingers: Int = e.fingers ?? 3
            if phase == .began { multiFingerAccepted = fingersAccepted(e, count: fingers) }
            guard multiFingerAccepted else { return }
            host.scriptPointer.scriptMultiFinger(phase, at: p, fingers: fingers, timestamp: timestamp)
        case "two-tap":
            guard bothFingersAccepted(e) else { return }
            tap.configure(root: host.scriptRootView, location: p, state: .ended)
            host.scriptPointer.scriptTwoFingerTap(tap)
        case "scroll":
            if phase == .began { twoFingerAccepted = bothFingersAccepted(e) }
            guard twoFingerAccepted else { return }
            pan.configure(root: host.scriptRootView, centroid: p, state: phase)
            host.scriptPointer.scriptScroll(pan)
        case "pinch":
            if phase == .began { twoFingerAccepted = bothFingersAccepted(e) }
            guard twoFingerAccepted else { return }
            pinch.configure(root: host.scriptRootView, centroid: p, scale: CGFloat(e.scale ?? 1), state: phase)
            host.scriptPointer.scriptPinch(pinch)
        default:
            GestureScriptPlayer.log("unknown event kind \(e.kind)")
        }
    }

    private func bothFingersAccepted(_ e: ScriptEvent) -> Bool { fingersAccepted(e, count: 2) }

    /// Whether every one of `count` fingers in a row `spread` pt wide (default 40) around the point
    /// reaches the pointer recognizers.
    private func fingersAccepted(_ e: ScriptEvent, count: Int) -> Bool {
        guard let host, count >= 2 else { return false }
        let spread: Double = e.spread ?? 40
        return (0..<count).allSatisfy { (i: Int) -> Bool in
            host.scriptPointer.scriptAcceptsPointerTouch(at: point(e, dx: spread * (Double(i) / Double(count - 1) - 0.5)))
        }
    }
}

// MARK: - Stand-in recognizers

/// Reports a scripted state and location to `SessionViewController.handleTwoFingerTap`.
private final class ScriptedTapRecognizer: UITapGestureRecognizer {
    private var scriptedState: UIGestureRecognizer.State = .possible
    private var scriptedLocation: CGPoint = .zero
    private weak var root: UIView?

    func configure(root: UIView, location: CGPoint, state: UIGestureRecognizer.State) {
        self.root = root
        scriptedLocation = location
        scriptedState = state
    }

    override var state: UIGestureRecognizer.State {
        get { scriptedState }
        set { scriptedState = newValue }
    }

    override var numberOfTouches: Int { 2 }

    override func location(in view: UIView?) -> CGPoint {
        root?.convert(scriptedLocation, to: view) ?? scriptedLocation
    }
}

/// Reports a scripted state, centroid and translation to `handleScroll`. The translation is the
/// centroid's travel since the last `setTranslation`, like `UIPanGestureRecognizer`.
private final class ScriptedPanRecognizer: UIPanGestureRecognizer {
    private var scriptedState: UIGestureRecognizer.State = .possible
    private var centroid: CGPoint = .zero
    private var origin: CGPoint = .zero
    private weak var root: UIView?

    func configure(root: UIView, centroid: CGPoint, state: UIGestureRecognizer.State) {
        self.root = root
        if state == .began { origin = centroid }
        self.centroid = centroid
        scriptedState = state
    }

    override var state: UIGestureRecognizer.State {
        get { scriptedState }
        set { scriptedState = newValue }
    }

    override var numberOfTouches: Int { 2 }

    override func location(in view: UIView?) -> CGPoint {
        root?.convert(centroid, to: view) ?? centroid
    }

    override func translation(in view: UIView?) -> CGPoint {
        guard let root else { return CGPoint(x: centroid.x - origin.x, y: centroid.y - origin.y) }
        let a: CGPoint = root.convert(origin, to: view), b: CGPoint = root.convert(centroid, to: view)
        return CGPoint(x: b.x - a.x, y: b.y - a.y)
    }

    override func setTranslation(_ translation: CGPoint, in view: UIView?) {
        // Only resetting to zero is used: the next translation counts from the current centroid.
        let base: CGPoint = root.map { $0.convert(translation, from: view) } ?? translation
        let zero: CGPoint = root.map { $0.convert(CGPoint.zero, from: view) } ?? .zero
        origin = CGPoint(x: centroid.x - (base.x - zero.x), y: centroid.y - (base.y - zero.y))
    }
}

/// Reports a scripted state, centroid and cumulative scale to `handlePinch`.
private final class ScriptedPinchRecognizer: UIPinchGestureRecognizer {
    private var scriptedState: UIGestureRecognizer.State = .possible
    private var centroid: CGPoint = .zero
    private var scriptedScale: CGFloat = 1
    private weak var root: UIView?

    func configure(root: UIView, centroid: CGPoint, scale: CGFloat, state: UIGestureRecognizer.State) {
        self.root = root
        self.centroid = centroid
        scriptedScale = scale
        scriptedState = state
    }

    override var state: UIGestureRecognizer.State {
        get { scriptedState }
        set { scriptedState = newValue }
    }

    override var scale: CGFloat {
        get { scriptedScale }
        set { scriptedScale = newValue }
    }

    override var numberOfTouches: Int { 2 }

    override func location(in view: UIView?) -> CGPoint {
        root?.convert(centroid, to: view) ?? centroid
    }
}
#endif
