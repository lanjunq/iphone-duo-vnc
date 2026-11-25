import UIKit
import DuoVNCKit
import DuoVNCSession

/// The stats overlay (spec/performance-overlay.md): a small translucent panel in the top-left corner
/// of the fitted remote screen that shows `SessionStats.Summary.lines`, refreshed twice a second while
/// it is in a window. It never takes touches, so they reach the trackpad below, and it does not take
/// part in the session layout. Only created while 设置 > 显示性能数据 is on.
final class StatsOverlayView: UIView {
    private static let refreshInterval: TimeInterval = 0.5
    private static let padding: CGFloat = 6
    private static let margin: CGFloat = 8

    private let label: UILabel = UILabel(frame: .zero)
    private let summary: () -> SessionStats.Summary?
    private var timer: Timer?
    /// Top-left corner in the superview, from the layout.
    private var corner: CGPoint = .zero
    /// Grows only, so the panel does not twitch when a number gains or loses a digit.
    private var size: CGSize = .zero

    init(summary: @escaping () -> SessionStats.Summary?) {
        self.summary = summary
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(white: 0, alpha: 0.6)
        layer.cornerRadius = 6
        label.font = UIFont.monospacedSystemFont(ofSize: 9, weight: .medium)
        label.textColor = UIColor(white: 1, alpha: 0.92)
        label.numberOfLines = 0
        addSubview(label)
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        refresh()
        let t: Timer = Timer(timeInterval: StatsOverlayView.refreshInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Follows the layout: the top-left corner of the picture as shown (`visiblePicture`), in the
    /// coordinates of the desktop view (which covers `layout.displayRect`).
    func place(in layout: SessionLayout) {
        let picture: CGRect = layout.visiblePicture
        let origin: CGPoint = picture.isEmpty ? layout.displayRect.origin : picture.origin
        corner = CGPoint(x: origin.x - layout.displayRect.minX + StatsOverlayView.margin,
                         y: origin.y - layout.displayRect.minY + StatsOverlayView.margin)
        applyFrame()
    }

    private func refresh() {
        guard let current = summary() else {
            isHidden = true
            return
        }
        isHidden = false
        label.text = current.lines.joined(separator: "\n")
        let fitted: CGSize = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        size = CGSize(width: max(size.width, ceil(fitted.width)), height: max(size.height, ceil(fitted.height)))
        applyFrame()
    }

    private func applyFrame() {
        let p: CGFloat = StatsOverlayView.padding
        frame = CGRect(x: corner.x, y: corner.y, width: size.width + 2 * p, height: size.height + 2 * p)
        label.frame = CGRect(x: p, y: p, width: size.width, height: size.height)
    }
}
