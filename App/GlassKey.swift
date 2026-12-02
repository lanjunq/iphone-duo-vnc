import UIKit
import DuoVNCKit

/// A key of the session controls: a system Liquid Glass button whose label, style and availability
/// come from `ToolbarState` (styles: `ToolbarStyle.buttonStyle`). Nothing is drawn by hand.
final class GlassKey: UIButton {
    let action: ControlAction
    /// A text-only key's title and colour, kept so `layoutSubviews` can fit it to the key's width.
    private var textTitle: (text: String, accent: UIColor?)?
    /// The text style the text-only title is drawn in now.
    private var textStyle: UIFont.TextStyle = .body

    init(_ action: ControlAction) {
        self.action = action
        super.init(frame: .zero)
        configuration = UIButton.Configuration.glass()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `state`'s label, style and availability for this key's action.
    func apply(_ state: ToolbarState) {
        let label: KeyLabel = state.label(for: action)
        let style: ToolbarStyle.ButtonStyle = ToolbarStyle.buttonStyle(state.appearance(for: action))
        var config: UIButton.Configuration
        switch style {
        case .glass, .glassAccentLabel:
            config = UIButton.Configuration.glass()
        case .prominent, .prominentDestructive:
            config = UIButton.Configuration.prominentGlass()
        }
        if style == .prominentDestructive { config.baseBackgroundColor = .systemRed }
        // Glass configurations keep their own label color, so the one-shot accent goes on the label itself.
        let accent: UIColor? = style == .glassAccentLabel ? .systemBlue : nil
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
        if let symbol = label.symbol {
            let image: UIImage? = UIImage(systemName: symbol)
            config.image = accent.flatMap { image?.withTintColor($0, renderingMode: .alwaysOriginal) } ?? image
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body, scale: .large)
        }
        textTitle = label.symbol == nil ? label.text.map { (text: $0, accent: accent) } : nil
        if let text = label.text {
            let textOnly: Bool = label.symbol == nil
            if textOnly { textStyle = Self.textStyle(for: text, width: bounds.width) }
            config.attributedTitle = Self.title(text, style: textOnly ? textStyle : .caption2, accent: accent)
            config.imagePlacement = .top
            config.imagePadding = 1
            config.titleLineBreakMode = textOnly ? Self.lineBreak(for: text, style: textStyle) : .byClipping
        }
        configuration = config
        isEnabled = state.isEnabled(action)
        accessibilityLabel = label.name
        if case .modifier(let m) = action {
            switch state.latch.state(of: m) {
            case .off: accessibilityValue = String(localized: "Off")
            case .oneShot: accessibilityValue = String(localized: "Next Key Only")
            case .locked: accessibilityValue = String(localized: "Locked")
            }
        }
    }
}

extension GlassKey {
    /// A text-only title that does not fit the key on one line in the body style (longer words, as in
    /// English) is drawn smaller instead of being clipped: two words ("Double-Click") wrap onto a second
    /// line in the footnote style; one word shrinks to the largest style it fits in on one line.
    override func layoutSubviews() {
        super.layoutSubviews()
        // What still does not fit on its line (a narrow side toolbar, a label under a symbol) shrinks.
        if let label = titleLabel, !label.adjustsFontSizeToFitWidth {
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.5
        }
        guard let title = textTitle, var config = configuration else { return }
        let style: UIFont.TextStyle = Self.textStyle(for: title.text, width: bounds.width)
        guard style != textStyle else { return }
        textStyle = style
        config.attributedTitle = Self.title(title.text, style: style, accent: title.accent)
        config.titleLineBreakMode = Self.lineBreak(for: title.text, style: style)
        configuration = config
    }

    private static func title(_ text: String, style: UIFont.TextStyle, accent: UIColor?) -> AttributedString {
        var attributes: AttributeContainer = AttributeContainer()
        attributes.font = UIFont.preferredFont(forTextStyle: style)
        if let accent { attributes.foregroundColor = accent }
        return AttributedString(text, attributes: attributes)
    }

    private static func textStyle(for text: String, width: CGFloat) -> UIFont.TextStyle {
        let room: CGFloat = width - 12
        guard room > 0 else { return .body }
        func fits(_ style: UIFont.TextStyle) -> Bool {
            (text as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: style)]).width <= room
        }
        if fits(.body) { return .body }
        if isMultiWord(text) { return .footnote }
        return fits(.footnote) ? .footnote : .caption2
    }

    private static func lineBreak(for text: String, style: UIFont.TextStyle) -> NSLineBreakMode {
        style != .body && isMultiWord(text) ? .byWordWrapping : .byClipping
    }

    private static func isMultiWord(_ text: String) -> Bool {
        text.contains(" ") || text.contains("-")
    }
}

/// A glass container: the keys inside merge into shared glass shapes where they are closer than
/// `ToolbarStyle.glassMergeDistance` (a group of keys reads as one piece), and stay apart otherwise.
final class GlassKeyContainer: UIVisualEffectView {
    private(set) var keys: [GlassKey] = []
    var onAction: ((ControlAction) -> Void)?

    init() {
        let effect: UIGlassContainerEffect = UIGlassContainerEffect()
        effect.spacing = ToolbarStyle.glassMergeDistance
        super.init(effect: effect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Replaces the keys (only when the actions change).
    func setActions(_ actions: [ControlAction]) {
        guard actions != keys.map(\.action) else { return }
        keys.forEach { $0.removeFromSuperview() }
        keys = actions.map { (action: ControlAction) -> GlassKey in
            let key: GlassKey = GlassKey(action)
            key.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)
            if let secondary = action.longPressAction {
                // A recognized long press cancels the key's touch, so the tap action does not follow.
                key.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(keyLongPressed(_:))))
                key.accessibilityCustomActions = [
                    UIAccessibilityCustomAction(name: ToolbarState().label(for: secondary).name) { [weak self] _ in
                        self?.onAction?(secondary)
                        return true
                    },
                ]
            }
            contentView.addSubview(key)
            return key
        }
    }

    func apply(_ state: ToolbarState) {
        keys.forEach { $0.apply(state) }
    }

    func key(for action: ControlAction) -> GlassKey? { keys.first { $0.action == action } }

    @objc private func keyTapped(_ sender: GlassKey) {
        onAction?(sender.action)
    }

    @objc private func keyLongPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let key = recognizer.view as? GlassKey, key.isEnabled,
              let secondary = key.action.longPressAction else { return }
        onAction?(secondary)
    }
}
