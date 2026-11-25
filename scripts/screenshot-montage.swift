// Draws overview.png for scripts/screenshot-matrix.sh: one row per posture × orientation, one column per
// screen, each shot at 1 pixel per point (so sizes compare directly) with a label underneath.
// usage: xcrun swift scripts/screenshot-montage.swift out/screenshots/<label>
import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

struct Shot {
    var file: String, posture: String, orientation: String, screen: String, points: String
}

let dir: URL = URL(fileURLWithPath: CommandLine.arguments[1])
let lines: [String] = try String(contentsOf: dir.appendingPathComponent("manifest.tsv"), encoding: .utf8)
    .split(separator: "\n").dropFirst().map(String.init)
let shots: [Shot] = lines.compactMap { (line: String) -> Shot? in
    let f: [String] = line.components(separatedBy: "\t")
    guard f.count >= 5 else { return nil }
    return Shot(file: f[0], posture: f[1], orientation: f[2], screen: f[3], points: f[4])
}
guard !shots.isEmpty else { print("no shots in manifest.tsv"); exit(1) }

let postureOrder: [String] = ["closed", "half_open", "open"]
func rank(_ p: String) -> Int { postureOrder.firstIndex(of: p) ?? postureOrder.count }

// Rows keep the manifest order of orientations and screens, postures in fold order.
var rowKeys: [String] = []
for s in shots.sorted(by: { rank($0.posture) < rank($1.posture) }) {
    let key: String = "\(s.posture)/\(s.orientation)"
    if !rowKeys.contains(key) { rowKeys.append(key) }
}

func load(_ file: String) -> CGImage? {
    guard let src: CGImageSource = CGImageSourceCreateWithURL(dir.appendingPathComponent(file) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

let pointScale: CGFloat = 3, gap: CGFloat = 24, labelH: CGFloat = 30
struct Cell { var shot: Shot; var image: CGImage; var size: CGSize }
let rows: [[Cell]] = rowKeys.map { (key: String) -> [Cell] in
    shots.filter { "\($0.posture)/\($0.orientation)" == key }.compactMap { (s: Shot) -> Cell? in
        guard let img: CGImage = load(s.file) else { return nil }
        return Cell(shot: s, image: img, size: CGSize(width: CGFloat(img.width) / pointScale, height: CGFloat(img.height) / pointScale))
    }
}
let rowHeights: [CGFloat] = rows.map { ($0.map { $0.size.height }.max() ?? 0) + labelH }
let width: CGFloat = rows.map { $0.reduce(gap) { $0 + $1.size.width + gap } }.max() ?? gap
let height: CGFloat = rowHeights.reduce(gap) { $0 + $1 + gap }

let ctx: CGContext = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(gray: 0.9, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

// CoreGraphics has a bottom-left origin; y below is measured from the top and flipped when drawing.
func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height) }

func label(_ s: String, at origin: CGPoint) {
    let font: CTFont = CTFontCreateWithName("Menlo" as CFString, 15, nil)
    let attr: NSAttributedString = NSAttributedString(string: s, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
    ])
    let line: CTLine = CTLineCreateWithAttributedString(attr)
    ctx.textPosition = CGPoint(x: origin.x, y: height - origin.y - 20)
    CTLineDraw(line, ctx)
}

var y: CGFloat = gap
for (i, row) in rows.enumerated() {
    var x: CGFloat = gap
    for cell in row {
        let frame: CGRect = CGRect(x: x, y: y, width: cell.size.width, height: cell.size.height)
        ctx.interpolationQuality = .high
        ctx.draw(cell.image, in: flip(frame))
        ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 1))
        ctx.stroke(flip(frame.insetBy(dx: -0.5, dy: -0.5)), width: 1)
        let s: Shot = cell.shot
        label("\(s.posture) / \(s.orientation) / \(s.screen) / \(s.points) pt", at: CGPoint(x: x, y: y + cell.size.height + 4))
        x += cell.size.width + gap
    }
    y += rowHeights[i] + gap
}

let out: URL = dir.appendingPathComponent("overview.png")
let dest: CGImageDestination = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
guard CGImageDestinationFinalize(dest) else { print("could not write \(out.path)"); exit(1) }
print(out.path)
