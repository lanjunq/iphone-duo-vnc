import UIKit
import DuoVNCKit

/// Invisible responder that brings up the software keyboard and turns what it types into key events.
/// `hasText` is always true so Backspace keeps working on an "empty" field. Autocorrection, smart
/// quotes etc. are off so the Mac receives exactly the keys pressed.
///
/// It adopts `UITextInput` (not just `UIKeyInput`) so that input methods that compose text work:
/// Chinese pinyin, handwriting, Japanese kana and the like set *marked text* while the user is still
/// choosing, and a view without `UITextInput` silently drops it, so nothing reaches the Mac. The only
/// document this view holds is that marked text. Nothing is sent while it exists; when the input
/// method commits (`insertText`, `unmarkText`) the final text goes out through `onText`, and the
/// document is empty again. Text that was sent is never kept, so the document never contains it.
///
/// With a hardware keyboard while this view is first responder, text still arrives via `insertText`;
/// keys that never produce text (arrows, Esc, F-keys, Home/End...) are caught in `pressesBegan`,
/// except while text is being composed, when they belong to the input method.
/// Shortcuts like ⌘C are only forwarded when the session view controller is first responder
/// (keyboard toggle off).
final class KeyInputView: UIView, UITextInput {
    var onText: ((String) -> Void)?
    var onBackspace: (() -> Void)?
    /// A non-text hardware key (HID usage) went down and sends this keysym.
    var onHardwareKeyDown: ((Int, UInt32) -> Void)?
    /// A hardware key went up; true when its press went to the Mac (the session remembers which keys
    /// are held, see `SessionController.hardwareKeyDown`) and its release was sent.
    var onHardwareKeyUp: ((Int) -> Bool)?

    // UITextInputTraits
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .default

    // UITextInput
    weak var inputDelegate: UITextInputDelegate?
    lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextStyle: [NSAttributedString.Key: Any]?

    /// Text the input method is composing (UTF-16 offsets, as UIKit counts them). Empty = none.
    private var marked: NSString = ""
    /// Selection inside `marked`, as the input method set it.
    private var markedSelection: NSRange = NSRange(location: 0, length: 0)

    /// No system editing gestures while this view is first responder (the soft keyboard is up): three
    /// fingers are the trackpad's multi-finger swipes, and the only text here is unfinished
    /// composition. The session view controller says the same for when it is first responder; this
    /// one does not rely on UIKit walking the responder chain up to it.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeFirstResponder: Bool { true }

    /// Leaving the keyboard drops an unfinished composition instead of committing it: half-typed
    /// pinyin is not text the user chose.
    override func resignFirstResponder() -> Bool {
        if marked.length > 0 { setDocument("", selection: NSRange(location: 0, length: 0)) }
        return super.resignFirstResponder()
    }

    /// Shown above the soft keyboard (the session's key strip).
    var accessoryView: UIView?
    override var inputAccessoryView: UIView? { accessoryView }

    // MARK: - UIKeyInput

    var hasText: Bool { true }

    /// Committed text: typed directly, or a candidate replacing the marked text.
    func insertText(_ text: String) {
        if marked.length > 0 { setDocument("", selection: NSRange(location: 0, length: 0)) }
        if !text.isEmpty { onText?(text) }
    }

    /// Edits the composition while there is one; otherwise deletes on the Mac.
    func deleteBackward() {
        guard marked.length > 0 else {
            onBackspace?()
            return
        }
        var range: NSRange = markedSelection
        if range.length == 0 {
            guard range.location > 0 else { return }
            range = marked.rangeOfComposedCharacterSequence(at: range.location - 1)
        }
        let text: String = marked.replacingCharacters(in: range, with: "")
        setDocument(text, selection: NSRange(location: range.location, length: 0))
    }

    // MARK: - Marked text

    var markedTextRange: UITextRange? {
        marked.length > 0 ? KeyInputRange(0, marked.length) : nil
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        let text: NSString = (markedText ?? "") as NSString
        let location: Int = min(max(selectedRange.location, 0), text.length)
        let length: Int = min(max(selectedRange.length, 0), text.length - location)
        setDocument(text as String, selection: NSRange(location: location, length: length))
    }

    /// The input method accepts the marked text as it is.
    func unmarkText() {
        let text: String = marked as String
        guard !text.isEmpty else { return }
        setDocument("", selection: NSRange(location: 0, length: 0))
        onText?(text)
    }

    private func setDocument(_ text: String, selection: NSRange) {
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        marked = text as NSString
        markedSelection = selection
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
    }

    // MARK: - Document (only the marked text)

    func text(in range: UITextRange) -> String? {
        guard let r = clamped(range) else { return nil }
        return marked.substring(with: r)
    }

    /// Replacing part of a composition commits the result; replacing nothing is plain typing.
    func replace(_ range: UITextRange, withText text: String) {
        guard let r = clamped(range), marked.length > 0 else {
            insertText(text)
            return
        }
        let result: String = marked.replacingCharacters(in: r, with: text)
        setDocument("", selection: NSRange(location: 0, length: 0))
        if !result.isEmpty { onText?(result) }
    }

    var selectedTextRange: UITextRange? {
        get { KeyInputRange(markedSelection.location, markedSelection.location + markedSelection.length) }
        set {
            guard let range = newValue, let r = clamped(range) else { return }
            markedSelection = r
        }
    }

    var beginningOfDocument: UITextPosition { KeyInputPosition(0) }
    var endOfDocument: UITextPosition { KeyInputPosition(marked.length) }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let a = fromPosition as? KeyInputPosition, let b = toPosition as? KeyInputPosition else { return nil }
        return KeyInputRange(min(a.offset, b.offset), max(a.offset, b.offset))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let p = position as? KeyInputPosition else { return nil }
        let target: Int = p.offset + offset
        return (0...marked.length).contains(target) ? KeyInputPosition(target) : nil
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left, .up: return self.position(from: position, offset: -offset)
        case .right, .down: return self.position(from: position, offset: offset)
        @unknown default: return nil
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let a: Int = (position as? KeyInputPosition)?.offset ?? 0
        let b: Int = (other as? KeyInputPosition)?.offset ?? 0
        return a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        ((toPosition as? KeyInputPosition)?.offset ?? 0) - ((from as? KeyInputPosition)?.offset ?? 0)
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        switch direction {
        case .left, .up: return range.start
        case .right, .down: return range.end
        @unknown default: return nil
        }
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let p = position as? KeyInputPosition else { return nil }
        switch direction {
        case .left, .up: return KeyInputRange(0, p.offset)
        case .right, .down: return KeyInputRange(p.offset, marked.length)
        @unknown default: return nil
        }
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .leftToRight
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    // MARK: - Geometry. Nothing is drawn here; the composition shows in the keyboard's candidate bar.

    func firstRect(for range: UITextRange) -> CGRect { bounds }
    func caretRect(for position: UITextPosition) -> CGRect { bounds }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }

    private func clamped(_ range: UITextRange) -> NSRange? {
        guard let r = range as? KeyInputRange else { return nil }
        let start: Int = min(max(r.from.offset, 0), marked.length)
        let end: Int = min(max(r.to.offset, start), marked.length)
        return NSRange(location: start, length: end - start)
    }

    // MARK: - Hardware keys

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled: Set<UIPress> = handle(presses, down: true)
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled: Set<UIPress> = handle(presses, down: false)
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled: Set<UIPress> = handle(presses, down: false)
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
    }

    private func handle(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key else {
                unhandled.insert(press)
                continue
            }
            let usage: Int = key.keyCode.rawValue
            if down {
                // Which keys this view sends, and which it leaves to the input method or to the
                // session screen: `HardwareKeyMap.softKeyboardKeysym`.
                if let keysym = HardwareKeyMap.softKeyboardKeysym(for: HardwareKeyMap.Press(usage: usage),
                                                                  composing: marked.length > 0) {
                    onHardwareKeyDown?(usage, keysym)
                } else {
                    unhandled.insert(press)
                }
            } else if onHardwareKeyUp?(usage) == true {
                // Its press went to the Mac; the session sent the release.
            } else {
                unhandled.insert(press)
            }
        }
        return unhandled
    }
}

/// A UTF-16 offset into `KeyInputView`'s marked text.
private final class KeyInputPosition: UITextPosition {
    let offset: Int
    init(_ offset: Int) { self.offset = offset }
}

private final class KeyInputRange: UITextRange {
    let from: KeyInputPosition
    let to: KeyInputPosition
    init(_ from: Int, _ to: Int) {
        self.from = KeyInputPosition(from)
        self.to = KeyInputPosition(to)
    }
    override var start: UITextPosition { from }
    override var end: UITextPosition { to }
    override var isEmpty: Bool { from.offset >= to.offset }
}
