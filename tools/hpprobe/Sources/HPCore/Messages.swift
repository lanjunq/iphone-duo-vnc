import Foundation

/// Client messages of macOS Screen Sharing's extended RFB, as far as the spike needs them.
public enum Msg {
    /// ViewerInfo (0x21): `u8 0x21 || u8 0 || u16 62 || u16 version 1 || u32 appID || u32 x3 app version ||
    /// u32 x3 OS version || 32-byte capability bitmap (bit i = byte i/8, mask 0x80 >> i%8)`.
    /// The field split is read from screensharingd's log format "appID %d app version %d.%d.%d OS version %d.%d.%d".
    public static func viewerInfo(appID: UInt32 = 1, appVersion: [UInt32] = [1, 0, 0], osVersion: [UInt32] = [26, 0, 0],
                                  capabilityBits: [Int] = [0, 2, 3, 30, 31, 32, 35, 81]) -> [UInt8] {
        var bitmap = [UInt8](repeating: 0, count: 32)
        for bit in capabilityBits where bit < 256 { bitmap[bit / 8] |= 0x80 >> UInt8(bit % 8) }
        var w = Writer()
        w.u8(0x21); w.u8(0); w.u16(62); w.u16(1); w.u32(appID)
        for v in appVersion { w.u32(v) }
        for v in osVersion { w.u32(v) }
        w.raw(bitmap)
        return w.bytes
    }

    /// SetEncryption command 1 (start): `12 00 | u16 1 | u16 1 | u16 1 | u32 1` (method 1 = AES-128).
    /// The 8-byte form without the trailing u32 is refused ("no valid encryption method found").
    public static let setEncryptionStart: [UInt8] = [0x12, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 1]
    /// SetEncryption command 2.
    public static let setEncryption2: [UInt8] = [0x12, 0, 0, 2, 0, 1, 0, 0]
    public static let setModeControl: [UInt8] = [0x0a, 0, 0, 1]

    public static func setEncodings(_ encs: [Int32]) -> [UInt8] {
        var w = Writer()
        w.u8(2); w.u8(0); w.u16(encs.count)
        for e in encs { w.i32(e) }
        return w.bytes
    }

    public static func setPixelFormat32() -> [UInt8] {
        // 32 bpp, depth 24, little endian, true colour, max 255, shifts 16/8/0.
        [0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]
    }

    public static func updateRequest(incremental: Bool, w: Int, h: Int) -> [UInt8] {
        var b = Writer()
        b.u8(3); b.u8(incremental ? 1 : 0); b.u16(0); b.u16(0); b.u16(w); b.u16(h)
        return b.bytes
    }

    /// AutoFrameBufferUpdate (0x09): `u8 9 || u8 0 || u16 1 || u32 screen || u16 x,y,w,h`.
    public static func autoUpdate(w: Int, h: Int, screen: UInt32 = 0xffff_ffff) -> [UInt8] {
        var b = Writer()
        b.u8(9); b.u8(0); b.u16(1); b.u32(screen); b.u16(0); b.u16(0); b.u16(w); b.u16(h)
        return b.bytes
    }

    public static func pointer(x: Int, y: Int, buttons: UInt8 = 0) -> [UInt8] {
        var b = Writer()
        b.u8(5); b.u8(buttons); b.u16(x); b.u16(y)
        return b.bytes
    }

    public static func key(_ keysym: UInt32, down: Bool) -> [UInt8] {
        var b = Writer()
        b.u8(4); b.u8(down ? 1 : 0); b.u16(0); b.u32(keysym)
        return b.bytes
    }

    /// SetDisplayConfiguration (0x1d) with one non-dynamic descriptor and one mode.
    public static func displayConfiguration(width: Int, height: Int, scaledWidth: Int, scaledHeight: Int,
                                            dynamic: Bool = false, displayType: UInt32 = 0) -> [UInt8] {
        var d = Writer()
        let modeCount = 1
        d.u16(0x9c + modeCount * 0x1c)
        d.raw([UInt8](repeating: 0, count: 120))
        d.u32(dynamic ? 1 : 0)
        d.u32(displayType)
        d.f32(Float(scaledWidth) * 0.1924)  // physical size in mm, roughly 132 pt per inch
        d.f32(Float(scaledHeight) * 0.1924)
        d.u32(UInt32(width)); d.u32(UInt32(height))
        d.u16(0); d.u16(0)
        d.u32(0)
        d.u16(modeCount)
        d.u32(UInt32(width)); d.u32(UInt32(height)); d.u32(UInt32(scaledWidth)); d.u32(UInt32(scaledHeight))
        d.f64(60); d.u32(0)
        var w = Writer()
        w.u8(0x1d); w.u8(0); w.u16(2 + 2 + 4 + d.bytes.count)
        w.u16(1); w.u16(1); w.u32(0)
        w.raw(d.bytes)
        return w.bytes
    }
}

/// MediaStreamOptions (0x1c), the client's media offer. Layout (offsets from the type byte):
/// `+0 u8 0x1c, u8 0 | +2 u16 size (total - 4) | +4 u16 version | +6 u32 flags (little endian) |
/// +10 u16 audio_len | +12 u16 video1_len | +14 u16 video2_len | +16 u32 0 | +20 16B session UUID |
/// +36 audio key1 (46B, viewer->server) | +82 audio key2 (46B, server->viewer) | +128 audio offer |
/// video1 key1, key2, offer | video2 key1, key2, offer (only when video2_len > 0)`.
/// Each key is a 32-byte SRTP master key followed by a 14-byte master salt.
public struct MediaStreamOptions {
    public var version: UInt16 = 2
    public var flags: UInt32 = 0
    public var sessionID: [UInt8]
    public var audioKeys: ([UInt8], [UInt8])
    public var audioOffer: [UInt8]
    public var video1Keys: ([UInt8], [UInt8])?
    public var video1Offer: [UInt8]
    public var video2Keys: ([UInt8], [UInt8])?
    public var video2Offer: [UInt8] = []

    public init(sessionID: [UInt8], audioKeys: ([UInt8], [UInt8]), audioOffer: [UInt8],
                video1Keys: ([UInt8], [UInt8])?, video1Offer: [UInt8]) {
        self.sessionID = sessionID
        self.audioKeys = audioKeys
        self.audioOffer = audioOffer
        self.video1Keys = video1Keys
        self.video1Offer = video1Offer
    }

    public func encode() -> [UInt8] {
        var w = Writer()
        w.u8(0x1c); w.u8(0); w.u16(0)
        w.u16(Int(version))
        w.raw([UInt8(flags & 0xff), UInt8(flags >> 8 & 0xff), UInt8(flags >> 16 & 0xff), UInt8(flags >> 24)])
        w.u16(audioOffer.count); w.u16(video1Offer.count); w.u16(video2Offer.count)
        w.u32(0)
        w.raw(sessionID)
        w.raw(audioKeys.0); w.raw(audioKeys.1); w.raw(audioOffer)
        if let k = video1Keys { w.raw(k.0); w.raw(k.1); w.raw(video1Offer) }
        if let k = video2Keys, !video2Offer.isEmpty { w.raw(k.0); w.raw(k.1); w.raw(video2Offer) }
        var b = w.bytes
        let size = b.count - 4
        b[2] = UInt8(size >> 8); b[3] = UInt8(size & 0xff)
        return b
    }
}
