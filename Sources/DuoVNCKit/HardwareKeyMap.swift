import Foundation

/// Hardware keyboard (USB HID usage page 7, as in `UIKeyboardHIDUsage`) → X11 keysyms.
/// The app forwards modifier presses as their own key events, so a character key maps to one keysym.
public enum HardwareKeyMap {
    /// Keysym for a non-character key or a modifier, by HID usage; nil for character keys (letters,
    /// digits, punctuation), which go through `characterKeysyms`, and for keys we do not forward
    /// (Caps Lock, media keys...). Right-hand modifiers map to the left-hand keysyms the app uses.
    public static func keysym(forHIDUsage usage: Int) -> UInt32? {
        switch usage {
        case 0x28, 0x58: return SpecialKey.returnKey.keysym   // Return, keypad Enter
        case 0x29: return SpecialKey.escape.keysym
        case 0x2A: return SpecialKey.backspace.keysym
        case 0x2B: return SpecialKey.tab.keysym
        case 0x2C: return SpecialKey.space.keysym
        case 0x3A...0x45:                                      // F1...F12
            return SpecialKey.f1.keysym + UInt32(usage - 0x3A)
        case 0x49: return 0xff63                               // Insert
        case 0x4A: return SpecialKey.home.keysym
        case 0x4B: return SpecialKey.pageUp.keysym
        case 0x4C: return SpecialKey.forwardDelete.keysym
        case 0x4D: return SpecialKey.end.keysym
        case 0x4E: return SpecialKey.pageDown.keysym
        case 0x4F: return SpecialKey.right.keysym
        case 0x50: return SpecialKey.left.keysym
        case 0x51: return SpecialKey.down.keysym
        case 0x52: return SpecialKey.up.keysym
        case 0xE0, 0xE4: return ModifierKey.control.keysym
        case 0xE1, 0xE5: return ModifierKey.shift.keysym
        case 0xE2, 0xE6: return ModifierKey.option.keysym
        case 0xE3, 0xE7: return ModifierKey.command.keysym
        default: return nil
        }
    }

    /// True for the eight modifier usages (0xE0...0xE7).
    public static func isModifier(usage: Int) -> Bool { (0xE0...0xE7).contains(usage) }

    /// Keysyms for a character key. With ⌘, ⌃ or ⌥ held, the unmodified character is used (⌘C must send
    /// "c", not what the layout would produce with Option); otherwise the produced characters (which
    /// already include Shift, e.g. "A"). Empty when nothing is typeable (e.g. a dead key).
    public static func characterKeysyms(characters: String, charactersIgnoringModifiers: String,
                                        commandControlOrOptionHeld: Bool) -> [UInt32] {
        let source = commandControlOrOptionHeld ? charactersIgnoringModifiers : characters
        guard let ch = source.first, source.count == 1 else {
            if !commandControlOrOptionHeld, characters.isEmpty, let c = charactersIgnoringModifiers.first,
               charactersIgnoringModifiers.count == 1 {
                return KeyMapper.keysyms(for: c)
            }
            return source.isEmpty ? [] : source.flatMap { KeyMapper.keysyms(for: $0) }
        }
        return KeyMapper.keysyms(for: ch)
    }

    // MARK: - Routing

    /// One hardware key press as UIKit reports it (`UIKey`).
    public struct Press: Equatable, Sendable {
        public var usage: Int
        public var characters: String
        public var charactersIgnoringModifiers: String
        public var command: Bool
        public var control: Bool
        public var option: Bool

        public init(usage: Int, characters: String = "", charactersIgnoringModifiers: String = "",
                    command: Bool = false, control: Bool = false, option: Bool = false) {
            self.usage = usage
            self.characters = characters
            self.charactersIgnoringModifiers = charactersIgnoringModifiers
            self.command = command
            self.control = control
            self.option = option
        }
    }

    /// HID usages of keys that never produce text (Esc, F1...F12, Insert, Home, Page Up, Forward
    /// Delete, End, Page Down, the arrows).
    static let nonTextUsages: Set<Int> = {
        var s: Set<Int> = [0x29, 0x49, 0x4A, 0x4B, 0x4C, 0x4D, 0x4E, 0x4F, 0x50, 0x51, 0x52]
        for u in 0x3A...0x45 { s.insert(u) }
        return s
    }()

    /// The two halves of the hardware keyboard while the soft keyboard is up, so no key is sent twice
    /// and none is lost. The soft-keyboard responder gets every press first: text arrives through
    /// `insertText` by itself, and this says which other keys it sends (keys that never produce text,
    /// except while an input method is composing, when arrows, Esc and the like pick candidates).
    /// Returns the keysym to send, or nil to leave the press to UIKit and the responder chain.
    public static func softKeyboardKeysym(for press: Press, composing: Bool) -> UInt32? {
        guard !composing, nonTextUsages.contains(press.usage) else { return nil }
        return keysym(forHIDUsage: press.usage)
    }

    /// What the session screen itself sends for a press that reached it: with the soft keyboard up,
    /// only the ⌘, ⌃ and ⇧ modifiers and character keys with ⌘ or ⌃ held (those never reach
    /// `insertText`; ⌥ is left to the text path, which already delivers the composed character).
    /// Otherwise every key: by `keysym(forHIDUsage:)`, else as a character (`characterKeysyms`).
    /// Empty = not sent; the press goes on to UIKit.
    public static func sessionKeysyms(for press: Press, softKeyboardUp: Bool) -> [UInt32] {
        if softKeyboardUp {
            switch press.usage {
            case 0xE0, 0xE4, 0xE1, 0xE5, 0xE3, 0xE7:
                break
            default:
                if isModifier(usage: press.usage) || !(press.command || press.control) { return [] }
            }
        }
        if let special = keysym(forHIDUsage: press.usage) { return [special] }
        return characterKeysyms(characters: press.characters, charactersIgnoringModifiers: press.charactersIgnoringModifiers,
                                commandControlOrOptionHeld: press.command || press.control || press.option)
    }
}
