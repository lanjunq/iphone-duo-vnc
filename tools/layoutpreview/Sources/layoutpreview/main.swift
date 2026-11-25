import Foundation
import CoreGraphics
import CoreText
import ImageIO
import DuoVNCKit

// usage: layoutpreview out.png
// Draws the session screen for several iPhone Duo configurations using the app's real layout code.

struct Config {
    var title: String
    var size: CGSize
    var safe: LayoutInsets = .zero
    var occlusions: [CGRect] = []
    var divisions: [CGRect] = []
}

// Sizes, safe areas and reserved regions in points as measured in the Xcode 27.2 iPhone Duo simulator
// (scale 3, session screen: status bar hidden). The fold divisions are read off simulator screenshots
// at a 100° hinge angle.
let outerCamera = CGRect(x: 399, y: 29, width: 37, height: 37)
let configs: [Config] = [
    Config(title: "外屏竖放 466×678", size: CGSize(width: 466, height: 678),
           safe: LayoutInsets(top: 0, left: 0, bottom: 34, right: 84),
           occlusions: [outerCamera, CGRect(x: 382, y: 0, width: 84, height: 82)]),
    Config(title: "外屏横放 678×466", size: CGSize(width: 678, height: 466),
           safe: LayoutInsets(top: 0, left: 84, bottom: 34, right: 0),
           occlusions: [CGRect(x: 29, y: 29, width: 37, height: 37), CGRect(x: 0, y: 0, width: 84, height: 82)]),
    Config(title: "半折竖放（笔记本）669×951", size: CGSize(width: 669, height: 951),
           safe: LayoutInsets(bottom: 34), divisions: [CGRect(x: 0, y: 456, width: 669, height: 39)]),
    Config(title: "半折横放（书本）951×669", size: CGSize(width: 951, height: 669),
           safe: LayoutInsets(bottom: 34), divisions: [CGRect(x: 456, y: 0, width: 39, height: 669)]),
    Config(title: "内屏竖放 669×951", size: CGSize(width: 669, height: 951), safe: LayoutInsets(bottom: 34)),
    Config(title: "内屏横放 951×669", size: CGSize(width: 951, height: 669), safe: LayoutInsets(bottom: 34)),
]

let scale: CGFloat = 1.2
let gap: CGFloat = 40, labelH: CGFloat = 34
let totalW = configs.reduce(gap) { $0 + $1.size.width + gap }
let maxH = configs.map { $0.size.height }.max()! + labelH + gap * 2
let W = Int(totalW * scale), H = Int(maxH * scale)
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Flip to a top-left origin in points.
ctx.translateBy(x: 0, y: CGFloat(H))
ctx.scaleBy(x: scale, y: -scale)
ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: maxH))

func text(_ s: String, in r: CGRect, size: CGFloat, color: CGColor, bold: Bool = false) {
    let font = CTFontCreateWithName((bold ? "PingFangSC-Semibold" : "PingFangSC-Regular") as CFString, size, nil)
    let attr = NSAttributedString(string: s, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
    let line = CTLineCreateWithAttributedString(attr)
    let b = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
    ctx.saveGState()
    ctx.translateBy(x: r.midX - b.width / 2, y: r.midY + b.height / 2 - 2)
    ctx.scaleBy(x: 1, y: -1)
    ctx.textPosition = .zero
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func rounded(_ r: CGRect, _ radius: CGFloat, fill: CGColor) {
    ctx.setFillColor(fill)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil))
    ctx.fillPath()
}

var x = gap
for c in configs {
    let origin = CGPoint(x: x, y: gap + labelH)
    text(c.title, in: CGRect(x: x, y: gap - 6, width: c.size.width, height: labelH), size: 17,
         color: CGColor(gray: 0.1, alpha: 1), bold: true)
    let bounds = CGRect(origin: .zero, size: c.size)
    let input = LayoutEngine.Input(bounds: bounds, safeAreaInsets: c.safe, obstructedRects: c.occlusions,
                                   remoteAspectRatio: 16.0 / 9.0)
    let session = SessionLayout.make(input, divisions: c.divisions, items: ToolbarCommand.layoutItems)
    let out = session.screen
    let placement = session.buttons
    ctx.saveGState()
    ctx.translateBy(x: origin.x, y: origin.y)
    rounded(bounds, 22, fill: CGColor(gray: 0.0, alpha: 1))
    ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 22, cornerHeight: 22, transform: nil))
    ctx.clip()
    // Touchpad pieces outside the desktop.
    for r in session.touchpadRects {
        rounded(r, 14, fill: CGColor(gray: 0.13, alpha: 1))
        text("触控板 \(Int(r.width))×\(Int(r.height))", in: r, size: 12, color: CGColor(gray: 0.6, alpha: 1))
    }
    // Desktop area and the fitted remote screen inside it.
    ctx.setFillColor(CGColor(gray: 0.0, alpha: 1)); ctx.fill(out.desktopFrame)
    let fit = out.fittedContentSize
    let screen = CGRect(x: out.desktopFrame.midX - fit.width / 2, y: out.desktopFrame.midY - fit.height / 2,
                        width: fit.width, height: fit.height)
    ctx.setFillColor(CGColor(red: 0.20, green: 0.42, blue: 0.70, alpha: 1)); ctx.fill(screen)
    text("Mac 桌面 16:9", in: screen, size: 18, color: CGColor(gray: 1, alpha: 0.95))
    text("\(Int(fit.width))×\(Int(fit.height)) pt", in: screen.offsetBy(dx: 0, dy: 24), size: 13, color: CGColor(gray: 1, alpha: 0.8))
    // Toolbar buttons from the real ToolbarLayout.
    for command in ToolbarCommand.allCases {
        guard let f = placement.frames[command.rawValue] else { continue }
        let r = f.offsetBy(dx: out.toolbarFrame.minX, dy: out.toolbarFrame.minY)
        let fill: CGColor = command == .click ? CGColor(red: 0.04, green: 0.52, blue: 1, alpha: 1)
            : command == .disconnect ? CGColor(red: 0.55, green: 0.12, blue: 0.12, alpha: 1) : CGColor(gray: 0.24, alpha: 1)
        rounded(r, 10, fill: fill)
        text(command.title, in: r, size: min(15, r.height * 0.42), color: CGColor(gray: 1, alpha: 1))
    }
    for o in c.occlusions {
        ctx.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 0.6)); ctx.fill(o)
    }
    for d in c.divisions {
        ctx.setFillColor(CGColor(red: 1, green: 0.75, blue: 0, alpha: 0.9)); ctx.fill(d)
    }
    ctx.restoreGState()
    if !placement.hidden.isEmpty {
        text("收进「更多」: \(placement.hidden.count) 个", in: CGRect(x: x, y: origin.y + c.size.height + 4, width: c.size.width, height: 22),
             size: 12, color: CGColor(gray: 0.3, alpha: 1))
    }
    print("\(c.title): desktop \(out.desktopFrame) toolbar \(out.toolbarFrame) axis \(out.axis) lanes \(placement.lanes) band \(placement.band) hidden \(placement.hidden) touchpad \(session.touchpadRects)")
    x += c.size.width + gap
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "layout.png"
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
print(CGImageDestinationFinalize(dest) ? "wrote \(out)" : "failed")
