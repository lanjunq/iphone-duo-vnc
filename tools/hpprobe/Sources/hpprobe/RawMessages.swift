import Foundation
import HPCore
import RFBCore

/// Raw client messages the probe sends by hand (the app builds these inside RFBClient). ViewerInfo
/// and SetEncryption come from the app's `AppleMessages`.
enum Msg {
    static func viewerInfo() -> [UInt8] { [UInt8](AppleMessages.viewerInfo(understoodServerTypes: [])) }

    static func setEncodings(_ encs: [Int32]) -> [UInt8] {
        var w = Writer()
        w.u8(2); w.u8(0); w.u16(encs.count)
        for e in encs { w.i32(e) }
        return w.bytes
    }

    static func setPixelFormat32() -> [UInt8] {
        // 32 bpp, depth 24, little endian, true colour, max 255, shifts 16/8/0.
        [0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]
    }

    static func updateRequest(incremental: Bool, w: Int, h: Int) -> [UInt8] {
        var b = Writer()
        b.u8(3); b.u8(incremental ? 1 : 0); b.u16(0); b.u16(0); b.u16(w); b.u16(h)
        return b.bytes
    }

    /// AutoFrameBufferUpdate (0x09): `u8 9 || u8 0 || u16 1 || u32 screen || u16 x,y,w,h`.
    static func autoUpdate(w: Int, h: Int, screen: UInt32 = 0xffff_ffff) -> [UInt8] {
        var b = Writer()
        b.u8(9); b.u8(0); b.u16(1); b.u32(screen); b.u16(0); b.u16(0); b.u16(w); b.u16(h)
        return b.bytes
    }

    static func pointer(x: Int, y: Int, buttons: UInt8 = 0) -> [UInt8] {
        var b = Writer()
        b.u8(5); b.u8(buttons); b.u16(x); b.u16(y)
        return b.bytes
    }

    static func key(_ keysym: UInt32, down: Bool) -> [UInt8] {
        var b = Writer()
        b.u8(4); b.u8(down ? 1 : 0); b.u16(0); b.u32(keysym)
        return b.bytes
    }

    /// SetDisplayConfiguration (0x1d) with one non-dynamic descriptor and one mode.
    static func displayConfiguration(width: Int, height: Int, scaledWidth: Int, scaledHeight: Int,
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


/// 16-bit PCM WAV of interleaved Float32 samples.
func wavData(interleaved samples: [Float], sampleRate: Int, channels: Int) -> Data {
    var w = Data()
    func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { w.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { w.append(contentsOf: $0) } }
    let dataBytes = UInt32(samples.count * 2)
    w.append(contentsOf: Array("RIFF".utf8)); le32(36 + dataBytes); w.append(contentsOf: Array("WAVE".utf8))
    w.append(contentsOf: Array("fmt ".utf8)); le32(16); le16(1); le16(UInt16(channels)); le32(UInt32(sampleRate))
    le32(UInt32(sampleRate * channels * 2)); le16(UInt16(channels * 2)); le16(16)
    w.append(contentsOf: Array("data".utf8)); le32(dataBytes)
    for s in samples { le16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
    return w
}
