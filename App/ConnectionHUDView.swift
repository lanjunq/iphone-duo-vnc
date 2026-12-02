import UIKit
import DuoVNCSession

/// Connection status: spinner, one or two lines of text, and 重试 / 返回 when they apply. As a card
/// it sits over the last picture; inside `ConnectionCoverView` it is drawn without a background.
final class ConnectionHUDView: UIView {
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?

    private let spinner: UIActivityIndicatorView = UIActivityIndicatorView(style: .medium)
    private let label: UILabel = UILabel()
    private let detailLabel: UILabel = UILabel()
    private let retryButton: UIButton = UIButton(type: .system)
    private let closeButton: UIButton = UIButton(type: .system)
    private let buttonRow: UIStackView = UIStackView()
    private let stack: UIStackView = UIStackView()

    init(card: Bool) {
        super.init(frame: .zero)
        if card {
            backgroundColor = UIColor(white: 0.08, alpha: 0.86)
            layer.cornerRadius = 14
        }
        isUserInteractionEnabled = true

        spinner.color = UIColor(white: 1, alpha: 0.75)
        spinner.hidesWhenStopped = true
        label.textColor = UIColor(white: 1, alpha: 0.92)
        label.font = UIFont.preferredFont(forTextStyle: .subheadline)
        label.numberOfLines = 0
        label.textAlignment = .center
        detailLabel.textColor = UIColor(white: 1, alpha: 0.6)
        detailLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        detailLabel.numberOfLines = 0
        detailLabel.textAlignment = .center

        retryButton.setTitle(String(localized: "Retry"), for: .normal)
        retryButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .headline)
        retryButton.addTarget(self, action: #selector(retryTapped(_:)), for: .touchUpInside)
        closeButton.setTitle(String(localized: "Back"), for: .normal)
        closeButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .headline)
        closeButton.addTarget(self, action: #selector(closeTapped(_:)), for: .touchUpInside)

        buttonRow.axis = .horizontal
        buttonRow.spacing = 28
        buttonRow.addArrangedSubview(retryButton)
        buttonRow.addArrangedSubview(closeButton)

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(detailLabel)
        stack.setCustomSpacing(14, after: detailLabel)
        stack.addArrangedSubview(buttonRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the overlay's text, spinner and buttons (visibility is up to the owner).
    func show(_ overlay: SessionOverlay) {
        label.text = overlay.title
        detailLabel.text = overlay.detail
        detailLabel.isHidden = overlay.detail == nil
        if overlay.showsSpinner {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        retryButton.isHidden = !overlay.offersRetry
        closeButton.isHidden = !overlay.offersClose
        buttonRow.isHidden = !overlay.offersRetry && !overlay.offersClose
    }

    @objc private func retryTapped(_ sender: UIButton) {
        onRetry?()
    }

    @objc private func closeTapped(_ sender: UIButton) {
        onClose?()
    }
}

/// The loading screen before the first picture: an opaque dark sheet over the whole session screen
/// (toolbar included), with the host name and the status centred in `contentFrame`.
final class ConnectionCoverView: UIView {
    let status: ConnectionHUDView = ConnectionHUDView(card: false)
    private let hostLabel: UILabel = UILabel()
    private let content: UIView = UIView()
    private lazy var statusFader: OverlayFader = OverlayFader(view: status)
    /// Where the content goes (the desktop area, which avoids the fold and the cameras).
    var contentFrame: CGRect = .zero {
        didSet { setNeedsLayout() }
    }

    init(hostName: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.07, alpha: 1)
        hostLabel.text = hostName
        hostLabel.textColor = UIColor(white: 1, alpha: 0.5)
        hostLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        hostLabel.textAlignment = .center
        hostLabel.numberOfLines = 1
        hostLabel.lineBreakMode = .byTruncatingMiddle
        content.addSubview(hostLabel)
        status.isHidden = true
        status.alpha = 0
        content.addSubview(status)
        addSubview(content)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area: CGRect = contentFrame.isEmpty ? bounds : contentFrame
        content.frame = area
        let width: CGFloat = max(40, min(area.width - 32, 420))
        let fitted: CGSize = status.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                            withHorizontalFittingPriority: .required,
                                                            verticalFittingPriority: .fittingSizeLevel)
        let statusHeight: CGFloat = min(fitted.height, area.height)
        let hostHeight: CGFloat = hostLabel.font.lineHeight
        let top: CGFloat = max(0, (area.height - statusHeight) / 2)
        status.frame = CGRect(x: (area.width - width) / 2, y: top, width: width, height: statusHeight)
        // The host name sits just above the status, so it reads as "what" over "how far".
        hostLabel.frame = CGRect(x: 16, y: max(0, top - hostHeight - 4), width: max(0, area.width - 32), height: hostHeight)
    }

    /// Updates the status; it appears after `overlay.appearanceDelay` the first time it is shown.
    func show(_ overlay: SessionOverlay) {
        status.show(overlay)
        setNeedsLayout()
        statusFader.set(true, delay: overlay.appearanceDelay)
    }
}

/// A small, untouchable pill ("准备中") over the live picture.
final class PreparingHintView: UIView {
    private let spinner: UIActivityIndicatorView = UIActivityIndicatorView(style: .medium)
    private let label: UILabel = UILabel()
    /// Called when the hint is tapped while it offers a reload (`SessionOverlay.offersReload`).
    var onReload: (() -> Void)?
    private static let maxTextWidth: CGFloat = 260

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.08, alpha: 0.78)
        isUserInteractionEnabled = false
        spinner.color = UIColor(white: 1, alpha: 0.75)
        spinner.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        label.textColor = UIColor(white: 1, alpha: 0.85)
        label.font = UIFont.preferredFont(forTextStyle: .footnote)
        label.numberOfLines = 2
        addSubview(spinner)
        addSubview(label)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Whether the hint takes taps (it offers a reload); the session screen centres such a hint.
    private(set) var offersReload: Bool = false

    func show(_ overlay: SessionOverlay) {
        label.text = [overlay.title, overlay.detail].compactMap { $0 }.joined(separator: "\n")
        label.font = UIFont.preferredFont(forTextStyle: overlay.detail == nil ? .footnote : .subheadline)
        if overlay.showsSpinner { spinner.startAnimating() } else { spinner.stopAnimating() }
        offersReload = overlay.offersReload
        isUserInteractionEnabled = overlay.offersReload
        accessibilityTraits = overlay.offersReload ? .button : .staticText
        sizeToFit()
        setNeedsLayout()
    }

    @objc private func tapped() {
        if offersReload { onReload?() }
    }

    /// Room on the left for the spinner, even when it is not spinning, so the text does not jump.
    private var textSize: CGSize {
        label.sizeThatFits(CGSize(width: Self.maxTextWidth, height: 80))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text: CGSize = textSize
        return CGSize(width: 10 + 16 + 6 + text.width + 14, height: max(26, text.height + 10))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let text: CGSize = textSize
        layer.cornerRadius = min(bounds.height / 2, 13)
        spinner.center = CGPoint(x: 10 + 8, y: bounds.midY)
        label.frame = CGRect(x: 10 + 16 + 6, y: (bounds.height - text.height) / 2, width: text.width, height: text.height)
    }
}

/// Shows a view after it has been wanted for `delay` seconds (so a short-lived state never flashes)
/// and fades it out when it is no longer wanted. A view already on screen updates in place.
@MainActor
final class OverlayFader {
    private weak var view: UIView?
    private var wanted: Bool = false
    private var generation: Int = 0

    init(view: UIView) {
        self.view = view
    }

    func set(_ visible: Bool, delay: TimeInterval, fadeOut: TimeInterval = 0.25) {
        guard let view = view else { return }
        if visible == wanted {
            // Still waiting out a grace period, but now something must show at once (an error).
            if visible, delay <= 0, view.isHidden { reveal(generation) }
            return
        }
        wanted = visible
        generation += 1
        let current: Int = generation
        if visible {
            let onScreen: Bool = !view.isHidden && view.alpha > 0
            if onScreen || delay <= 0 {
                reveal(current)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.reveal(current)
                }
            }
        } else {
            UIView.animate(withDuration: fadeOut, delay: 0, options: [.beginFromCurrentState]) {
                view.alpha = 0
            } completion: { [weak self, weak view] (_: Bool) in
                guard let self = self, self.generation == current else { return }
                view?.isHidden = true
            }
        }
    }

    private func reveal(_ expected: Int) {
        guard let view = view, generation == expected, wanted else { return }
        view.isHidden = false
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            view.alpha = 1
        }
    }
}
