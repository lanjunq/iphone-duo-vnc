import RFBCore
import DuoVNCKit

public extension DesktopPreview {
    /// The framebuffer's current picture, shrunk (see `DesktopPreview.downscale`).
    init?(framebuffer: Framebuffer) {
        guard let preview = framebuffer.withPixels({ (bytes, width, height) -> DesktopPreview? in
            DesktopPreview.downscale(bgra: bytes, width: width, height: height)
        }) else { return nil }
        self = preview
    }
}
