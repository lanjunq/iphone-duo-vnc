import Foundation
import zlib

/// Protocol Buffers wire encoding (varint and length-delimited fields only).
public struct ProtoWriter {
    public var bytes: [UInt8] = []
    public init() {}
    mutating func varint(_ v: UInt64) {
        var v = v
        while v >= 0x80 { bytes.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
        bytes.append(UInt8(v))
    }
    public mutating func int(_ field: Int, _ v: UInt64) { varint(UInt64(field) << 3); varint(v) }
    public mutating func bytes(_ field: Int, _ b: [UInt8]) { varint(UInt64(field) << 3 | 2); varint(UInt64(b.count)); bytes += b }
    public mutating func string(_ field: Int, _ s: String) { self.bytes(field, Array(s.utf8)) }
    public mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var w = ProtoWriter(); build(&w); self.bytes(field, w.bytes)
    }
}

public func zlibCompress(_ input: [UInt8]) -> [UInt8] {
    var outLen = compressBound(uLong(input.count))
    var out = [UInt8](repeating: 0, count: Int(outLen))
    let rc = compress2(&out, &outLen, input, uLong(input.count), Z_DEFAULT_COMPRESSION)
    precondition(rc == Z_OK)
    return Array(out.prefix(Int(outLen)))
}

/// Builds the AVConference offers that go into MediaStreamOptions (0x1c) without AVConference:
/// a binary plist `{avcMediaStreamNegotiatorMediaBlob: zlib(protobuf), avcMediaStreamNegotiatorMode,
/// avcMediaStreamOptionCallID, avcMediaStreamOptionRemoteEndpointInfo}`. Field values are the ones
/// macOS 27's AVConference produces for negotiator modes 8 (audio) and 1 (screen video); per session
/// only the SSRC, the call ID and the NTP time change. Field meanings are mostly unknown and kept as
/// observed.
public enum MediaOffer {
    /// The capability table (protobuf field 9) AVConference sends in every offer.
    static let capabilities: [[UInt64]] = [
        [4074, 0, 16384], [0, 40000000, 12288], [1, 299], [0, 75000000, 524288], [0, 20000000, 98304],
        [0, 60000000, 262144], [16, 4100], [0, 100000000, 1048576], [4, 6500], [0, 6000000, 131072],
    ]

    static func common(_ w: inout ProtoWriter, ntp: UInt64, minimal: Bool) {
        w.string(6, "Viceroy 1.7.0")
        if minimal { return }
        w.int(8, 0)
        for c in capabilities {
            w.message(9) { m in for (i, v) in c.enumerated() { m.int(i + 1, v) } }
        }
        w.int(13, ntp)
        w.int(14, 2)
        w.int(16, 0)
    }

    /// Audio offer (negotiator mode 8): stereo AAC-ELD, 10 ms packets.
    public static func audioBlob(ssrc: UInt32, ntp: UInt64, minimal: Bool = false) -> [UInt8] {
        var w = ProtoWriter()
        w.int(1, 1); w.int(2, 1)
        w.message(3) { a in
            a.int(1, UInt64(ssrc)); a.int(2, 0); a.int(3, 0); a.int(4, 7807); a.int(5, 0); a.int(6, 0)
        }
        common(&w, ntp: ntp, minimal: minimal)
        return w.bytes
    }

    /// Screen video offer (negotiator mode 1): payload 123 (H.264 feature string) and 100 (HEVC), four tiles.
    public static func videoBlob(ssrc: UInt32, ntp: UInt64, minimal: Bool = false) -> [UInt8] {
        func payload(_ m: inout ProtoWriter, pt: UInt64, features: String, flags: UInt64, doubled: Bool) {
            m.message(3) { p in
                p.int(1, pt)
                for _ in 0..<(doubled ? 2 : 1) {
                    p.message(2) { r in r.int(1, 1); r.int(2, 1); r.int(3, 8134656); r.int(4, 0) }
                    p.message(2) { r in r.int(1, 1); r.int(2, 2); r.int(3, 3940352); r.int(4, 0) }
                }
                p.string(3, features)
                p.int(4, flags)
            }
        }
        var w = ProtoWriter()
        w.int(1, 0); w.int(2, 0)
        w.message(5) { v in
            v.int(1, UInt64(ssrc)); v.int(2, 0)
            payload(&v, pt: 123, features: "FLS;MS:-1;LF:-1;LTR;CABAC;POS:0;EOD:1;HTS:2;RR:3;SW:4;", flags: 1, doubled: true)
            payload(&v, pt: 100, features: "FLS;LF:-1;POS:5;EOD:1;HTS:2;RR:3;POSE:4;SW:0;", flags: 14, doubled: false)
            v.int(6, 4); v.int(7, 1); v.int(8, 255); v.int(9, 9); v.int(12, 0); v.int(13, 1)
        }
        common(&w, ntp: ntp, minimal: minimal)
        return w.bytes
    }

    /// `f1 0, f2 1, f3 model, f4 media stack version, f5 OS build`.
    public static func endpointInfo(model: String, stackVersion: String, osBuild: String) -> [UInt8] {
        var w = ProtoWriter()
        w.int(1, 0); w.int(2, 1); w.string(3, model); w.string(4, stackVersion); w.string(5, osBuild)
        return w.bytes
    }

    /// The offer plist. `endpoint` nil leaves the remote endpoint key out.
    public static func offer(mode: Int, blob: [UInt8], callID: UUID, endpoint: [UInt8]?) throws -> [UInt8] {
        var dict: [String: Any] = [
            "avcMediaStreamNegotiatorMediaBlob": Data(zlibCompress(blob)),
            "avcMediaStreamNegotiatorMode": mode,
            "avcMediaStreamOptionCallID": callID.uuidString,
        ]
        if let endpoint { dict["avcMediaStreamOptionRemoteEndpointInfo"] = Data(endpoint) }
        return Array(try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0))
    }

    /// NTP time (seconds since 1900 in the high 32 bits).
    public static func ntpNow() -> UInt64 {
        let t = Date().timeIntervalSince1970 + 2_208_988_800
        return UInt64(t) << 32 | UInt64((t - floor(t)) * 4_294_967_296)
    }
}

/// The server's answer, carried in a FramebufferUpdate rectangle with encoding 1010 (0x3f2):
/// `u16 payload length` (read by the rectangle parser), then `u16 version (2) || u16 (2) || u32 0 ||
/// u16 audio_len || u16 video1_len || u16 video2_len || u32 0`, then the answers back to back. Version 1
/// of the same rectangle is the media announcement; version 3 an error (`u16 errorType` after the header).
public struct MediaAnswer {
    public var version: Int
    public var audio: [UInt8]
    public var video1: [UInt8]
    public var video2: [UInt8]

    public static func parse(_ p: [UInt8]) throws -> MediaAnswer {
        var r = Reader(p)
        let version = try r.u16()
        _ = try r.u16(); _ = try r.u32()
        let a = try r.u16(), v1 = try r.u16(), v2 = try r.u16()
        _ = try r.u32()
        return MediaAnswer(version: version, audio: try r.take(a), video1: try r.take(v1), video2: try r.take(v2))
    }

    /// Decodes the audio answer's media blob into protobuf fields of message 3 (codec settings).
    public static func audioSettings(_ answer: [UInt8]) -> [Int: UInt64]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(answer), format: nil) as? [String: Any],
              let blob = plist["avcMediaStreamNegotiatorMediaBlob"] as? Data, let raw = zlibDecompress(Array(blob)) else { return nil }
        guard let f3 = ProtoReader.fields(raw)[3]?.first?.bytes else { return nil }
        var out: [Int: UInt64] = [:]
        for (k, vs) in ProtoReader.fields(f3) { if let v = vs.first?.int { out[k] = v } }
        return out
    }
}

public func zlibDecompress(_ input: [UInt8], limit: Int = 1 << 20) -> [UInt8]? {
    var outLen = uLong(max(1024, input.count * 16))
    while Int(outLen) <= limit {
        var out = [UInt8](repeating: 0, count: Int(outLen))
        var len = outLen
        let rc = uncompress(&out, &len, input, uLong(input.count))
        if rc == Z_OK { return Array(out.prefix(Int(len))) }
        if rc != Z_BUF_ERROR { return nil }
        outLen *= 4
    }
    return nil
}

/// Minimal protobuf reader: field number to values (varints or byte strings).
public enum ProtoReader {
    public enum Value { case int(UInt64), bytes([UInt8])
        public var int: UInt64? { if case .int(let v) = self { return v }; return nil }
        public var bytes: [UInt8]? { if case .bytes(let b) = self { return b }; return nil }
    }
    public static func fields(_ b: [UInt8]) -> [Int: [Value]] {
        var out: [Int: [Value]] = [:]
        var i = 0
        func varint() -> UInt64? {
            var r: UInt64 = 0, s: UInt64 = 0
            while i < b.count { let c = b[i]; i += 1; r |= UInt64(c & 0x7f) << s; s += 7; if c < 0x80 { return r }; if s > 63 { return nil } }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { break }
            let f = Int(key >> 3)
            switch key & 7 {
            case 0: guard let v = varint() else { return out }; out[f, default: []].append(.int(v))
            case 2:
                guard let n = varint(), i + Int(n) <= b.count else { return out }
                out[f, default: []].append(.bytes(Array(b[i..<(i + Int(n))]))); i += Int(n)
            case 1: i += 8
            case 5: i += 4
            default: return out
            }
        }
        return out
    }
}
