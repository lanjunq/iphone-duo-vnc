import Foundation

/// macOS Screen Sharing's own client messages outside the clipboard (`AppleClipboard`) and the media
/// session (`RFBMedia`); layouts in `docs/macos-screen-sharing-notes.md`.
public enum AppleMessages {
    public static let viewerInfoType: UInt8 = 33
    public static let setEncryptionType: UInt8 = 0x12
    public static let mediaStreamOptionsType: UInt8 = 0x1c

    /// Pseudo-encoding of the rectangle that carries the record layer's keys (rekey).
    public static let rekeyEncoding: Int32 = 0x44f
    /// Encoding of the rectangle that carries media messages (announcement, answer, error).
    public static let mediaEncoding: Int32 = 1010
    /// ClientInit bit that asks for the encrypted session's extensions; 0x40 (not set by this client)
    /// would ask for the session-select phase, which a Mac account that is not at the console must answer.
    public static let clientInitAppleFlag: UInt8 = 0x80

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

    /// SetEncryption command 1 (start, AES-128): `12 00 0001 0001 0001 00000001`. The server refuses the
    /// 8-byte form without the trailing word.
    public static let startEncryption = Data([0x12, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 1])
    /// SetEncryption command 2: after it the server decrypts everything it receives.
    public static let confirmEncryption = Data([0x12, 0, 0, 2, 0, 1, 0, 0])

    /// Byte lengths of the client messages at the start of `data`, so each can travel in its own record.
    /// Covers the messages this client sends; anything unknown or incomplete is returned as one piece.
    public static func splitClientMessages(_ data: Data) -> [Range<Int>] {
        let b = [UInt8](data)
        var out: [Range<Int>] = []
        var i = 0
        func u16(_ o: Int) -> Int? { i + o + 2 <= b.count ? Int(b[i + o]) << 8 | Int(b[i + o + 1]) : nil }
        func u32(_ o: Int) -> Int? {
            guard i + o + 4 <= b.count else { return nil }
            return Int(b[i + o]) << 24 | Int(b[i + o + 1]) << 16 | Int(b[i + o + 2]) << 8 | Int(b[i + o + 3])
        }
        while i < b.count {
            let length: Int?
            switch b[i] {
            case 0: length = 20                                   // SetPixelFormat
            case 2: length = u16(2).map { 4 + 4 * $0 }            // SetEncodings
            case 3: length = 10                                   // FramebufferUpdateRequest
            case 4, 11, 21: length = 8                            // KeyEvent, ClipboardRequest, AutoPasteboard
            case 5: length = 6                                    // PointerEvent
            case 6: length = u32(4).map { 8 + Int(Int32(truncatingIfNeeded: $0).magnitude) }  // ClientCutText
            case 31: length = u32(12).map { 16 + $0 }             // Clipboard
            case viewerInfoType: length = u16(2).map { $0 > 62 ? 4 + $0 : 66 }
            case setEncryptionType: length = u16(2).map { $0 == 1 ? 12 : 8 }
            case mediaStreamOptionsType: length = u16(2).map { 4 + $0 }
            default: length = nil
            }
            guard let n = length, n > 0, i + n <= b.count else {
                out.append(i..<b.count)
                break
            }
            out.append(i..<(i + n))
            i += n
        }
        return out
    }
}
