import UIKit
import DuoVNCKit

/// A key of the session controls: a system Liquid Glass button whose label, style and availability
/// come from `ToolbarState` (styles: `ToolbarStyle.buttonStyle`). Nothing is drawn by hand.
final class GlassKey: UIButton {
    let action: ControlAction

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
        if let text = label.text {
            var attributes: AttributeContainer = AttributeContainer()
            attributes.font = UIFont.preferredFont(forTextStyle: label.symbol == nil ? .body : .caption2)
            if let accent { attributes.foregroundColor = accent }
            config.attributedTitle = AttributedString(text, attributes: attributes)
            config.imagePlacement = .top
            config.imagePadding = 1
            config.titleLineBreakMode = .byClipping
        }
        configuration = config
        isEnabled = state.isEnabled(action)
        accessibilityLabel = label.name
        if case .modifier(let m) = action {
            switch state.latch.state(of: m) {
            case .off: accessibilityValue = "关"
            case .oneShot: accessibilityValue = "下一个键"
            case .locked: accessibilityValue = "锁定"
            }
        }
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
