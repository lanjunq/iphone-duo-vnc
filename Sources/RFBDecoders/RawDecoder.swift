import Foundation
import RFBBase

/// Raw (0): width*height wire pixels. Read in bands of rows to bound memory.
public final class RawDecoder: PixelFormatDecoder {
    public let encoding: Int32 = RFBEncoding.raw
    public var pixelFormat: WirePixelFormat = .bgrx8888
    /// Target bytes per bulk read.
    static let bandBytes = 1 << 20

    public init() {}

    public func decode(rect: RFBRect, reader: RFBReader, framebuffer: Framebuffer) async throws {
        try validate(rect, in: framebuffer)
        if rect.isEmpty { return }
        let rowBytes = rect.width * pixelFormat.bytesPerPixel
        let bandRows = max(1, Self.bandBytes / rowBytes)
        var y = 0
        while y < rect.height {
            let rows = min(bandRows, rect.height - y)
            let pixels = try await reader.bytes(rows * rowBytes)
            try framebuffer.writeBGRX(RFBRect(x: rect.x, y: rect.y + y, width: rect.width, height: rows),
                                      pixelFormat.bgrx(pixels))
            y += rows
        }
    }
}

/// CopyRect (1): src-x, src-y (U16 each); copies an area already in the framebuffer.
public final class CopyRectDecoder: PixelFormatDecoder {
    public let encoding: Int32 = RFBEncoding.copyRect
    /// Unused: CopyRect carries no pixels.
    public var pixelFormat: WirePixelFormat = .bgrx8888

    public init() {}

    public func decode(rect: RFBRect, reader: RFBReader, framebuffer: Framebuffer) async throws {
        try validate(rect, in: framebuffer)
        let sx = Int(try await reader.u16())
        let sy = Int(try await reader.u16())
        try validate(RFBRect(x: sx, y: sy, width: rect.width, height: rect.height), in: framebuffer)
        try framebuffer.copy(fromX: sx, y: sy, to: rect)
    }
}

/// RRE (2): U32 subrect count, background PIXEL, then count x (PIXEL, U16 x, y, w, h).
public final class RREDecoder: PixelFormatDecoder {
    public let encoding: Int32 = RFBEncoding.rre
    public var pixelFormat: WirePixelFormat = .bgrx8888
    /// Subrectangles read per bulk read (12 bytes each).
    static let batch = 4096

    public init() {}

    public func decode(rect: RFBRect, reader: RFBReader, framebuffer: Framebuffer) async throws {
        try validate(rect, in: framebuffer)
        let count = Int(try await reader.u32())
        let bpp = pixelFormat.bytesPerPixel
        let bg = try await reader.bytes(bpp)
        let c = bg.withUnsafeBufferPointer { pixelFormat.color(at: $0.baseAddress!) }
        try framebuffer.fill(rect, blue: c.b, green: c.g, red: c.r)
        let stride = bpp + 8
        var left = count
        while left > 0 {
            let n = min(left, Self.batch)
            let d = try await reader.bytes(n * stride)
            for i in 0..<n {
                let o = i * stride
                let sx = Int(d[o + bpp]) << 8 | Int(d[o + bpp + 1])
                let sy = Int(d[o + bpp + 2]) << 8 | Int(d[o + bpp + 3])
                let sw = Int(d[o + bpp + 4]) << 8 | Int(d[o + bpp + 5])
                let sh = Int(d[o + bpp + 6]) << 8 | Int(d[o + bpp + 7])
                guard sx + sw <= rect.width, sy + sh <= rect.height else {
                    throw RFBError.decodeFailed("RRE subrect (\(sx),\(sy) \(sw)x\(sh)) outside \(rect.width)x\(rect.height)")
                }
                let sc = d.withUnsafeBufferPointer { pixelFormat.color(at: $0.baseAddress! + o) }
                try framebuffer.fill(RFBRect(x: rect.x + sx, y: rect.y + sy, width: sw, height: sh),
                                     blue: sc.b, green: sc.g, red: sc.r)
            }
            left -= n
        }
    }
}

/// Zlib (6): U32 length + zlib data that inflates to a Raw rectangle. One stream per connection.
public final class ZlibDecoder: PixelFormatDecoder {
    public let encoding: Int32 = RFBEncoding.zlib
    public var pixelFormat: WirePixelFormat = .bgrx8888
    let stream = InflateStream()

    public init() {}

    public func decode(rect: RFBRect, reader: RFBReader, framebuffer: Framebuffer) async throws {
        try validate(rect, in: framebuffer)
        let length = Int(try await reader.u32())
        let rawSize = rect.width * rect.height * pixelFormat.bytesPerPixel
        guard length <= compressedLengthLimit(forUncompressed: rawSize) else {
            throw RFBError.decodeFailed("Zlib length \(length) too large for \(rect.width)x\(rect.height)")
        }
        let compressed = try await reader.bytes(length)
        let pixels = try stream.inflate(compressed, exactOutputSize: rawSize)
        try framebuffer.writeBGRX(rect, pixelFormat.bgrx(pixels))
    }
}
