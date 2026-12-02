import Testing
import Foundation
@testable import RFBBase

@Suite struct WirePixelFormatTests {
    func decode(_ f: WirePixelFormat, _ bytes: [UInt8]) -> [UInt8] {
        let c = bytes.withUnsafeBufferPointer { f.color(at: $0.baseAddress!) }
        return [c.b, c.g, c.r]
    }

    @Test func rgb565ChannelsWidenToTheFullRange() {
        let f = WirePixelFormat.rgb565
        #expect(decode(f, [0x00, 0x00]) == [0, 0, 0])
        #expect(decode(f, [0xff, 0xff]) == [255, 255, 255])
        #expect(decode(f, [0x00, 0xf8]) == [0, 0, 255])      // red   0xF800 (little-endian)
        #expect(decode(f, [0xe0, 0x07]) == [0, 255, 0])      // green 0x07E0
        #expect(decode(f, [0x1f, 0x00]) == [255, 0, 0])      // blue  0x001F
        #expect(decode(f, [0x10, 0x84]) == [132, 130, 132])  // 0x8410: 16/32/16 of 31/63/31
    }

    @Test func rgb565EncodeDecodeRoundTripsEveryValue() {
        let f = WirePixelFormat.rgb565
        var bad = 0
        for v in 0..<65536 {
            let wire = [UInt8(v & 0xff), UInt8(v >> 8)]
            let c = decode(f, wire)
            if f.encode(r: c[2], g: c[1], b: c[0]) != wire { bad += 1 }
        }
        #expect(bad == 0)
    }

    @Test func rgb565EncodeRoundsToTheNearestLevel() {
        let f = WirePixelFormat.rgb565
        // Level 1 of 31 is 8.2 in 8 bits: 5 is closer to it than to 0, 4 is not.
        #expect(f.encode(r: 0, g: 0, b: 5) == [0x01, 0x00])
        #expect(f.encode(r: 0, g: 0, b: 4) == [0x00, 0x00])
        #expect(f.encode(r: 255, g: 255, b: 255, compact: true) == [0xff, 0xff])
    }

    @Test func bgrx8888PassesBytesThrough() {
        let f = WirePixelFormat.bgrx8888
        #expect(decode(f, [1, 2, 3, 99]) == [1, 2, 3])
        #expect(f.bgrx([1, 2, 3, 99, 4, 5, 6, 7]) == [1, 2, 3, 99, 4, 5, 6, 7])
        #expect(f.encode(r: 3, g: 2, b: 1) == [1, 2, 3, 0])
        #expect(f.encode(r: 3, g: 2, b: 1, compact: true) == [1, 2, 3])
    }

    @Test func rgb565RowsBecomeOpaqueBGRX() {
        #expect(WirePixelFormat.rgb565.bgrx([0x00, 0xf8, 0x1f, 0x00]) == [0, 0, 255, 255, 255, 0, 0, 255])
    }

    @Test func sizesAndWireFormat() {
        #expect(WirePixelFormat.bgrx8888.bytesPerPixel == 4 && WirePixelFormat.bgrx8888.compactBytes == 3)
        #expect(WirePixelFormat.rgb565.bytesPerPixel == 2 && WirePixelFormat.rgb565.compactBytes == 2)
        #expect([UInt8](WirePixelFormat.rgb565.pixelFormat.encoded()) == [16, 16, 0, 1, 0, 31, 0, 63, 0, 31, 11, 5, 0, 0, 0, 0])
        #expect(WirePixelFormat(PixelFormat.bgrx8888) == .bgrx8888)
        #expect(WirePixelFormat(WirePixelFormat.rgb565.pixelFormat) == .rgb565)
        var other = PixelFormat.bgrx8888
        other.bitsPerPixel = 8
        #expect(WirePixelFormat(other) == nil)
    }
}
