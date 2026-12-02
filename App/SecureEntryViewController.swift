import UIKit

/// Sheet for typing a password or a one-time code into the Mac.
///
/// The text stays in a secure `UITextField` (password AutoFill works) until the user taps 发送; it is
/// then sent as key events through `onSend` and the field is cleared. It is never logged, never
/// stored, and never put on the remote or local clipboard. The field is also cleared whenever the
/// sheet goes away.
final class SecureEntryViewController: UIViewController, UITextFieldDelegate {
    /// Sends the text; `pressReturn` appends a Return key. Returns false if nothing was sent
    /// (not connected, or locked), in which case the sheet stays open and the text is kept.
    var onSend: ((String, Bool) -> Bool)?
    var onDismiss: (() -> Void)?

    private let modeControl: UISegmentedControl = UISegmentedControl(items: [String(localized: "Password"), String(localized: "Verification Code")])
    private let field: UITextField = UITextField()
    private let hintLabel: UILabel = UILabel()
    private let buttons: EntrySheetButtons = EntrySheetButtons(dismissTitle: String(localized: "Cancel"))

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.systemBackground

        let title: UILabel = UILabel()
        title.text = String(localized: "Type on the Mac")
        title.font = UIFont.preferredFont(forTextStyle: .headline)

        modeControl.selectedSegmentIndex = 0
        modeControl.addTarget(self, action: #selector(modeChanged(_:)), for: .valueChanged)

        field.borderStyle = .roundedRect
        field.font = UIFont.monospacedSystemFont(ofSize: 20, weight: .regular)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .go
        field.delegate = self
        applyMode()

        hintLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        hintLabel.textColor = UIColor.secondaryLabel
        hintLabel.numberOfLines = 0
        hintLabel.text = String(localized: "Click the text field on the Mac first. The text is sent only as key presses; it never goes through the clipboard and is never saved.")

        buttons.sendButton.addTarget(self, action: #selector(sendTapped(_:)), for: .touchUpInside)
        buttons.sendReturnButton.addTarget(self, action: #selector(sendReturnTapped(_:)), for: .touchUpInside)
        buttons.dismissButton.addTarget(self, action: #selector(cancelTapped(_:)), for: .touchUpInside)

        let stack: UIStackView = UIStackView(arrangedSubviews: [title, modeControl, field, hintLabel, buttons])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide: UILayoutGuide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 20),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
    }

    // Not cleared in viewWillDisappear: a swipe-down the user takes back would wipe the typed text.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        field.text = ""
        // Only a real dismissal hands focus back (not something presented over the sheet).
        if isBeingDismissed || presentingViewController == nil {
            onDismiss?()
            onDismiss = nil
        }
    }

    private func applyMode() {
        let otp: Bool = modeControl.selectedSegmentIndex == 1
        field.text = ""
        field.isSecureTextEntry = !otp
        field.textContentType = otp ? UITextContentType.oneTimeCode : UITextContentType.password
        field.keyboardType = otp ? UIKeyboardType.asciiCapableNumberPad : UIKeyboardType.asciiCapable
        field.placeholder = otp ? String(localized: "Verification Code") : String(localized: "Password")
        if field.isFirstResponder {
            field.reloadInputViews()
        }
    }

    @objc private func modeChanged(_ sender: UISegmentedControl) {
        applyMode()
    }

    @objc private func sendTapped(_ sender: UIButton) {
        send(pressReturn: false)
    }

    @objc private func sendReturnTapped(_ sender: UIButton) {
        send(pressReturn: true)
    }

    @objc private func cancelTapped(_ sender: UIButton) {
        field.text = ""
        dismiss(animated: true, completion: nil)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        send(pressReturn: true)
        return false
    }

    private func send(pressReturn: Bool) {
        let text: String = field.text ?? ""
        guard !text.isEmpty || pressReturn else { return }
        let sent: Bool = onSend?(text, pressReturn) ?? false
        if sent {
            field.text = ""
            dismiss(animated: true, completion: nil)
        } else {
            hintLabel.text = EntrySheetButtons.notSentHint
            hintLabel.textColor = UIColor.systemOrange
        }
    }
}
