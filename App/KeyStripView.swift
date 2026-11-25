import UIKit
import DuoVNCKit

/// The key strip above the soft keyboard (`KeyStripContent`): the typing keys in a row that scrolls
/// sideways, and the pinned keys (锁定, 断开, 收起键盘) at its end, all system glass keys.
final class KeyStripView: UIView {
    var onAction: ((ControlAction) -> Void)? {
        didSet {
            scrolling.onAction = onAction
            pinned.onAction = onAction
        }
    }

    private let scrollView: UIScrollView = UIScrollView(frame: .zero)
    private let scrolling: GlassKeyContainer = GlassKeyContainer()
    private let pinned: GlassKeyContainer = GlassKeyContainer()

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: frame.width, height: ToolbarStyle.stripHeight))
        autoresizingMask = .flexibleWidth
        backgroundColor = .clear
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.clipsToBounds = false
        scrolling.setActions(KeyStripContent.scrolling)
        pinned.setActions(KeyStripContent.pinned)
        scrollView.addSubview(scrolling)
        addSubview(scrollView)
        addSubview(pinned)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: ToolbarStyle.stripHeight)
    }

    func apply(_ state: ToolbarState) {
        scrolling.apply(state)
        pinned.apply(state)
    }

    func key(for action: ControlAction) -> GlassKey? { scrolling.key(for: action) ?? pinned.key(for: action) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width: CGFloat = ToolbarStyle.stripKeyWidth
        let gap: CGFloat = ToolbarStyle.keySpacing
        let height: CGFloat = ToolbarStyle.minKeySide
        let margin: CGFloat = ToolbarStyle.edgeInset * 2
        let y: CGFloat = (bounds.height - height) / 2
        func lay(_ container: GlassKeyContainer) -> CGFloat {
            var x: CGFloat = 0
            for key in container.keys {
                key.frame = CGRect(x: x, y: 0, width: width, height: height)
                x += width + gap
            }
            return max(0, x - gap)
        }
        let pinnedWidth: CGFloat = lay(pinned)
        pinned.frame = CGRect(x: bounds.width - margin - pinnedWidth, y: y, width: pinnedWidth, height: height)
        let rowWidth: CGFloat = lay(scrolling)
        scrolling.frame = CGRect(x: 0, y: 0, width: rowWidth, height: height)
        scrollView.frame = CGRect(x: margin, y: y, width: max(0, pinned.frame.minX - ToolbarStyle.groupSpacing - margin), height: height)
        scrollView.contentSize = CGSize(width: rowWidth, height: height)
    }
}
