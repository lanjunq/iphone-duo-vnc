import Foundation
import Testing
@testable import RFBMockServer
import RFBBase

@Suite struct ImageSlidesSceneTests {
    /// A solid picture of one colour.
    func solid(_ w: Int, _ h: Int, red: UInt8, green: UInt8, blue: UInt8) -> MockImage {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: px.count, by: 4) { px[i] = blue; px[i + 1] = green; px[i + 2] = red }
        return MockImage(width: w, height: h, bgrx: px)
    }

    @Test func showsFirstPictureThenAdvancesOnClickAndReturn() {
        let scene = ImageSlidesScene(slides: [solid(8, 4, red: 200, green: 0, blue: 0),
                                              solid(8, 4, red: 0, green: 200, blue: 0),
                                              solid(8, 4, red: 0, green: 0, blue: 200)])
        let fb = Framebuffer(width: 8, height: 4)
        scene.render(into: fb)
        #expect(fb.pixel(x: 7, y: 3).red == 200)

        // A move or a release does nothing; the press shows the next picture and reports the whole screen.
        #expect(scene.pointerEvent(x: 1, y: 1, buttons: [], framebuffer: fb).isEmpty)
        let dirty = scene.pointerEvent(x: 1, y: 1, buttons: .left, framebuffer: fb)
        #expect(dirty == [RFBRect(x: 0, y: 0, width: 8, height: 4)])
        #expect(fb.pixel(x: 0, y: 0).green == 200)
        // Holding the button (a drag) does not advance again.
        #expect(scene.pointerEvent(x: 2, y: 2, buttons: .left, framebuffer: fb).isEmpty)
        #expect(scene.pointerEvent(x: 2, y: 2, buttons: [], framebuffer: fb).isEmpty)

        // Other keys and key releases do nothing; Return advances.
        #expect(scene.keyEvent(keysym: 0x61, down: true, framebuffer: fb).isEmpty)
        #expect(scene.keyEvent(keysym: 0xff0d, down: false, framebuffer: fb).isEmpty)
        #expect(!scene.keyEvent(keysym: 0xff0d, down: true, framebuffer: fb).isEmpty)
        #expect(fb.pixel(x: 0, y: 0).blue == 200)
        #expect(scene.index == 2)

        // The last picture stays.
        #expect(scene.pointerEvent(x: 1, y: 1, buttons: .left, framebuffer: fb).isEmpty)
        #expect(scene.index == 2)
    }

    @Test func smallerPictureDrawsTopLeftOnBlackAndLargerIsCropped() {
        let small = ImageSlidesScene(slides: [solid(4, 2, red: 255, green: 255, blue: 255)])
        let fb = Framebuffer(width: 8, height: 4)
        small.render(into: fb)
        #expect(fb.pixel(x: 3, y: 1).red == 255)
        #expect(fb.pixel(x: 4, y: 1).red == 0)
        #expect(fb.pixel(x: 0, y: 2).red == 0)

        let large = ImageSlidesScene(slides: [solid(16, 8, red: 10, green: 20, blue: 30)], cursorScale: 2)
        large.render(into: fb)
        #expect(fb.pixel(x: 7, y: 3).green == 20)
        #expect(large.cursor.width == 24)
    }
}
