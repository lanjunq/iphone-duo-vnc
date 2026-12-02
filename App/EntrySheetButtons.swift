import UIKit

/// The button row shared by the two text sheets (密码 / 验证码 and 口述), so the same place does the
/// same thing in both: the dismiss button on the left, then 发送并回车, then the primary 发送 on the
/// right (spec/keyboard-and-toolbar.md). Glass buttons, the primary one prominent.
final class EntrySheetButtons: UIStackView {
    /// What both sheets show when nothing was sent (not connected, or input locked).
    static let notSentHint: String = String(localized: "Not sent: not connected to the Mac yet, or input is locked. The text is still here; tap “Send” once connected.")

    let dismissButton: UIButton = UIButton(configuration: UIButton.Configuration.glass())
    let sendReturnButton: UIButton = UIButton(configuration: UIButton.Configuration.glass())
    let sendButton: UIButton = UIButton(configuration: UIButton.Configuration.prominentGlass())

    /// `dismissTitle` is 取消 or 收起: the sheets differ in whether the text is kept.
    init(dismissTitle: String) {
        super.init(frame: .zero)
        dismissButton.configuration?.title = dismissTitle
        sendReturnButton.configuration?.title = String(localized: "Send + Return")
        sendButton.configuration?.title = String(localized: "Send")
        // The buttons keep their one-line width; the spacer between the dismiss button and the send
        // pair gives way.
        for button in [dismissButton, sendReturnButton, sendButton] {
            button.configuration?.titleLineBreakMode = .byClipping
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        let spacer: UIView = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for view in [dismissButton, spacer, sendReturnButton, sendButton] { addArrangedSubview(view) }
        axis = .horizontal
        spacing = 10
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
