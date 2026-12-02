import Foundation
import CoreGraphics
import Testing
@testable import DuoVNCKit

@Suite struct ToolbarLayoutTests {
    let items = ToolbarItem.layoutItems

    func assertSane(_ p: ToolbarLayout.Placement, frame: CGRect, keepOut: [CGRect] = []) {
        let rects = Array(p.frames.values)
        #expect(p.fits)
        #expect(p.frames.count == items.count)
        for r in rects {
            #expect(frame.insetBy(dx: -0.001, dy: -0.001).contains(r))
            #expect(r.width >= 44 - 0.001 && r.height >= 44 - 0.001)
            for k in keepOut { #expect(!r.intersects(k)) }
        }
        for i in rects.indices {
            for j in rects.indices where j > i {
                #expect(rects[i].intersection(rects[j]).width <= 0.001 || rects[i].intersection(rects[j]).height <= 0.001)
            }
        }
    }

    @Test func innerLandscapeBottomBarIsOneCenteredRowOfComfortableKeys() {
        let frame = CGRect(x: 0, y: 534, width: 951, height: 101)
        let p = ToolbarLayout.layout(items: items, in: frame, axis: .bottom)
        #expect(p.lanes == 1)
        assertSane(p, frame: frame)
        for r in p.frames.values { #expect(r.height <= ToolbarStyle.maxLaneThickness + 0.001) }
        let unit = p.frames["gestures"]!.width
        #expect(abs(unit - ToolbarStyle.maxKeyLength) < 0.001)
        #expect(abs(p.frames["zoom"]!.width - (2 * unit + ToolbarStyle.keySpacing)) < 0.01)
        let left = p.frames["gestures"]!.minX, right = p.frames["disconnect"]!.maxX
        #expect(abs((left + right) / 2 - frame.midX) < 0.01)
        // Order and grouping: 手势 键盘 | ⊖⊕ | 锁定 | 断开.
        #expect(abs(p.frames["keyboard"]!.minX - p.frames["gestures"]!.maxX - ToolbarStyle.keySpacing) < 0.01)
        #expect(abs(p.frames["zoom"]!.minX - p.frames["keyboard"]!.maxX - ToolbarStyle.groupSpacing) < 0.01)
        #expect(p.frames["disconnect"]!.minX > p.frames["lock"]!.maxX)
    }

    @Test func tooSmallBarsShrinkEveryKeyInsteadOfHidingAny() {
        let frame = CGRect(x: 0, y: 0, width: 300, height: 52)
        let p = ToolbarLayout.layout(items: items, in: frame, axis: .bottom, maxLanes: 1)
        #expect(!p.fits)
        #expect(p.frames.count == items.count)
    }

    @Test func sideBarStacksTheKeysTopToBottom() {
        let frame = CGRect(x: 580, y: 0, width: 73, height: 381)
        let p = ToolbarLayout.layout(items: items, in: frame, axis: .side)
        assertSane(p, frame: frame)
        #expect(p.frames["disconnect"]!.minY > p.frames["lock"]!.maxY)
        #expect(p.frames["keyboard"]!.minY > p.frames["gestures"]!.maxY)
    }

    @Test func foldKeepOutSplitsRows() {
        let frame = CGRect(x: 0, y: 500, width: 890, height: 126)
        let fold = CGRect(x: 435, y: 500, width: 20, height: 126)
        let p = ToolbarLayout.layout(items: items, in: frame, axis: .bottom, keepOut: [fold])
        assertSane(p, frame: frame, keepOut: [fold])
        #expect(p.frames.values.contains { $0.maxX <= 435 })
        #expect(p.frames.values.contains { $0.minX >= 455 })
    }

    @Test func degenerateFramesPlaceNothing() {
        let p = ToolbarLayout.layout(items: items, in: .zero, axis: .bottom)
        #expect(p.frames.isEmpty && !p.fits)
        let q = ToolbarLayout.layout(items: [], in: CGRect(x: 0, y: 0, width: 100, height: 100), axis: .bottom)
        #expect(q.frames.isEmpty)
        let n = ToolbarLayout.layout(items: items, in: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), axis: .side)
        #expect(n.frames.isEmpty)
    }

    @Test func lanesPackTowardOuterEdgeAndCapThickness() {
        // Outer screen portrait: lots of vertical room. One lane, at most 52 pt thick, at the bottom.
        let frame = CGRect(x: 0, y: 262, width: 466, height: 416)
        let p = ToolbarLayout.layout(items: items, in: frame, axis: .bottom)
        assertSane(p, frame: frame)
        #expect(p.lanes == 1)
        for r in p.frames.values { #expect(r.height <= ToolbarStyle.maxLaneThickness + 0.001) }
        let maxY = p.frames.values.map { $0.maxY }.max()!
        #expect(abs(maxY - (frame.maxY - 4)) < 0.01)
        #expect(p.band.maxY == frame.maxY - 4)
        for r in p.frames.values { #expect(p.band.insetBy(dx: -0.01, dy: -0.01).contains(r)) }
    }

    @Test func theTreeIsTwoLevelsAndSmall() {
        #expect(ToolbarItem.allCases == [.gestures, .keyboard, .zoom, .lock, .disconnect])
        #expect(ControlCategory.gestures.actions == [.click, .doubleClick, .rightClick, .swipeUp, .swipeDown])
        #expect(ControlCategory.keyboard.actions == [.showKeyboard, .password, .dictation])
        for c in ControlCategory.allCases {
            for a in c.actions {
                if case .toggleCategory = a { Issue.record("categories do not nest") }
            }
        }
        #expect(ToolbarItem.zoom.actions == [.zoomOut, .zoomIn] && ToolbarItem.zoom.weight == 2)
        #expect(ToolbarItem.allCases.compactMap(\.category) == [.gestures, .keyboard])
    }

    @Test func longPressOnPasswordOpensTheManualField() {
        #expect(ControlAction.password.longPressAction == .manualPassword)
        let keys: [ControlAction] = ControlCategory.allCases.flatMap(\.actions)
            + ToolbarItem.allCases.flatMap(\.actions) + KeyStripContent.scrolling + KeyStripContent.pinned
        #expect(!keys.contains(.manualPassword))                    // no key of its own
        #expect(keys.filter { $0.longPressAction != nil } == [.password])
        var s = ToolbarState()
        s.toggle(.keyboard)
        s.performed(.manualPassword)
        #expect(s.openCategory == nil)
        s.setInputLocked(true)
        #expect(!s.isEnabled(.password) && !s.isEnabled(.manualPassword))
    }

    @Test func swipesSendControlArrows() {
        #expect(ControlAction.swipeUp.keyCombo!.keyEvents == [
            KeyEvent(keysym: 0xffe3, down: true), KeyEvent(keysym: 0xff52, down: true),
            KeyEvent(keysym: 0xff52, down: false), KeyEvent(keysym: 0xffe3, down: false)])
        #expect(ControlAction.swipeDown.keyCombo!.keyEvents.map(\.keysym) == [0xffe3, 0xff54, 0xff54, 0xffe3])
        #expect(ControlAction.click.keyCombo == nil)
    }

    @Test func categoryRowsOpenCloseAndFollowTheirActions() {
        var s = ToolbarState()
        s.toggle(.gestures)
        #expect(s.openCategory == .gestures && s.appearance(for: .toggleCategory(.gestures)) == .on)
        s.performed(.rightClick)
        #expect(s.openCategory == .gestures)   // pointer actions may repeat
        s.toggle(.keyboard)
        #expect(s.openCategory == .keyboard)   // another category replaces it
        s.performed(.password)
        #expect(s.openCategory == nil)
        s.toggle(.keyboard)
        s.performed(.dictation)
        #expect(s.openCategory == nil)          // the dictation panel takes over too
        s.toggle(.gestures); s.toggle(.gestures)
        #expect(s.openCategory == nil)
        s.toggle(.gestures)
        s.setInputLocked(true)
        #expect(s.openCategory == nil)
        s.toggle(.keyboard)
        #expect(s.openCategory == nil)
        #expect(!s.isEnabled(.toggleCategory(.gestures)))
    }

    @Test func aTrackpadTapClosesTheOpenCategoryRow() {
        var s = ToolbarState()
        var closed = s.trackpadTapped()
        #expect(!closed)
        s.toggle(.gestures)
        closed = s.trackpadTapped()
        #expect(closed)
        #expect(s.openCategory == nil)
        closed = s.trackpadTapped()
        #expect(!closed)
    }

    @Test func modifierStatesUseDistinctSystemStyles() {
        var s = ToolbarState()
        #expect(ToolbarStyle.buttonStyle(s.appearance(for: .modifier(.command))) == .glass)
        s.latch.tap(.command)
        #expect(ToolbarStyle.buttonStyle(s.appearance(for: .modifier(.command))) == .glassAccentLabel)
        s.latch.tap(.command)
        #expect(ToolbarStyle.buttonStyle(s.appearance(for: .modifier(.command))) == .prominent)
        #expect(ToolbarStyle.buttonStyle(s.appearance(for: .disconnect)) == .prominentDestructive)
    }
}

@Suite struct FoldLayoutTests {
    let aspect: CGFloat = 16.0 / 9.0
    let bounds = CGRect(x: 0, y: 0, width: 890, height: 626)

    @Test func noDivisionMatchesPlainLayout() {
        let input = LayoutEngine.Input(bounds: bounds, remoteAspectRatio: aspect)
        #expect(LayoutEngine.layout(input, divisions: []) == LayoutEngine.layout(input))
    }

    @Test func laptopPostureSplitsAtTheFold() {
        let fold = CGRect(x: 0, y: 303, width: 890, height: 20)
        let o = LayoutEngine.layout(.init(bounds: bounds, remoteAspectRatio: aspect), divisions: [fold])
        #expect(o.axis == .bottom)
        #expect(o.desktopFrame == CGRect(x: 0, y: 0, width: 890, height: 303))
        #expect(o.toolbarFrame == CGRect(x: 0, y: 323, width: 890, height: 303))
        #expect(!o.desktopFrame.intersects(fold))
        #expect(!o.toolbarFrame.intersects(fold))
    }

    @Test func laptopPostureDesktopIsTopAlignedWithoutBars() {
        // Inner screen portrait at 100°: the desktop is as tall as its content and starts at the top.
        let fold = CGRect(x: 0, y: 456, width: 669, height: 39)
        let o = LayoutEngine.layout(.init(bounds: CGRect(x: 0, y: 0, width: 669, height: 951),
                                          safeAreaInsets: LayoutInsets(bottom: 34), remoteAspectRatio: aspect),
                                    divisions: [fold])
        #expect(o.desktopFrame == CGRect(x: 0, y: 0, width: 669, height: 376))
        #expect(o.toolbarFrame == CGRect(x: 0, y: 495, width: 669, height: 422))
    }

    @Test func bookPostureLaysOutAsUnfolded() {
        // A vertical fold (inner screen sideways, partly folded) splits nothing.
        let fold = CGRect(x: 435, y: 0, width: 20, height: 626)
        let input = LayoutEngine.Input(bounds: bounds, remoteAspectRatio: aspect)
        #expect(LayoutEngine.layout(input, divisions: [fold]) == LayoutEngine.layout(input))
        #expect(LayoutEngine.laptopFold(input, divisions: [fold]) == nil)
        let wide = LayoutEngine.Input(bounds: CGRect(x: 0, y: 0, width: 890, height: 200), remoteAspectRatio: aspect)
        let short = CGRect(x: 435, y: 0, width: 20, height: 200)
        #expect(LayoutEngine.layout(wide, divisions: [short]) == LayoutEngine.layout(wide))
    }

    @Test func foldFreeRectKeepsContentOffTheFold() {
        let portrait = CGRect(x: 0, y: 0, width: 669, height: 917)
        let laptop = LayoutEngine.foldFreeRect(in: portrait, divisions: [CGRect(x: 0, y: 456, width: 669, height: 39)])
        #expect(laptop == CGRect(x: 0, y: 495, width: 669, height: 422))
        // Fold right at the bottom edge: the part above it.
        let low = LayoutEngine.foldFreeRect(in: portrait, divisions: [CGRect(x: 0, y: 890, width: 669, height: 20)])
        #expect(low == CGRect(x: 0, y: 0, width: 669, height: 890))
        let landscape = CGRect(x: 0, y: 0, width: 951, height: 635)
        // Book posture: the whole screen, as unfolded.
        let book = LayoutEngine.foldFreeRect(in: landscape, divisions: [CGRect(x: 456, y: 0, width: 39, height: 669)])
        #expect(book == landscape)
        #expect(LayoutEngine.foldFreeRect(in: landscape, divisions: []) == landscape)
        #expect(LayoutEngine.foldFreeRect(in: landscape, divisions: [CGRect(x: 2000, y: 0, width: 5, height: 5)]) == landscape)
    }

    @Test func foldTooCloseToEdgeFallsBackWithKeepOut() {
        // Horizontal division leaving only 30 pt below: plain layout, division as keep-out.
        let fold = CGRect(x: 0, y: 586, width: 890, height: 10)
        let o = LayoutEngine.layout(.init(bounds: bounds, remoteAspectRatio: aspect), divisions: [fold])
        #expect(o.axis == .bottom)
        #expect(o.desktopFrame.height == 500)
        #expect(o.toolbarKeepOutRects == [CGRect(x: 0, y: 586, width: 890, height: 10)])
    }

    @Test func divisionOutsideUsableAreaIgnored() {
        let input = LayoutEngine.Input(bounds: bounds, remoteAspectRatio: aspect)
        let o = LayoutEngine.layout(input, divisions: [CGRect(x: 2000, y: 0, width: 10, height: 10)])
        #expect(o == LayoutEngine.layout(input))
    }
}

@Suite struct LoupeGeometryTests {
    @Test func sourceSideMagnifiesTheView() {
        // Fitted 3840 px into 890 pt: scale 0.2318. A 140 pt loupe at 4x shows ~151 px.
        let s = LoupeGeometry.sourceSide(loupeSize: 140, viewportScale: 890.0 / 3840.0)
        #expect(s == 152 || s == 150)
        #expect(Int(s) % 2 == 0)
        #expect(LoupeGeometry.sourceSide(loupeSize: 140, viewportScale: 100) == 16)
        #expect(LoupeGeometry.sourceSide(loupeSize: 140, viewportScale: 0.001) == 512)
        #expect(LoupeGeometry.sourceSide(loupeSize: 140, viewportScale: .nan) == 16)
    }

    @Test func sourceRectCentersAndClamps() {
        let size = CGSize(width: 3840, height: 2160)
        #expect(LoupeGeometry.sourceRect(cursorPixel: (1000, 1000), remoteSize: size, side: 100) == CGRect(x: 950, y: 950, width: 100, height: 100))
        #expect(LoupeGeometry.sourceRect(cursorPixel: (3, 2), remoteSize: size, side: 100) == CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(LoupeGeometry.sourceRect(cursorPixel: (3839, 2159), remoteSize: size, side: 100) == CGRect(x: 3740, y: 2060, width: 100, height: 100))
        #expect(LoupeGeometry.sourceRect(cursorPixel: (5, 5), remoteSize: CGSize(width: 40, height: 30), side: 100) == CGRect(x: 0, y: 0, width: 40, height: 30))
        #expect(LoupeGeometry.sourceRect(cursorPixel: (0, 0), remoteSize: .zero, side: 100) == .zero)
    }

    @Test func crosshairFollowsClampedCursor() {
        let src = CGRect(x: 0, y: 0, width: 100, height: 100)
        let p = LoupeGeometry.crosshairPoint(cursorPixel: (9, 49), source: src, loupeSize: CGSize(width: 200, height: 200))
        #expect(p == CGPoint(x: 19, y: 99))
        let c = LoupeGeometry.crosshairPoint(cursorPixel: (1000, 1000), source: CGRect(x: 950, y: 950, width: 100, height: 100), loupeSize: CGSize(width: 100, height: 100))
        #expect(c == CGPoint(x: 50.5, y: 50.5))
    }

    @Test func frameAvoidsCursor() {
        let b = CGRect(x: 0, y: 0, width: 890, height: 500)
        // Cursor on the left, low → top right.
        #expect(LoupeGeometry.frame(cursorView: CGPoint(x: 100, y: 400), bounds: b, size: 140) == CGRect(x: 738, y: 12, width: 140, height: 140))
        // Cursor on the right → top left.
        #expect(LoupeGeometry.frame(cursorView: CGPoint(x: 800, y: 400), bounds: b, size: 140) == CGRect(x: 12, y: 12, width: 140, height: 140))
        // Cursor near the top on the right → bottom left.
        #expect(LoupeGeometry.frame(cursorView: CGPoint(x: 800, y: 50), bounds: b, size: 140) == CGRect(x: 12, y: 348, width: 140, height: 140))
        // Tiny bounds shrink the loupe instead of overflowing.
        let tiny = LoupeGeometry.frame(cursorView: .zero, bounds: CGRect(x: 0, y: 0, width: 100, height: 60), size: 140)
        #expect(tiny.height == 36)
    }
}

@Suite struct HostKeyTrustTests {
    @Test func verdicts() {
        #expect(HostKeyTrust.evaluate(pinned: nil, presented: "ab") == .firstUse)
        #expect(HostKeyTrust.evaluate(pinned: "", presented: "ab") == .firstUse)
        #expect(HostKeyTrust.evaluate(pinned: "AB:CD", presented: "abcd") == .trusted)
        #expect(HostKeyTrust.evaluate(pinned: "abcd", presented: "abce") == .mismatch(pinned: "abcd"))
    }

    @Test func formatting() {
        #expect(HostKeyTrust.formatted("abcdef0123") == "ABCD EF01 23")
        #expect(HostKeyTrust.formatted(String(repeating: "a", count: 64)).split(separator: " ").count == 16)
    }
}

@Suite struct HardwareKeyMapTests {
    @Test func specialKeysAndModifiers() {
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x28) == 0xff0d)
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x58) == 0xff0d)
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x29) == 0xff1b)
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x2A) == 0xff08)
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x3A) == 0xffbe)   // F1
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x45) == 0xffc9)   // F12
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x50) == 0xff51)   // left
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x52) == 0xff52)   // up
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0xE3) == 0xffeb)   // left GUI = command
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0xE7) == 0xffeb)
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0xE1) == 0xffe1)
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x04) == nil)      // "a" is a character key
        #expect(HardwareKeyMap.keysym(forHIDUsage: 0x39) == nil)      // caps lock not forwarded
        #expect(HardwareKeyMap.isModifier(usage: 0xE2))
        #expect(!HardwareKeyMap.isModifier(usage: 0x28))
    }

    @Test func characterKeys() {
        #expect(HardwareKeyMap.characterKeysyms(characters: "A", charactersIgnoringModifiers: "a", commandControlOrOptionHeld: false) == [0x41])
        #expect(HardwareKeyMap.characterKeysyms(characters: "ç", charactersIgnoringModifiers: "c", commandControlOrOptionHeld: true) == [0x63])
        #expect(HardwareKeyMap.characterKeysyms(characters: "", charactersIgnoringModifiers: "e", commandControlOrOptionHeld: false) == [0x65])
        #expect(HardwareKeyMap.characterKeysyms(characters: "", charactersIgnoringModifiers: "", commandControlOrOptionHeld: false).isEmpty)
        #expect(HardwareKeyMap.characterKeysyms(characters: "中", charactersIgnoringModifiers: "中", commandControlOrOptionHeld: false) == [0x0100_4E2D])
    }

    // Routing: with the soft keyboard up, the soft-keyboard responder and the session screen split the
    // hardware keyboard between them; every key goes out once.
    private typealias Press = HardwareKeyMap.Press

    @Test func softKeyboardResponderSendsOnlyNonTextKeys() {
        #expect(HardwareKeyMap.softKeyboardKeysym(for: Press(usage: 0x50), composing: false) == 0xff51)  // left
        #expect(HardwareKeyMap.softKeyboardKeysym(for: Press(usage: 0x29), composing: false) == 0xff1b)  // Esc
        #expect(HardwareKeyMap.softKeyboardKeysym(for: Press(usage: 0x3A), composing: false) == 0xffbe)  // F1
        #expect(HardwareKeyMap.softKeyboardKeysym(for: Press(usage: 0x04), composing: false) == nil)     // "a": insertText
        #expect(HardwareKeyMap.softKeyboardKeysym(for: Press(usage: 0x28), composing: false) == nil)     // Return: insertText
        #expect(HardwareKeyMap.softKeyboardKeysym(for: Press(usage: 0x2A), composing: false) == nil)     // Backspace: deleteBackward
        #expect(HardwareKeyMap.softKeyboardKeysym(for: Press(usage: 0xE3), composing: false) == nil)     // ⌘: the session screen
    }

    @Test func composingLeavesArrowsAndEscToTheInputMethod() {
        for usage in [0x29, 0x4F, 0x50, 0x51, 0x52] {
            #expect(HardwareKeyMap.softKeyboardKeysym(for: Press(usage: usage), composing: true) == nil)
        }
    }

    @Test func sessionScreenTakesCommandControlShiftWhileTyping() {
        for usage in [0xE0, 0xE4, 0xE1, 0xE5, 0xE3, 0xE7] {
            #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: usage), softKeyboardUp: true).count == 1)
        }
        // ⌥ is left to the text path, which delivers the composed character.
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0xE2), softKeyboardUp: true).isEmpty)
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0xE6), softKeyboardUp: true).isEmpty)
    }

    @Test func sessionScreenTakesShortcutsButNotPlainTextWhileTyping() {
        let commandC = Press(usage: 0x06, characters: "c", charactersIgnoringModifiers: "c", command: true)
        #expect(HardwareKeyMap.sessionKeysyms(for: commandC, softKeyboardUp: true) == [0x63])
        let controlA = Press(usage: 0x04, characters: "\u{1}", charactersIgnoringModifiers: "a", control: true)
        #expect(HardwareKeyMap.sessionKeysyms(for: controlA, softKeyboardUp: true) == [0x61])
        // Plain and ⌥ characters arrive through insertText; sending them here would type them twice.
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0x04, characters: "a", charactersIgnoringModifiers: "a"),
                                              softKeyboardUp: true).isEmpty)
        let optionC = Press(usage: 0x06, characters: "ç", charactersIgnoringModifiers: "c", option: true)
        #expect(HardwareKeyMap.sessionKeysyms(for: optionC, softKeyboardUp: true).isEmpty)
        // Non-text keys belong to the soft-keyboard responder (it sees them first).
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0x50), softKeyboardUp: true).isEmpty)
    }

    @Test func sessionScreenTakesEveryKeyWithoutTheSoftKeyboard() {
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0x04, characters: "A", charactersIgnoringModifiers: "a"),
                                              softKeyboardUp: false) == [0x41])
        let optionC = Press(usage: 0x06, characters: "ç", charactersIgnoringModifiers: "c", option: true)
        #expect(HardwareKeyMap.sessionKeysyms(for: optionC, softKeyboardUp: false) == [0x63])
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0x50), softKeyboardUp: false) == [0xff51])
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0xE2), softKeyboardUp: false) == [0xffe7])
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0x28), softKeyboardUp: false) == [0xff0d])
        #expect(HardwareKeyMap.sessionKeysyms(for: Press(usage: 0x39), softKeyboardUp: false).isEmpty)   // Caps Lock
    }
}

@Suite struct CursorImageTests {
    @Test func premultiplies() {
        let src = Data([10, 20, 30, 0, 10, 20, 30, 255, 200, 100, 50, 128])
        let out = CursorImage.premultipliedBGRA(src, width: 3, height: 1)!
        #expect(Array(out) == [0, 0, 0, 0, 10, 20, 30, 255, 100, 50, 25, 128])
        #expect(CursorImage.premultipliedBGRA(src, width: 2, height: 1) == nil)
        #expect(CursorImage.premultipliedBGRA(Data(), width: 0, height: 0) == nil)
    }

    @Test func invisibility() {
        #expect(CursorImage.isInvisible(Data([1, 2, 3, 0]), width: 1, height: 1))
        #expect(!CursorImage.isInvisible(Data([1, 2, 3, 255]), width: 1, height: 1))
        #expect(CursorImage.isInvisible(Data(), width: 0, height: 0))
    }
}
