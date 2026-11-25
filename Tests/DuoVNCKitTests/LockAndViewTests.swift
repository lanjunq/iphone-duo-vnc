import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

@Suite struct GestureRouterTests {
    @Test func pointerRegionIsTheTrackpadUntilLocked() {
        let open = GestureRouter()
        for g in [SessionGesture.oneFinger, .twoFingerTap, .twoFingerPan, .multiFinger] {
            #expect(open.route(g, in: .pointer) == .trackpad)
        }
        #expect(open.route(.pinch, in: .pointer) == .zoomView)
        let locked = GestureRouter(inputLocked: true)
        for g in [SessionGesture.oneFinger, .twoFingerTap, .twoFingerPan, .multiFinger] {
            #expect(locked.route(g, in: .pointer) == .ignore)
        }
        // Looking closer stays possible while locked.
        #expect(locked.route(.pinch, in: .pointer) == .zoomView)
    }

    @Test func viewRegionControlsTheViewAndNeverTheRemote() {
        for router in [GestureRouter(), GestureRouter(inputLocked: true)] {
            #expect(router.route(.oneFinger, in: .view) == .panView)
            #expect(router.route(.twoFingerPan, in: .view) == .panView)
            #expect(router.route(.pinch, in: .view) == .zoomView)
            #expect(router.route(.twoFingerTap, in: .view) == .ignore)
            #expect(router.route(.multiFinger, in: .view) == .ignore)
            for g in SessionGesture.allCases { #expect(router.route(g, in: .view) != .trackpad) }
        }
    }

    @Test func noneRegionIgnoresEverything() {
        for router in [GestureRouter(), GestureRouter(inputLocked: true)] {
            for g in SessionGesture.allCases { #expect(router.route(g, in: .none) == .ignore) }
        }
    }
}

@Suite struct LockToolbarTests {
    @Test func onlyLockDisconnectAndZoomWorkWhileLocked() {
        let top = ToolbarItem.allCases.flatMap(\.actions).filter { $0.isAvailableWhileLocked }
        #expect(top == [.zoomOut, .zoomIn, .toggleLock, .disconnect])
        for c in ControlCategory.allCases {
            for a in c.actions { #expect(!a.isAvailableWhileLocked) }
        }
        var state = ToolbarState()
        state.setInputLocked(true)
        #expect(!state.isEnabled(.toggleCategory(.gestures)) && !state.isEnabled(.key(.escape)))
        #expect(state.isEnabled(.toggleLock) && state.isEnabled(.disconnect) && state.isEnabled(.zoomIn))
    }

    @Test func lockModeLooksDifferentFromALatchedModifier() {
        var state = ToolbarState()
        state.setInputLocked(true)
        state.latch.set(.command, .locked)
        #expect(state.label(for: .toggleLock).symbol == "lock.fill")
        #expect(state.label(for: .modifier(.command)).symbol == "command")
        #expect(ToolbarState().label(for: .toggleLock).symbol == "lock.open")
    }
}

@Suite struct FitAreaViewportTests {
    let remote = CGSize(width: 1920, height: 1080)

    @Test func fittedScreenIsScaledToAndCenteredInTheFitArea() {
        var v = Viewport(remoteSize: remote, viewSize: CGSize(width: 466, height: 434))
        v.setViewSize(CGSize(width: 466, height: 434), fitArea: CGRect(x: 2, y: 82, width: 462, height: 350), edgeMargin: 2)
        #expect(v.isFitted)
        #expect(abs(v.fitScale - 462.0 / 1920.0) < 1e-9)
        let f = v.contentFrame
        #expect(abs(f.minX - 2) < 1e-6)
        #expect(abs(f.midY - (82 + 175)) < 1e-6)
        // Panning a fitted screen does nothing.
        v.pan(by: CGVector(dx: 30, dy: -40))
        #expect(v.contentFrame == f)
    }

    @Test func zoomedContentUsesTheWholeViewUpToTheEdgeMargin() {
        var v = Viewport(remoteSize: remote, viewSize: CGSize(width: 466, height: 434))
        v.setViewSize(CGSize(width: 466, height: 434), fitArea: CGRect(x: 2, y: 82, width: 462, height: 350), edgeMargin: 2)
        v.setZoomRelativeToFit(4, around: CGPoint(x: 233, y: 257))
        // Far past every edge: clamped so the remote edge sits 2 pt inside the view.
        v.pan(by: CGVector(dx: 10_000, dy: 10_000))
        #expect(abs(v.contentFrame.minX - 2) < 1e-6 && abs(v.contentFrame.minY - 2) < 1e-6)
        v.pan(by: CGVector(dx: -100_000, dy: -100_000))
        #expect(abs(v.contentFrame.maxX - 464) < 1e-6 && abs(v.contentFrame.maxY - 432) < 1e-6)
        // The visible window is the whole view, not the fit area.
        #expect(v.visibleRemoteRect.height * v.scale > 420)
    }

    @Test func slightlyZoomedContentMovesWithinTheView() {
        var v = Viewport(remoteSize: remote, viewSize: CGSize(width: 466, height: 434))
        v.setViewSize(CGSize(width: 466, height: 434), fitArea: CGRect(x: 2, y: 82, width: 462, height: 350), edgeMargin: 2)
        // 1.2x: taller than the fit area's free height? 260 * 1.2 = 312 < 350, still centered.
        v.setZoomRelativeToFit(1.2, around: CGPoint(x: 233, y: 257))
        // Wider than the view though, so horizontally it covers the view up to the margin.
        v.pan(by: CGVector(dx: 1000, dy: 0))
        #expect(abs(v.contentFrame.minX - 2) < 1e-6)
    }

    @Test func borderFrameHugsTheContent() {
        let v = Viewport(remoteSize: remote, viewSize: CGSize(width: 960, height: 540))
        #expect(v.borderFrame(lineWidth: 1) == CGRect(x: -1, y: -1, width: 962, height: 542))
        let bad = Viewport(remoteSize: .zero, viewSize: CGSize(width: 10, height: 10))
        #expect(bad.borderFrame(lineWidth: 1) == .zero)
    }

    @Test func garbageFitAreaFallsBackToTheView() {
        var v = Viewport(remoteSize: remote, viewSize: CGSize(width: 960, height: 540))
        v.setViewSize(CGSize(width: 960, height: 540), fitArea: CGRect(x: CGFloat.nan, y: 0, width: 5, height: 5), edgeMargin: .infinity)
        #expect(v.fitArea == nil && v.edgeMargin == 0)
        v.setViewSize(CGSize(width: 960, height: 540), fitArea: CGRect(x: 5000, y: 0, width: 5, height: 5))
        #expect(v.fitBounds == CGRect(x: 0, y: 0, width: 960, height: 540))
        #expect(v.isFitted)
    }
}

@Suite struct ViewPanTests {
    func zoomedEngine() -> PointerEngine {
        var e = PointerEngine(viewport: Viewport(remoteSize: CGSize(width: 1920, height: 1080),
                                                 viewSize: CGSize(width: 960, height: 540)))
        _ = e.zoom(to: 4)
        return e
    }

    @Test func panMovesTheViewButNotTheCursorAndSendsNothing() {
        var e = zoomedEngine()
        let cursor = e.cursor
        let before = e.viewport
        let out = e.panViewport(by: CGVector(dx: 200, dy: 100))
        #expect(out.count == 1)
        #expect(out.allSatisfy { if case .viewportChanged = $0 { return true } else { return false } })
        #expect(e.cursor == cursor)
        #expect(e.viewport.offset.x == before.offset.x + 200)
    }

    @Test func layoutPassesDoNotPullThePannedViewBack() {
        var e = zoomedEngine()
        _ = e.panViewport(by: CGVector(dx: 2000, dy: 2000))   // cursor (screen center) now far outside
        let panned = e.viewport
        #expect(e.setViewSize(CGSize(width: 960, height: 540)).isEmpty)
        #expect(e.viewport == panned)
        // The next trackpad move brings the cursor back into view.
        _ = e.oneFingerBegan(TouchSample(location: CGPoint(x: 100, y: 100), timestamp: 10))
        _ = e.oneFingerMoved(TouchSample(location: CGPoint(x: 120, y: 100), timestamp: 10.1))
        let v = e.cursorViewPoint
        #expect(v.x >= 0 && v.x <= 960 && v.y >= 0 && v.y <= 540)
    }

    @Test func fittedViewDoesNotPan() {
        var e = PointerEngine(viewport: Viewport(remoteSize: CGSize(width: 1920, height: 1080),
                                                 viewSize: CGSize(width: 960, height: 540)))
        #expect(e.panViewport(by: CGVector(dx: 50, dy: 50)).isEmpty)
    }
}
