import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Forwards the touch stream of three or more fingers to `PointerEngine` (`multiFinger…`), which
/// decides whether it is a swipe: it begins once `minimumFingers` fingers are down at the same time,
/// then reports every move and every change in the number of fingers (`fingerCount`, the centroid of
/// the fingers still down), and ends when the last finger lifts. A touch sequence that never reaches
/// `minimumFingers` fails when its last finger lifts.
final class MultiFingerTouchRecognizer: UIGestureRecognizer {
    var minimumFingers: Int = 3

    /// The fingers down, in the order they landed.
    private var fingers: [UITouch] = []
    /// Centroid of the fingers down at the latest event, in window coordinates (kept when the last lifts).
    private var lastCentroid: CGPoint = .zero

    /// `UITouch.timestamp` of the latest event (seconds, system uptime).
    private(set) var timestamp: TimeInterval = 0

    /// Fingers down now.
    var fingerCount: Int { fingers.count }

    /// Centroid of the fingers down (their latest positions) in `view`'s coordinates.
    func centroid(in view: UIView?) -> CGPoint {
        guard let window = self.view?.window else { return location(in: view) }
        return window.convert(lastCentroid, to: view)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        for touch in touches where !fingers.contains(touch) { fingers.append(touch) }
        update(touches)
        switch state {
        case .possible where fingers.count >= minimumFingers: state = .began
        case .began, .changed: state = .changed
        default: break
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        update(touches)
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        lift(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        fingers.removeAll { touches.contains($0) }
        timestamp = touches.first?.timestamp ?? timestamp
        if state == .began || state == .changed {
            state = .cancelled
        } else if state == .possible {
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        fingers = []
    }

    private func lift(_ touches: Set<UITouch>) {
        fingers.removeAll { touches.contains($0) }
        update(touches)
        let active: Bool = state == .began || state == .changed
        if fingers.isEmpty {
            state = active ? .ended : .failed
        } else if active {
            state = .changed
        }
    }

    private func update(_ touches: Set<UITouch>) {
        timestamp = touches.first?.timestamp ?? timestamp
        guard !fingers.isEmpty else { return }
        var sum: CGPoint = .zero
        for finger in fingers {
            let p: CGPoint = finger.location(in: nil)
            sum.x += p.x
            sum.y += p.y
        }
        lastCentroid = CGPoint(x: sum.x / CGFloat(fingers.count), y: sum.y / CGFloat(fingers.count))
    }
}
