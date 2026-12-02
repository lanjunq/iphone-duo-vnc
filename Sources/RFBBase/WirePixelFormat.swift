import Foundation

/// The pixel formats this client can negotiate, and the ONLY place where wire pixels are turned into
/// the framebuffer's B,G,R,X bytes. Decoders read pixels through it; the framebuffer and the renderer
/// always hold `bgrx8888`.
///
/// - `bgrx8888`: 32 bpp, depth 24, little-endian, R<<16 G<<8 B<<0. A PIXEL is the 4 bytes B,G,R,X;
///   a ZRLE CPIXEL is 3 bytes B,G,R; a Tight TPIXEL is 3 bytes R,G,B.
/// - `rgb565`: 16 bpp, depth 16, little-endian, R<<11 G<<5 B<<0. PIXEL and ZRLE CPIXEL are both the
///   2 bytes of the little-endian value. Not offered with Tight (the client leaves Tight out of
///   SetEncodings in this format).
///
/// macOS Screen Sharing honours `rgb565`: the same screen costs a quarter to seven tenths of the bytes
/// (gradients and photos compress far better once the low bits are gone), at the price of visible
/// banding on gradients. 8 bpp formats make it close the connection.
public enum WirePixelFormat: String, Sendable, Equatable, CaseIterable, Codable {
    case bgrx8888
    case rgb565

    /// The 16-byte PIXEL_FORMAT sent in SetPixelFormat.
    public var pixelFormat: PixelFormat {
        switch self {
        case .bgrx8888: return .bgrx8888
        case .rgb565:
            return PixelFormat(bitsPerPixel: 16, depth: 16, bigEndian: false, trueColor: true,
                               redMax: 31, greenMax: 63, blueMax: 31, redShift: 11, greenShift: 5, blueShift: 0)
        }
    }

    /// Bytes per PIXEL (Raw, Zlib, Hextile, RRE, Cursor).
    @inlinable public var bytesPerPixel: Int { self == .bgrx8888 ? 4 : 2 }

    /// Bytes per ZRLE CPIXEL (RFC 6143 7.7.6).
    @inlinable public var compactBytes: Int { self == .bgrx8888 ? 3 : 2 }

    /// Short label for the performance overlay; nil for the full-colour format.
    public var label: String? { self == .bgrx8888 ? nil : "16 位" }

    // MARK: Decoding (wire -> B, G, R)

    /// Colour of one pixel of `width` bytes (`bytesPerPixel` or `compactBytes`). For `bgrx8888` both
    /// widths start with B, G, R. For `rgb565` the 5/6-bit channels are widened by bit replication, so
    /// 0 maps to 0 and the maximum to 255.
    @inlinable @inline(__always)
    public func color(at p: UnsafePointer<UInt8>) -> (b: UInt8, g: UInt8, r: UInt8) {
        switch self {
        case .bgrx8888:
            return (p[0], p[1], p[2])
        case .rgb565:
            let v = UInt16(p[0]) | UInt16(p[1]) << 8
            let r5 = UInt8(truncatingIfNeeded: v >> 11)
            let g6 = UInt8(truncatingIfNeeded: (v >> 5) & 0x3f)
            let b5 = UInt8(truncatingIfNeeded: v & 0x1f)
            return (b5 << 3 | b5 >> 2, g6 << 2 | g6 >> 4, r5 << 3 | r5 >> 2)
        }
    }

    /// Converts `count` wire pixels, each `stride` bytes apart (`bytesPerPixel` or `compactBytes`),
    /// to B,G,R,255 at `dst` (4 bytes each).
    @inlinable @inline(__always)
    public func convert(_ src: UnsafePointer<UInt8>, stride: Int, count: Int, to dst: UnsafeMutablePointer<UInt8>) {
        var s = src, d = dst
        if case .bgrx8888 = self {
            // A plain copy; the constant stride keeps this loop as tight as the decoders' old one.
            if stride == 3 {
                for _ in 0..<count {
                    d[0] = s[0]; d[1] = s[1]; d[2] = s[2]; d[3] = 255
                    s += 3; d += 4
                }
            } else {
                for _ in 0..<count {
                    d[0] = s[0]; d[1] = s[1]; d[2] = s[2]; d[3] = 255
                    s += stride; d += 4
                }
            }
            return
        }
        for _ in 0..<count {
            let c = color(at: s)
            d[0] = c.b; d[1] = c.g; d[2] = c.r; d[3] = 255
            s += stride; d += 4
        }
    }

    /// `pixels` (whole PIXELs, `bytesPerPixel` each) as B,G,R,X bytes ready for `Framebuffer.writeBGRX`.
    /// Returns the input unchanged for `bgrx8888`.
    public func bgrx(_ pixels: [UInt8]) -> [UInt8] {
        if self == .bgrx8888 { return pixels }
        let n = pixels.count / bytesPerPixel
        var out = [UInt8](repeating: 255, count: n * 4)
        pixels.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                if n > 0 { convert(s.baseAddress!, stride: bytesPerPixel, count: n, to: d.baseAddress!) }
            }
        }
        return out
    }

    /// Format matching the PIXEL_FORMAT a client declared, or nil if this client never sends it.
    public init?(_ pf: PixelFormat) {
        guard let f = Self.allCases.first(where: { $0.pixelFormat == pf }) else { return nil }
        self = f
    }

    // MARK: Encoding (servers, tests)

    /// Wire bytes of one pixel given as 8-bit channels (`compact`: ZRLE CPIXEL instead of PIXEL).
    /// Channels are rounded to the nearest level.
    public func encode(r: UInt8, g: UInt8, b: UInt8, compact: Bool = false) -> [UInt8] {
        switch self {
        case .bgrx8888:
            return compact ? [b, g, r] : [b, g, r, 0]
        case .rgb565:
            func level(_ c: UInt8, _ max: UInt32) -> UInt16 { UInt16((UInt32(c) * max + 127) / 255) }
            let v = level(r, 31) << 11 | level(g, 63) << 5 | level(b, 31)
            return [UInt8(v & 0xff), UInt8(v >> 8)]
        }
    }
}
