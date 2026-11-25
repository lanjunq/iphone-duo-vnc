import UIKit
import RFBCore
import DuoVNCKit
import DuoVNCSession

/// The stats overlay (spec/performance-overlay.md): a small translucent panel in the top-left corner
/// of the fitted remote screen with one `SessionStats.Summary.Row` per line (label column, number
/// column, unit column, and a curve of the last minute for the rows that have one). Refreshed twice
/// a second while it is in a window; everything is drawn in one `draw(_:)`. It never takes touches,
/// so they reach the trackpad below, and it does not take part in the session layout. Only created
/// while 设置 > 显示性能数据 is on.
final class StatsOverlayView: UIView {
    private static let refreshInterval: TimeInterval = 0.5
    private static let margin: CGFloat = 8
    private static let padX: CGFloat = 6
    private static let padY: CGFloat = 4
    private static let rowHeight: CGFloat = 12
    private static let labelGap: CGFloat = 6
    private static let unitGap: CGFloat = 3
    private static let curveGap: CGFloat = 6
    private static let curveWidth: CGFloat = 40
    private static let curveHeight: CGFloat = 8

    private static let labelAttributes: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 9, weight: .regular),
        .foregroundColor: UIColor(white: 1, alpha: 0.65),
    ]
    private static let valueAttributes: [NSAttributedString.Key: Any] = [
        .font: UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
        .foregroundColor: UIColor(white: 1, alpha: 0.95),
    ]
    private static let unitAttributes: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 9, weight: .regular),
        .foregroundColor: UIColor(white: 1, alpha: 0.65),
    ]
    private static let curveColor: UIColor = UIColor.systemTeal.withAlphaComponent(0.85)

    /// Column widths; they only grow, so the panel does not twitch when a number gains a digit.
    private struct Columns {
        var label: CGFloat = 0
        var value: CGFloat = 0
        var unit: CGFloat = 0
        var text: CGFloat = 0
    }

    private let summary: () -> SessionStats.Summary?
    private var rows: [SessionStats.Summary.Row] = []
    private var history: StatsHistory = StatsHistory()
    private var columns: Columns = Columns()
    private var timer: Timer?
    /// Top-left corner in the superview, from the layout.
    private var corner: CGPoint = .zero

    init(summary: @escaping () -> SessionStats.Summary?) {
        self.summary = summary
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = false
        contentMode = .redraw
        backgroundColor = UIColor(white: 0, alpha: 0.6)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        accessibilityElementsHidden = true
        // Room for the widest number before the first one arrives.
        columns.value = ceil(("888" as NSString).size(withAttributes: Self.valueAttributes).width)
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
        history.sample(current, at: PerfClock.now())
        rows = current.rows
        for row in rows {
            columns.label = max(columns.label, Self.width(row.label, Self.labelAttributes))
            switch row.value {
            case .number(let value, let unit, _):
                columns.value = max(columns.value, Self.width(value, Self.valueAttributes))
                columns.unit = max(columns.unit, Self.width(unit, Self.unitAttributes))
            case .text(let text):
                columns.text = max(columns.text, Self.width(text, Self.valueAttributes))
            }
        }
        applyFrame()
        setNeedsDisplay()
    }

    private static func width(_ string: String, _ attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        ceil((string as NSString).size(withAttributes: attributes).width)
    }

    /// Where the number column starts, and the width from there to the right edge of the content.
    private var valueX: CGFloat { Self.padX + columns.label + Self.labelGap }
    private var rightWidth: CGFloat {
        max(columns.text, columns.value + Self.unitGap + columns.unit + Self.curveGap + Self.curveWidth)
    }

    private func applyFrame() {
        let width: CGFloat = valueX + rightWidth + Self.padX
        let height: CGFloat = 2 * Self.padY + CGFloat(max(rows.count, 1)) * Self.rowHeight
        let size: CGSize = CGSize(width: width, height: height)
        let changed: Bool = bounds.size != size
        frame = CGRect(origin: corner, size: size)
        if changed { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let lineHeight: CGFloat = UIFont.systemFont(ofSize: 9).lineHeight
        for (i, row) in rows.enumerated() {
            let top: CGFloat = Self.padY + CGFloat(i) * Self.rowHeight
            let textY: CGFloat = top + (Self.rowHeight - lineHeight) / 2
            (row.label as NSString).draw(at: CGPoint(x: Self.padX, y: textY), withAttributes: Self.labelAttributes)
            switch row.value {
            case .text(let text):
                (text as NSString).draw(at: CGPoint(x: valueX, y: textY), withAttributes: Self.valueAttributes)
            case .number(let value, let unit, let trend):
                let valueWidth: CGFloat = Self.width(value, Self.valueAttributes)
                let valueRight: CGFloat = valueX + columns.value
                (value as NSString).draw(at: CGPoint(x: valueRight - valueWidth, y: textY), withAttributes: Self.valueAttributes)
                (unit as NSString).draw(at: CGPoint(x: valueRight + Self.unitGap, y: textY), withAttributes: Self.unitAttributes)
                guard let trend else { continue }
                let box: CGRect = CGRect(x: valueRight + Self.unitGap + columns.unit + Self.curveGap,
                                         y: top + (Self.rowHeight - Self.curveHeight) / 2,
                                         width: Self.curveWidth, height: Self.curveHeight)
                drawCurve(trend, in: box, context: context)
            }
        }
    }

    /// The metric's last minute in `box`: newest sample at the right edge, a gap where a second has
    /// no sample, scaled to `StatsHistory.ceiling`, over a faint baseline.
    private func drawCurve(_ metric: StatsHistory.Metric, in box: CGRect, context: CGContext) {
        context.setFillColor(UIColor(white: 1, alpha: 0.15).cgColor)
        context.fill(CGRect(x: box.minX, y: box.maxY - 0.5, width: box.width, height: 0.5))
        let values: [Double?] = history.values(metric)
        guard !values.isEmpty else { return }
        let ceiling: Double = history.ceiling(metric)
        let step: CGFloat = box.width / CGFloat(StatsHistory.capacity - 1)
        let firstX: CGFloat = box.maxX - CGFloat(values.count - 1) * step
        let path: UIBezierPath = UIBezierPath()
        var dots: [CGPoint] = []
        var runLength: Int = 0
        for (i, value) in values.enumerated() {
            guard let value else {
                if runLength == 1, let last = path.currentPointIfAny { dots.append(last) }
                runLength = 0
                continue
            }
            let fraction: CGFloat = CGFloat(min(max(value / ceiling, 0), 1))
            let point: CGPoint = CGPoint(x: firstX + CGFloat(i) * step, y: box.maxY - fraction * box.height)
            if runLength == 0 { path.move(to: point) } else { path.addLine(to: point) }
            runLength += 1
        }
        if runLength == 1, let last = path.currentPointIfAny { dots.append(last) }
        Self.curveColor.setStroke()
        Self.curveColor.setFill()
        path.lineWidth = 1
        path.lineJoinStyle = .round
        path.stroke()
        // A lone sample between gaps (an input answer) is a dot.
        for dot in dots { context.fillEllipse(in: CGRect(x: dot.x - 1.25, y: dot.y - 1.25, width: 2.5, height: 2.5)) }
    }
}

private extension UIBezierPath {
    var currentPointIfAny: CGPoint? { isEmpty ? nil : currentPoint }
}
