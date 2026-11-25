import UIKit
import DuoVNCKit

/// The zoom level ("2×") on a small glass capsule, shown for `ToolbarStyle.zoomBadgeDuration`
/// after each change.
final class ZoomBadgeView: UIVisualEffectView {
    private let label: UILabel = UILabel(frame: .zero)
    private var generation: Int = 0

    init() {
        let glass: UIGlassEffect = UIGlassEffect(style: .regular)
        // A dark tint keeps the light label readable over a white window.
        glass.tintColor = UIColor.black.withAlphaComponent(0.4)
        super.init(effect: glass)
        label.font = UIFont.monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .headline).pointSize, weight: .semibold)
        label.textAlignment = .center
        label.textColor = .white
        contentView.addSubview(label)
        isUserInteractionEnabled = false
        alpha = 0
        cornerConfiguration = .capsule()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `zoom` (relative to fit), centered on `top`'s x, with its top edge at `top.y`.
    func show(_ zoom: CGFloat, top: CGPoint) {
        label.text = ZoomSteps.label(zoom)
        let size: CGSize = label.sizeThatFits(CGSize(width: 200, height: 100))
        let width: CGFloat = size.width + 28, height: CGFloat = size.height + 14
        frame = CGRect(x: top.x - width / 2, y: top.y, width: width, height: height)
        label.frame = contentView.bounds
        alpha = 1
        generation += 1
        let current: Int = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ToolbarStyle.zoomBadgeDuration * 1_000_000_000))
            guard let self = self, self.generation == current else { return }
            UIView.animate(withDuration: 0.25) { self.alpha = 0 }
        }
    }
}
