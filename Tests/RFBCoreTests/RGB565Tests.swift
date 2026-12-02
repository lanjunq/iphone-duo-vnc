import Foundation
import Testing
@testable import RFBCore
@testable import RFBMockServer

/// The economy pixel format end to end: mock encoders produce RGB565, the real decoders read it.
@Suite struct RGB565Tests {
    static let format = WirePixelFormat.rgb565

    /// `expected` with every colour rounded to what RGB565 carries.
    static func quantized(_ e: (pixels: [UInt8], width: Int, height: Int)) -> (pixels: [UInt8], width: Int, height: Int) {
        var p = e.pixels
        for i in stride(from: 0, to: p.count, by: 4) {
            let wire = format.encode(r: p[i + 2], g: p[i + 1], b: p[i])
            let c = wire.withUnsafeBufferPointer { format.color(at: $0.baseAddress!) }
            p[i] = c.b; p[i + 1] = c.g; p[i + 2] = c.r
        }
        return (p, e.width, e.height)
    }

    /// A picture with gradients, flat areas and few-colour tiles, so every tile kind shows up.
    static func picture(width: Int, height: Int) -> Framebuffer {
        let fb = Framebuffer(width: width, height: height)
        fb.withMutablePixels { buf, w, h in
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    let flat = x < w / 3
                    buf[i] = flat ? 200 : UInt8((x * 7) & 0xff)
                    buf[i + 1] = flat ? (y % 9 < 2 ? 30 : 200) : UInt8((y * 5) & 0xff)
                    buf[i + 2] = flat ? 200 : UInt8((x + y) & 0xff)
                    buf[i + 3] = 255
                }
            }
        }
        return fb
    }

    func decode(_ encoded: [MockEncodedRect], with decoder: any RectDecoder, into fb: Framebuffer) async throws {
        let (a, b) = PipeByteStream.makePair()
        var wire = Data()
        for r in encoded { wire.append(r.payload) }
        try await a.write(wire + Data([0xA7]))
        let reader = RFBReader(stream: b, chunkSize: 997)
        for r in encoded { try await decoder.decode(rect: r.rect, reader: reader, framebuffer: fb) }
        #expect(try await reader.u8() == 0xA7, "decoder did not consume exactly its payload")
        a.close()
    }

    static let zrleModes: [MockZRLEEncoder.ForcedMode?] = [nil, .raw, .solid, .packedPalette, .plainRLE, .paletteRLE]

    @Test(arguments: zrleModes)
    func zrleDecodesEveryTileKind(mode: MockZRLEEncoder.ForcedMode?) async throws {
        let src = Self.picture(width: 150, height: 97)
        let rect = RFBRect(x: 0, y: 0, width: 150, height: 97)
        let encoded = try MockZRLEEncoder(level: 6, forcedMode: mode, format: Self.format).encode(rect, from: src)
        let decoder = ZRLEDecoder()
        decoder.pixelFormat = Self.format
        let fb = Framebuffer(width: 150, height: 97)
        try await decode(encoded, with: decoder, into: fb)
        let expected = Self.quantized((try src.copyPixels(rect), 150, 97))
        let diff = compare(fb, expected)
        #expect(diff.mismatched == 0, "\(String(describing: mode)): \(diff)")
    }

    @Test func rawZlibAndHextileDecode() async throws {
        let src = Self.picture(width: 77, height: 41)
        let rect = RFBRect(x: 0, y: 0, width: 77, height: 41)
        let expected = Self.quantized((try src.copyPixels(rect), 77, 41))
        let pairs: [(any MockRectEncoder, any PixelFormatDecoder)] = [
            (MockRawEncoder(format: Self.format), RawDecoder()),
            (MockZlibEncoder(level: 6, format: Self.format), ZlibDecoder()),
            (MockHextileEncoder(format: Self.format), HextileDecoder()),
        ]
        for (encoder, decoder) in pairs {
            decoder.pixelFormat = Self.format
            let fb = Framebuffer(width: 77, height: 41)
            // Two rectangles in a row: persistent zlib streams must stay in step.
            try await decode(try encoder.encode(rect, from: src) + encoder.encode(rect, from: src), with: decoder, into: fb)
            let diff = compare(fb, expected)
            #expect(diff.mismatched == 0, "\(encoder.encoding): \(diff)")
        }
    }

    @Test func rreDecodes() async throws {
        // Background red, one green and one blue subrectangle; 2-byte pixels.
        var wire: [UInt8] = [0, 0, 0, 2] + Self.format.encode(r: 255, g: 0, b: 0)
        wire += Self.format.encode(r: 0, g: 255, b: 0) + [0, 1, 0, 2, 0, 3, 0, 4]
        wire += Self.format.encode(r: 0, g: 0, b: 255) + [0, 5, 0, 0, 0, 1, 0, 1]
        let decoder = RREDecoder()
        decoder.pixelFormat = Self.format
        let fb = Framebuffer(width: 8, height: 8)
        let (a, b) = PipeByteStream.makePair()
        try await a.write(Data(wire + [0xA7]))
        let reader = RFBReader(stream: b)
        try await decoder.decode(rect: RFBRect(x: 0, y: 0, width: 8, height: 8), reader: reader, framebuffer: fb)
        #expect(try await reader.u8() == 0xA7)
        let px = try fb.copyPixels(RFBRect(x: 0, y: 0, width: 8, height: 8))
        func at(_ x: Int, _ y: Int) -> [UInt8] { Array(px[((y * 8 + x) * 4)..<((y * 8 + x) * 4 + 4)]) }
        #expect(at(0, 0) == [0, 0, 255, 255])
        #expect(at(1, 2) == [0, 255, 0, 255] && at(3, 5) == [0, 255, 0, 255])
        #expect(at(5, 0) == [255, 0, 0, 255])
        a.close()
    }

    static let encodings: [Int32] = [RFBEncoding.raw, RFBEncoding.hextile, RFBEncoding.zlib, RFBEncoding.zrle]

    @Test(arguments: encodings)
    func sessionInRGB565IsExactAfterRounding(encoding: Int32) async throws {
        let s = PipeSession.make(server: MockServerConfiguration(width: 333, height: 211),
                                 decoders: [encoding]) { $0.pixelFormat = .rgb565 }
        _ = try await s.connectAndWaitForFirstFrame()
        let expected = Self.quantized(try #require(serverSnapshot(s.server)))
        let diff = compare(s.client.framebuffer, expected)
        #expect(diff.sizeMatches && diff.mismatched == 0, "\(encoding): \(diff)")
        let used = Set(s.server.sentUpdates.flatMap { $0.rects.map(\.encoding) }.filter { $0 >= 0 })
        #expect(used == [encoding])
        await s.close()
    }

    @Test func defaultWiringLeavesTightOutAndDeclaresRGB565() async throws {
        let s = PipeSession.make(server: MockServerConfiguration(width: 120, height: 90)) { $0.pixelFormat = .rgb565 }
        _ = try await s.connectAndWaitForFirstFrame()
        let events = s.server.receivedEvents
        let formats = events.compactMap { if case .setPixelFormat(let pf) = $0 { return pf } else { return nil } }
        #expect(formats == [WirePixelFormat.rgb565.pixelFormat])
        let encodings = try #require(events.compactMap { if case .setEncodings(let e) = $0 { return e } else { return nil } }.last)
        #expect(!encodings.contains(RFBEncoding.tight))
        #expect(!encodings.contains(RFBEncoding.jpegQuality(6)))
        #expect(encodings.contains(RFBEncoding.zrle) && encodings.contains(RFBEncoding.raw))
        let diff = compare(s.client.framebuffer, Self.quantized(try #require(serverSnapshot(s.server))))
        #expect(diff.mismatched == 0, "\(diff)")
        await s.close()
    }

    @Test func cursorShapeArrivesIn16Bit() async throws {
        let s = PipeSession.make(server: MockServerConfiguration(width: 100, height: 80)) { $0.pixelFormat = .rgb565 }
        _ = try await s.connectAndWaitForFirstFrame()
        let ok = await s.collector.wait { evs in evs.contains { if case .cursorChanged = $0 { return true } else { return false } } }
        #expect(ok)
        let cursor = try #require(s.collector.events.compactMap { if case .cursorChanged(let c) = $0 { return c } else { return nil } }.first)
        let expected = MockCursors.arrow(scale: 1)
        #expect(cursor.width == expected.width && cursor.height == expected.height)
        let a = [UInt8](cursor.bgra), b = [UInt8](expected.bgra)
        var bad = 0
        for i in stride(from: 0, to: min(a.count, b.count), by: 4) {
            let opaque = b[i + 3] >= 128
            if opaque != (a[i + 3] == 255) { bad += 1; continue }
            if opaque && (0..<3).contains(where: { abs(Int(a[i + $0]) - Int(b[i + $0])) > 4 }) { bad += 1 }
        }
        #expect(bad == 0)
        await s.close()
    }
}
