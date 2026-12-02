import Foundation

/// The session controls, as a shallow tree: a few top-level items in the toolbar, two of which are
/// categories whose actions appear in one row next to the toolbar. Only what a takeover needs and
/// the phone cannot do by itself is here. The layout and the views are generated from this; what
/// each action sends is defined with it (`ControlAction.keyCombo`, and the pointer actions of
/// `PointerEngine`).
///
/// Toolbar, left to right: 手势 ▸ | 键盘 ▸ | ⊖ ⊕ | 锁定 | 断开
/// - 手势 ▸ 单击 双击 右键 上滑 下滑
/// - 键盘 ▸ 键盘 密码 口述 (a long press on 密码: the manual password field)
/// With the soft keyboard up, the key strip above it has the keys typing needs that the phone's
/// keyboard lacks (`KeyStripContent`).
public enum ToolbarItem: String, CaseIterable, Sendable {
    case gestures, keyboard, zoom, lock, disconnect

    /// The category this item opens, if it is one.
    public var category: ControlCategory? {
        switch self {
        case .gestures: return .gestures
        case .keyboard: return .keyboard
        case .zoom, .lock, .disconnect: return nil
        }
    }

    /// What the item's key does: opening its category, or its action(s); the zoom pair has one
    /// action per half (⊖ first).
    public var actions: [ControlAction] {
        switch self {
        case .gestures: return [.toggleCategory(.gestures)]
        case .keyboard: return [.toggleCategory(.keyboard)]
        case .zoom: return [.zoomOut, .zoomIn]
        case .lock: return [.toggleLock]
        case .disconnect: return [.disconnect]
        }
    }

    /// The zoom pair takes two key lengths (one position).
    public var weight: Int { self == .zoom ? 2 : 1 }

    /// Keys of one group are `keySpacing` apart, groups `groupSpacing`: [手势 键盘] [⊖ ⊕] [锁定] [断开].
    public var group: Int {
        switch self {
        case .gestures, .keyboard: return 0
        case .zoom: return 1
        case .lock: return 2
        case .disconnect: return 3
        }
    }

    /// `ToolbarLayout` items, in visual order.
    public static var layoutItems: [ToolbarLayout.Item] {
        allCases.map { ToolbarLayout.Item(id: $0.rawValue, weight: $0.weight, group: $0.group) }
    }
}

/// The second level: what a category key opens.
public enum ControlCategory: String, CaseIterable, Sendable {
    case gestures, keyboard

    public var actions: [ControlAction] {
        switch self {
        case .gestures: return [.click, .doubleClick, .rightClick, .swipeUp, .swipeDown]
        case .keyboard: return [.showKeyboard, .password, .dictation]
        }
    }
}

/// Everything a session control can do.
public enum ControlAction: Hashable, Sendable {
    // 手势: pointer actions at the cursor (for when the gesture is awkward), and the Mac trackpad's
    // three-finger swipes.
    case click, doubleClick, rightClick
    /// Mission Control (the trackpad's swipe up).
    case swipeUp
    /// App Exposé (the trackpad's swipe down).
    case swipeDown
    // 键盘
    case showKeyboard
    /// Types this Mac's saved login password after Face ID (`SessionController.typeSavedPassword`).
    case password
    /// The field for typing a password or one-time code by hand: 密码's long press, and what 密码
    /// falls back to when no Mac login password is saved. Not a key of its own.
    case manualPassword
    /// The dictation panel: a draft typed, pasted or dictated on the phone, sent as key presses.
    case dictation
    // Toolbar
    case toggleCategory(ControlCategory)
    case zoomOut, zoomIn, toggleLock, disconnect
    // Key strip
    /// A special key, wrapped with the latched modifiers.
    case key(SpecialKey)
    /// Modifier latch: off → one-shot → locked → off.
    case modifier(ModifierKey)
    case hideKeyboard

    /// A stable name (test anchors, logs): the category's name for a category key, the key's or
    /// modifier's name on the key strip, otherwise the action's name.
    public var id: String {
        switch self {
        case .toggleCategory(let c): return c.rawValue
        case .key(let k): return String(describing: k)
        case .modifier(let m): return String(describing: m)
        default: return String(describing: self)
        }
    }

    /// The trackpad swipe an action stands for (上滑, 下滑).
    public var trackpadSwipe: TrackpadSwipe? {
        switch self {
        case .swipeUp: return .up
        case .swipeDown: return .down
        default: return nil
        }
    }

    /// What a long press on the action's key does, if anything.
    public var longPressAction: ControlAction? { self == .password ? .manualPassword : nil }

    /// The keys an action presses as one combination (see `TrackpadSwipe.keyCombo`).
    public var keyCombo: KeyCombo? { trackpadSwipe?.keyCombo }

    /// Whether the action's category row closes after it: the keyboard, the password field and the
    /// dictation panel take over the screen; pointer actions and swipes may be repeated, so the row stays.
    public var closesCategory: Bool {
        self == .showKeyboard || self == .password || self == .manualPassword || self == .dictation
    }

    /// Whether the action works while input is locked (view-only mode): unlocking, disconnecting,
    /// and the local zoom (it sends nothing to the Mac).
    public var isAvailableWhileLocked: Bool {
        switch self {
        case .toggleLock, .disconnect, .zoomOut, .zoomIn, .hideKeyboard: return true
        default: return false
        }
    }
}

/// A Mac trackpad multi-finger swipe, named by the way the fingers move. VNC cannot send trackpad
/// gestures, so each one presses the macOS default shortcut of what the swipe does on a Mac. The one
/// definition for the 手势 ▸ 上滑 / 下滑 keys and the multi-finger swipes of `PointerEngine`.
public enum TrackpadSwipe: String, CaseIterable, Sendable {
    case up, down, left, right

    /// ⌃↑ Mission Control, ⌃↓ App Exposé. Sideways the content follows the fingers, as on a Mac
    /// trackpad: fingers moving left bring in the space on the right (⌃→, "Move right a space"),
    /// fingers moving right the one on the left (⌃←).
    public var keyCombo: KeyCombo {
        switch self {
        case .up: return KeyCombo([.control], .up)
        case .down: return KeyCombo([.control], .down)
        case .left: return KeyCombo([.control], .right)
        case .right: return KeyCombo([.control], .left)
        }
    }
}

/// A key combination pressed in one go: the modifiers go down in `ModifierLatch.order`, the key is
/// pressed and released, the modifiers come up in reverse. Latched modifiers neither apply nor get used up.
public struct KeyCombo: Equatable, Hashable, Sendable {
    public var modifiers: [ModifierKey]
    public var key: SpecialKey

    public init(_ modifiers: [ModifierKey], _ key: SpecialKey) {
        self.modifiers = modifiers
        self.key = key
    }

    public var keyEvents: [KeyEvent] {
        let mods: [ModifierKey] = ModifierLatch.order.filter { modifiers.contains($0) }
        return mods.map { KeyEvent(keysym: $0.keysym, down: true) }
            + KeyMapper.keystroke(for: key)
            + mods.reversed().map { KeyEvent(keysym: $0.keysym, down: false) }
    }
}

/// The key strip above the soft keyboard (the toolbar steps aside while the keyboard is up): keys
/// typing needs that the phone's keyboard lacks, in a row that scrolls sideways, and pinned at its
/// end the keys that must stay in reach. 回车 is the keyboard's own.
public enum KeyStripContent {
    public static let scrolling: [ControlAction] = [
        .key(.escape), .key(.tab),
        .modifier(.command), .modifier(.option), .modifier(.control), .modifier(.shift),
        .key(.left), .key(.up), .key(.down), .key(.right),
    ]
    public static let pinned: [ControlAction] = [.toggleLock, .disconnect, .hideKeyboard]
}

/// What a key shows: an SF Symbol or a short text. `name` is the spoken name (accessibility).
public struct KeyLabel: Equatable, Hashable, Sendable {
    public var name: String
    public var symbol: String?
    public var text: String?

    public init(name: String, symbol: String? = nil, text: String? = nil) {
        self.name = name
        self.symbol = symbol
        self.text = text
    }

    public static func symbol(_ symbol: String, _ name: String) -> KeyLabel { KeyLabel(name: name, symbol: symbol) }
    public static func text(_ text: String, _ name: String? = nil) -> KeyLabel { KeyLabel(name: name ?? text, text: text) }
}

/// How a key is drawn. One grammar for every key:
/// - `normal`: gray key, light label;
/// - `oneShot`: gray key with a light inner outline (a modifier that applies to the next key);
/// - `latched`: inverted, with a short bar at the bottom (a modifier locked on);
/// - `on`: inverted, no bar (a switch that is on: an open category, view-only lock);
/// - `danger`: gray key, red label (断开 only).
public enum KeyAppearance: Equatable, Sendable {
    case normal, oneShot, latched, on, danger

    public init(_ state: ModifierLatch.State) {
        switch state {
        case .off: self = .normal
        case .oneShot: self = .oneShot
        case .locked: self = .latched
        }
    }
}

/// The state the session controls show. Pure: the label, look and availability of every key, and
/// which category row is open, are decided (and tested) here; the views only draw them.
public struct ToolbarState: Equatable, Sendable {
    public private(set) var openCategory: ControlCategory?
    public var latch: ModifierLatch = ModifierLatch()
    public private(set) var inputLocked: Bool = false
    public var canZoomOut: Bool = false
    public var canZoomIn: Bool = true

    public init() {}

    /// A category key was tapped: opens it, or closes it when it is the open one.
    public mutating func toggle(_ category: ControlCategory) {
        guard !inputLocked else { return }
        openCategory = openCategory == category ? nil : category
    }

    /// An action ran: its category row closes if the action says so.
    public mutating func performed(_ action: ControlAction) {
        if action.closesCategory { openCategory = nil }
    }

    /// Closes the open category row (a tap elsewhere).
    public mutating func closeCategory() { openCategory = nil }

    /// A tap on the trackpad (`PointerEngine.lastTouchWasTap`) closes an open category row; slides do
    /// not, so the cursor can be moved between repeated 单击. Returns whether a row closed.
    public mutating func trackpadTapped() -> Bool {
        guard openCategory != nil else { return false }
        openCategory = nil
        return true
    }

    /// Locking closes the open category; locked, categories cannot open.
    public mutating func setInputLocked(_ locked: Bool) {
        inputLocked = locked
        if locked { openCategory = nil }
    }

    public func label(for action: ControlAction) -> KeyLabel {
        switch action {
        case .toggleCategory(.gestures): return .symbol("hand.tap", String(localized: "Gestures", bundle: .module))
        case .toggleCategory(.keyboard): return .symbol("keyboard", String(localized: "Keyboard", bundle: .module))
        case .click: return .text(String(localized: "Click", bundle: .module))
        case .doubleClick: return .text(String(localized: "Double-Click", bundle: .module))
        case .rightClick: return .text(String(localized: "Right-Click", bundle: .module))
        case .swipeUp: return KeyLabel(name: String(localized: "Swipe Up", bundle: .module), symbol: "arrow.up", text: String(localized: "Swipe Up", bundle: .module))
        case .swipeDown: return KeyLabel(name: String(localized: "Swipe Down", bundle: .module), symbol: "arrow.down", text: String(localized: "Swipe Down", bundle: .module))
        case .showKeyboard: return .text(String(localized: "Keyboard", bundle: .module))
        case .password: return .text(String(localized: "Password", bundle: .module))
        case .manualPassword: return .text(String(localized: "Enter Password", bundle: .module))
        case .dictation: return .text(String(localized: "Dictate", bundle: .module))
        case .zoomOut: return .symbol("minus.magnifyingglass", String(localized: "Zoom Out", bundle: .module))
        case .zoomIn: return .symbol("plus.magnifyingglass", String(localized: "Zoom In", bundle: .module))
        case .toggleLock: return inputLocked ? .symbol("lock.fill", String(localized: "Locked", bundle: .module)) : .symbol("lock.open", String(localized: "Lock", bundle: .module))
        // The key shows a short word ("Disconnect" does not fit a key on one line); its spoken name is the full one.
        case .disconnect: return .text(String(localized: "End", bundle: .module, comment: "The disconnect key's short title"),
                                       String(localized: "Disconnect", bundle: .module))
        case .hideKeyboard: return .symbol("keyboard.chevron.compact.down", String(localized: "Hide Keyboard", bundle: .module))
        case .key(let key): return SpecialKey.label(key)
        case .modifier(let m): return m.label
        }
    }

    public func appearance(for action: ControlAction) -> KeyAppearance {
        switch action {
        case .disconnect: return .danger
        case .toggleLock: return inputLocked ? .on : .normal
        case .toggleCategory(let c): return openCategory == c ? .on : .normal
        case .modifier(let m): return KeyAppearance(latch.state(of: m))
        default: return .normal
        }
    }

    /// Locked, only the actions available while locked; ⊖ at fit and ⊕ at the top step are off.
    public func isEnabled(_ action: ControlAction) -> Bool {
        if inputLocked && !action.isAvailableWhileLocked { return false }
        switch action {
        case .zoomOut: return canZoomOut
        case .zoomIn: return canZoomIn
        default: return true
        }
    }
}

public extension ModifierKey {
    var label: KeyLabel {
        switch self {
        case .command: return .symbol("command", "Command")
        case .shift: return .symbol("shift", "Shift")
        case .option: return .symbol("option", "Option")
        case .control: return .symbol("control", "Control")
        }
    }
}

public extension SpecialKey {
    /// Label of a special key on the key strip: the Mac keycap's symbol or name.
    static func label(_ key: SpecialKey) -> KeyLabel {
        switch key {
        case .escape: return .text("esc")
        case .tab: return .text("tab")
        case .returnKey: return .symbol("return", String(localized: "Return", bundle: .module))
        case .left: return .symbol("arrow.left", String(localized: "Left Arrow", bundle: .module))
        case .up: return .symbol("arrow.up", String(localized: "Up Arrow", bundle: .module))
        case .right: return .symbol("arrow.right", String(localized: "Right Arrow", bundle: .module))
        case .down: return .symbol("arrow.down", String(localized: "Down Arrow", bundle: .module))
        default: return .text(String(describing: key))
        }
    }
}
