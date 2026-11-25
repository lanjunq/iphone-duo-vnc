import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Forwards one finger's raw touch stream to `PointerEngine` and decides nothing itself: tap, drag and
/// move are classified by the engine. It begins as soon as a single finger goes down, reports every
/// move, and ends when that finger lifts. A second finger cancels it (the two-finger recognizers take
/// over), and it never starts again until all fingers are up.
final class OneFingerTouchRecognizer: UIGestureRecognizer {
    private weak var tracked: UITouch?

    /// `UITouch.timestamp` of the tracked touch's latest event (seconds, system uptime).
    private(set) var timestamp: TimeInterval = 0

    /// Location of the tracked touch (its latest known position) in `view`'s coordinates.
    func trackedLocation(in view: UIView?) -> CGPoint {
        tracked?.location(in: view) ?? location(in: view)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        let fingersDown: Int = event.allTouches?.filter { (t: UITouch) -> Bool in
            t.phase != .ended && t.phase != .cancelled
        }.count ?? touches.count
        if state == .possible, tracked == nil, touches.count == 1, fingersDown == 1, let touch = touches.first {
            tracked = touch
            timestamp = touch.timestamp
            state = .began
            return
        }
        for touch in touches where touch !== tracked {
            ignore(touch, for: event)
        }
        switch state {
        case .began, .changed:
            state = .cancelled
        case .possible:
            state = .failed
        default:
            break
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = tracked, touches.contains(touch), state == .began || state == .changed else { return }
        timestamp = touch.timestamp
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let touch = tracked, touches.contains(touch), state == .began || state == .changed else { return }
        timestamp = touch.timestamp
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        if state == .began || state == .changed {
            state = .cancelled
        } else if state == .possible {
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        tracked = nil
    }
}
