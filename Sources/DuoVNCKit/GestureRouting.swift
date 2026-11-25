import Foundation
import CoreGraphics

/// A gesture the session screen recognizes, before deciding what it means.
public enum SessionGesture: Equatable, Sendable, CaseIterable {
    /// The one-finger touch stream (slides, taps, tap-and-a-half).
    case oneFinger
    case twoFingerTap
    case twoFingerPan
    case pinch
    /// Three or more fingers (`PointerEngine` multi-finger swipe).
    case multiFinger
}

/// What a gesture does.
public enum GestureRoute: Equatable, Sendable {
    /// Nothing at all: no remote input, no cursor motion, no local change.
    case ignore
    /// The trackpad meaning of the gesture (`PointerEngine`: cursor, clicks, drag, right click, scroll).
    case trackpad
    /// Pans the local view (`PointerEngine.panViewport(by:)`); nothing is sent.
    case panView
    /// Zooms (and pans with the centroid) the local view (`PointerEngine` pinch); nothing is sent.
    case zoomView
}

/// Decides what each gesture does, from where it started (`SessionLayout.region(at:)`) and whether
/// input is locked (view-only mode). Pure; the UI asks once when a gesture begins and keeps the answer
/// until it ends.
///
/// - `.none` regions ignore every gesture.
/// - `.pointer` (trackpad): every gesture keeps its trackpad meaning, pinch zooms the view. Locked, only
///   the pinch (local zoom and pan) remains.
/// - `.view` (upper half in the laptop posture): one finger and two fingers pan the view, pinch zooms
///   it, a two-finger tap and a multi-finger swipe do nothing; taps never click. The same when locked,
///   since nothing here reaches the remote side.
public struct GestureRouter: Equatable, Sendable {
    public var inputLocked: Bool

    public init(inputLocked: Bool = false) {
        self.inputLocked = inputLocked
    }

    /// Whether a pinch that began in `region` brings an out-of-view cursor back when it ends
    /// (`PointerEngine.pinchEnded(recallCursor:)`): only on the trackpad and unlocked, since that sends
    /// a pointer move; the laptop posture's upper half and view-only mode never move the cursor.
    public func recallsCursorAfterPinch(startedIn region: TouchRegion) -> Bool {
        region == .pointer && !inputLocked
    }

    public func route(_ gesture: SessionGesture, in region: TouchRegion) -> GestureRoute {
        switch region {
        case .none:
            return .ignore
        case .view:
            switch gesture {
            case .oneFinger, .twoFingerPan: return .panView
            case .pinch: return .zoomView
            case .twoFingerTap, .multiFinger: return .ignore
            }
        case .pointer:
            if gesture == .pinch { return .zoomView }
            return inputLocked ? .ignore : .trackpad
        }
    }
}

public extension Viewport {
    /// The frame of the screen border (a line of `lineWidth` points drawn just outside the remote
    /// screen's edge, following zoom and pan), in view coordinates; `.zero` when invalid.
    func borderFrame(lineWidth: CGFloat) -> CGRect {
        guard isValid, scale > 0 else { return .zero }
        let w: CGFloat = lineWidth.isFinite ? max(0, lineWidth) : 0
        return contentFrame.insetBy(dx: -w, dy: -w)
    }
}
