import UIKit

/// Sheet for a draft typed, pasted or dictated on the phone (the system keyboard's dictation key),
/// then typed into the Mac.
///
/// A plain `UITextView` with the system keyboard, so the text can be read and edited before it goes.
/// 发送 hands it to `onSend`, which types it as key presses (line breaks as Return); on success the
/// draft is cleared and the sheet closes. When nothing was sent (not connected, locked) the sheet
/// stays open with the text. The draft is handed back through `onDismiss` whenever the sheet goes away,
/// so the session screen can offer it again; it is never written to disk or logged.
final class DictationViewController: UIViewController {
    /// Sends the text; `pressReturn` appends a Return key. Returns false if nothing was sent.
    var onSend: ((String, Bool) -> Bool)?
    /// The draft left in the panel (empty after a send).
    var onDismiss: ((String) -> Void)?

    private let textView: UITextView = UITextView()
    private let placeholder: UILabel = UILabel()
    private let hintLabel: UILabel = UILabel()
    private let sendButton: UIButton = UIButton(configuration: UIButton.Configuration.prominentGlass())
    private let sendReturnButton: UIButton = UIButton(configuration: UIButton.Configuration.glass())
    private let cancelButton: UIButton = UIButton(configuration: UIButton.Configuration.glass())
    private static let hint: String = "先在 Mac 上点中输入框。可以用键盘上的麦克风口述，也可以打字或粘贴；换行会发成回车。"

    init(draft: String) {
        super.init(nibName: nil, bundle: nil)
        textView.text = draft
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.systemBackground

        let title: UILabel = UILabel()
        title.text = "口述到 Mac"
        title.font = UIFont.preferredFont(forTextStyle: .headline)

        textView.font = UIFont.preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = UIColor.secondarySystemBackground
        textView.layer.cornerRadius = 12
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        // What the panel shows is what the Mac gets: no silent rewriting of quotes and dashes, which
        // matter in commands. Spelling stays visible and autocorrect works as in any note.
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.delegate = self

        placeholder.text = "要发到 Mac 的文字"
        placeholder.font = textView.font
        placeholder.textColor = UIColor.placeholderText
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        textView.addSubview(placeholder)

        hintLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        hintLabel.textColor = UIColor.secondaryLabel
        hintLabel.numberOfLines = 0
        hintLabel.text = DictationViewController.hint

        sendButton.configuration?.title = "发送"
        sendButton.addTarget(self, action: #selector(sendTapped(_:)), for: .touchUpInside)
        sendReturnButton.configuration?.title = "发送并回车"
        sendReturnButton.addTarget(self, action: #selector(sendReturnTapped(_:)), for: .touchUpInside)
        cancelButton.configuration?.title = "收起"
        cancelButton.addTarget(self, action: #selector(closeTapped(_:)), for: .touchUpInside)

        // The buttons keep their one-line width; the spacer between 收起 and the send pair gives way.
        for button in [cancelButton, sendReturnButton, sendButton] {
            button.configuration?.titleLineBreakMode = .byClipping
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        let spacer: UIView = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons: UIStackView = UIStackView(arrangedSubviews: [cancelButton, spacer, sendReturnButton, sendButton])
        buttons.axis = .horizontal
        buttons.spacing = 10

        let stack: UIStackView = UIStackView(arrangedSubviews: [title, textView, hintLabel, buttons])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide: UILayoutGuide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 20),
            // Above the keyboard when it is up, otherwise above the safe area's bottom.
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 88),
            placeholder.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 11),
            placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: 10),
        ])
        // The text view takes the room left over.
        let fill: NSLayoutConstraint = stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12)
        fill.priority = .defaultLow
        fill.isActive = true
        updateControls()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        textView.becomeFirstResponder()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Only a real dismissal hands the draft and focus back (not something presented over the sheet).
        if isBeingDismissed || presentingViewController == nil {
            onDismiss?(textView.text ?? "")
            onDismiss = nil
        }
    }

    @objc private func sendTapped(_ sender: UIButton) {
        send(pressReturn: false)
    }

    @objc private func sendReturnTapped(_ sender: UIButton) {
        send(pressReturn: true)
    }

    @objc private func closeTapped(_ sender: UIButton) {
        dismiss(animated: true, completion: nil)
    }

    private func send(pressReturn: Bool) {
        let text: String = textView.text ?? ""
        guard !text.isEmpty || pressReturn else { return }
        if onSend?(text, pressReturn) ?? false {
            textView.text = ""
            dismiss(animated: true, completion: nil)
        } else {
            hintLabel.text = "没有发送：还没连上 Mac，或输入已锁定。文字还在，连上后再点发送。"
            hintLabel.textColor = UIColor.systemOrange
        }
    }

    /// The placeholder shows on an empty draft; 发送 needs text (发送并回车 can send a bare Return).
    private func updateControls() {
        let empty: Bool = textView.text.isEmpty
        placeholder.isHidden = !empty
        sendButton.isEnabled = !empty
    }
}

extension DictationViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        updateControls()
        if hintLabel.textColor != UIColor.secondaryLabel {
            hintLabel.text = DictationViewController.hint
            hintLabel.textColor = UIColor.secondaryLabel
        }
    }
}
