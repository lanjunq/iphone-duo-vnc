import Foundation
import RFBBase

/// A picture for `ImageSlidesScene`: BGRX pixels, 4 bytes per pixel, rows top to bottom.
public struct MockImage: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var bgrx: [UInt8]

    public init(width: Int, height: Int, bgrx: [UInt8]) {
        precondition(width > 0 && height > 0 && bgrx.count == width * height * 4, "MockImage: size and pixels disagree")
        self.width = width
        self.height = height
        self.bgrx = bgrx
    }
}

/// Serves given pictures instead of a drawn desktop (`rfbmock serve --image`), for recordings that need
/// a realistic desktop. Shows the first picture; each left-button press or Return key press shows the
/// next one, and the last one stays. A picture smaller than the framebuffer is drawn at the top left
/// on black; a larger one is cropped.
public final class ImageSlidesScene: MockScene {
    public let slides: [MockImage]
    public private(set) var index: Int = 0
    public let cursor: RFBCursor
    private var lastButtons: RFBButtonMask = []

    /// Return on the main keyboard and on the keypad.
    static let returnKeysyms: Set<UInt32> = [0xff0d, 0xff8d]

    public init(slides: [MockImage], cursorScale: Int = 1) {
        precondition(!slides.isEmpty, "ImageSlidesScene needs at least one picture")
        self.slides = slides
        self.cursor = MockCursors.arrow(scale: cursorScale)
    }

    public func render(into fb: Framebuffer) {
        let (w, h) = fb.size
        guard w > 0, h > 0 else { return }
        let bounds = RFBRect(x: 0, y: 0, width: w, height: h)
        try? fb.fill(bounds, blue: 0, green: 0, red: 0)
        let image = slides[index]
        let cw = min(w, image.width), ch = min(h, image.height)
        if cw == image.width {
            try? fb.writeBGRX(RFBRect(x: 0, y: 0, width: cw, height: ch), Array(image.bgrx[0..<(cw * ch * 4)]))
        } else {
            var rows = [UInt8](repeating: 0, count: cw * ch * 4)
            for y in 0..<ch {
                let src = y * image.width * 4
                rows.replaceSubrange((y * cw * 4)..<((y + 1) * cw * 4), with: image.bgrx[src..<(src + cw * 4)])
            }
            try? fb.writeBGRX(RFBRect(x: 0, y: 0, width: cw, height: ch), rows)
        }
    }

    public func pointerEvent(x: Int, y: Int, buttons: RFBButtonMask, framebuffer fb: Framebuffer) -> [RFBRect] {
        defer { lastButtons = buttons }
        guard buttons.contains(.left), !lastButtons.contains(.left) else { return [] }
        return advance(fb)
    }

    public func keyEvent(keysym: UInt32, down: Bool, framebuffer fb: Framebuffer) -> [RFBRect] {
        guard down, Self.returnKeysyms.contains(keysym) else { return [] }
        return advance(fb)
    }

    private func advance(_ fb: Framebuffer) -> [RFBRect] {
        guard index + 1 < slides.count else { return [] }
        index += 1
        render(into: fb)
        return [RFBRect(x: 0, y: 0, width: fb.width, height: fb.height)]
    }
}
