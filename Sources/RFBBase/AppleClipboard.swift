import Foundation
import zlib

/// macOS Screen Sharing's own clipboard messages (not in RFC 6143 or the community rfbproto document;
/// layouts in `docs/macos-screen-sharing-notes.md`). Shared by the client and the mock server.
///
/// A Clipboard message (type 31, both directions) is a 16-byte header followed by a payload: one zlib
/// stream per message, ended with a sync flush and left unfinished (the server rejects a finished
/// stream). Uncompressed, the payload is a list of flavors: u32 count, then per flavor a u32-length
/// type name, u32 flags, u32 attribute count, attributes (u32-length key, u32-length value) and the
/// u32-length data. All integers big-endian. Only plain text is handled here.
public enum AppleClipboard {
    /// Client message types.
    public static let clipboardRequestType: UInt8 = 11
    public static let autoPasteboardType: UInt8 = 21
    public static let viewerInfoType: UInt8 = 33
    /// Clipboard message type, in both directions.
    public static let clipboardType: UInt8 = 31
    /// Server status message type; command `pasteboardChangedCommand` = the Mac's pasteboard changed.
    public static let statusType: UInt8 = 20
    public static let pasteboardChangedCommand: UInt16 = 2

    public static let utf8Flavor = "public.utf8-plain-text"
    public static let utf16Flavor = "public.utf16-plain-text"

    /// Compressed payloads above this are read past and dropped without allocating them whole.
    public static let maxPayloadLength = 16 << 20
    /// A payload length at or above this is not something the server sends (its own limit is 100 MB):
    /// the stream is out of step.
    public static let impossiblePayloadLength = 100_000_000
    /// Most bytes a payload may inflate to. The Mac sends text as three flavors (UTF-8, UTF-16 and a
    /// legacy one), about 2.6 times the UTF-8 size, so this carries roughly 3 MB of text.
    public static let maxUncompressedLength = 8 << 20

    /// The 16-byte header of a Clipboard message.
    public static func clipboardHeader(requestID: UInt32, uncompressedLength: Int, payloadLength: Int) -> Data {
        var b = ByteBuilder()
        b.u8(clipboardType); b.u8(0); b.u8(0); b.u8(0)
        b.u32(requestID); b.u32(UInt32(uncompressedLength)); b.u32(UInt32(payloadLength))
        return b.data
    }

    /// A complete Clipboard message carrying `text` as one UTF-8 flavor.
    public static func clipboardMessage(text: String, requestID: UInt32 = 0) -> Data {
        let plain = packText(text)
        let z = deflateSyncFlush(plain)
        return clipboardHeader(requestID: requestID, uncompressedLength: plain.count, payloadLength: z.count) + z
    }

    /// The uncompressed payload: one `public.utf8-plain-text` flavor without attributes.
    public static func packText(_ text: String) -> Data {
        var b = ByteBuilder()
        let name = Array(utf8Flavor.utf8), data = Array(text.utf8)
        b.u32(1)
        b.u32(UInt32(name.count)); b.bytes(name); b.u32(0); b.u32(0)
        b.u32(UInt32(data.count)); b.bytes(data)
        return b.data
    }

    /// The flavors (type name, data) of an uncompressed payload, or nil if it is malformed.
    public static func flavors(_ payload: Data) -> [(type: String, data: Data)]? {
        let b = [UInt8](payload)
        var i = 0
        func u32() -> Int? {
            guard i + 4 <= b.count else { return nil }
            defer { i += 4 }
            return Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
        }
        func blob() -> Data? {
            guard let n = u32(), n <= b.count - i else { return nil }
            defer { i += n }
            return Data(b[i..<(i + n)])
        }
        guard let count = u32(), count <= b.count / 16 else { return nil }
        var out: [(type: String, data: Data)] = []
        for _ in 0..<count {
            guard let name = blob(), u32() != nil, let attributes = u32(), attributes <= b.count / 8 else { return nil }
            for _ in 0..<attributes {
                guard blob() != nil, blob() != nil else { return nil }
            }
            guard let data = blob() else { return nil }
            out.append((String(decoding: name, as: UTF8.self), data))
        }
        return out
    }

    /// The text of an uncompressed payload: its UTF-8 flavor, else its UTF-16 (big-endian) flavor.
    /// Nil when malformed or without text; other flavors are ignored.
    public static func text(fromPayload payload: Data) -> String? {
        guard let list = flavors(payload) else { return nil }
        if let utf8 = list.first(where: { $0.type == utf8Flavor }) {
            return String(data: utf8.data, encoding: .utf8)
        }
        if let utf16 = list.first(where: { $0.type == utf16Flavor }) {
            return String(data: utf16.data, encoding: .utf16BigEndian)
        }
        return nil
    }

    /// The text of a compressed payload, or nil if it does not inflate within the limit, is malformed
    /// or holds no text.
    public static func text(fromCompressed payload: Data) -> String? {
        guard let plain = inflateSyncFlush(payload, maxOutput: maxUncompressedLength) else { return nil }
        return text(fromPayload: plain)
    }

    /// Compresses `data` as one zlib stream ended with Z_SYNC_FLUSH, not finished.
    public static func deflateSyncFlush(_ data: Data) -> Data {
        var zs = z_stream()
        guard deflateInit_(&zs, Z_DEFAULT_COMPRESSION, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return Data()
        }
        defer { deflateEnd(&zs) }
        var src = [UInt8](data)
        var out = [UInt8](repeating: 0, count: Int(deflateBound(&zs, uLong(src.count))) + 64)
        let produced: Int = src.withUnsafeMutableBufferPointer { sp in
            out.withUnsafeMutableBufferPointer { op in
                zs.next_in = sp.baseAddress; zs.avail_in = uInt(sp.count)
                zs.next_out = op.baseAddress; zs.avail_out = uInt(op.count)
                _ = deflate(&zs, Z_SYNC_FLUSH)
                return op.count - Int(zs.avail_out)
            }
        }
        return Data(out[0..<produced])
    }

    /// Inflates one zlib stream that may be finished or end with a sync flush. Nil on a zlib error
    /// or when the output would exceed `maxOutput` bytes.
    public static func inflateSyncFlush(_ data: Data, maxOutput: Int) -> Data? {
        var zs = z_stream()
        guard inflateInit_(&zs, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&zs) }
        var src = [UInt8](data)
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        return src.withUnsafeMutableBufferPointer { sp -> Data? in
            zs.next_in = sp.baseAddress; zs.avail_in = uInt(sp.count)
            while true {
                let (rc, produced): (Int32, Int) = chunk.withUnsafeMutableBufferPointer { op in
                    zs.next_out = op.baseAddress; zs.avail_out = uInt(op.count)
                    let rc = inflate(&zs, Z_SYNC_FLUSH)
                    return (rc, op.count - Int(zs.avail_out))
                }
                guard result.count + produced <= maxOutput else { return nil }
                result.append(contentsOf: chunk[0..<produced])
                switch rc {
                case Z_STREAM_END:
                    return result
                case Z_OK:
                    // Output space left over means zlib consumed all it could.
                    if zs.avail_out > 0 && zs.avail_in == 0 { return result }
                case Z_BUF_ERROR:
                    // No progress possible: fine once all input is used (a sync-flushed stream ends so).
                    return zs.avail_in == 0 ? result : nil
                default:
                    return nil
                }
            }
        }
    }

    /// ViewerInfo (client type 33, 66 bytes): u16 version 1 at offset 4, and from offset 34 a 256-bit map
    /// of the server message types this viewer understands (type t is bit `0x80 >> (t % 8)` of byte
    /// t / 8). Offsets 6 to 33 are not understood and sent as zeros, which works.
    public static func viewerInfo(understoodServerTypes: [UInt8]) -> Data {
        var m = [UInt8](repeating: 0, count: 66)
        m[0] = viewerInfoType
        m[5] = 1
        for t in understoodServerTypes { m[34 + Int(t) / 8] |= UInt8(0x80 >> (Int(t) % 8)) }
        return Data(m)
    }

    /// AutoPasteboard (client type 21, 8 bytes): command 1 starts watching the pasteboard, 2 stops.
    public static func autoPasteboard(watch: Bool) -> Data {
        var b = ByteBuilder()
        b.u8(autoPasteboardType); b.u8(0); b.u16(watch ? 1 : 2); b.u32(0)
        return b.data
    }

    /// ClipboardRequest (client type 11, 8 bytes): flags 0 (all flavors), the request id.
    public static func clipboardRequest(id: UInt32) -> Data {
        var b = ByteBuilder()
        b.u8(clipboardRequestType); b.u8(0); b.u16(0); b.u32(id)
        return b.data
    }

    /// A status message (server type 20, 8 bytes) with `command`.
    public static func statusMessage(command: UInt16) -> Data {
        var b = ByteBuilder()
        b.u8(statusType); b.u8(0); b.u16(4); b.u16(1); b.u16(command)
        return b.data
    }
}
