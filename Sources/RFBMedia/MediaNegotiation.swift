import Foundation
import zlib

// Negotiation of macOS Screen Sharing's media session (High Performance mode). Layouts were measured
// against macOS 27 (see docs/macos-screen-sharing-notes.md); the offer contents are AVConference's,
// copied as observed, most field meanings unknown.

/// Protocol Buffers wire encoding (varint and length-delimited fields only).
struct ProtoWriter {
    var bytes: [UInt8] = []
    mutating func varint(_ v: UInt64) {
        var v = v
        while v >= 0x80 { bytes.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
        bytes.append(UInt8(v))
    }
    mutating func int(_ field: Int, _ v: UInt64) { varint(UInt64(field) << 3); varint(v) }
    mutating func bytes(_ field: Int, _ b: [UInt8]) { varint(UInt64(field) << 3 | 2); varint(UInt64(b.count)); bytes += b }
    mutating func string(_ field: Int, _ s: String) { bytes(field, Array(s.utf8)) }
    mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var w = ProtoWriter(); build(&w); bytes(field, w.bytes)
    }
}

/// Minimal protobuf reader: field number to its values. Never traps on malformed input.
enum ProtoReader {
    enum Value: Equatable {
        case int(UInt64), bytes([UInt8])
        var int: UInt64? { if case .int(let v) = self { return v }; return nil }
        var bytes: [UInt8]? { if case .bytes(let b) = self { return b }; return nil }
    }

    static func fields(_ b: [UInt8]) -> [Int: [Value]] {
        var out: [Int: [Value]] = [:]
        var i = 0
        func varint() -> UInt64? {
            var r: UInt64 = 0, s: UInt64 = 0
            while i < b.count {
                let c = b[i]; i += 1
                r |= UInt64(c & 0x7f) << s; s += 7
                if c < 0x80 { return r }
                if s > 63 { return nil }
            }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { break }
            let f = Int(key >> 3)
            switch key & 7 {
            case 0: guard let v = varint() else { return out }; out[f, default: []].append(.int(v))
            case 2:
                guard let n = varint(), n <= UInt64(b.count - i) else { return out }
                out[f, default: []].append(.bytes(Array(b[i..<(i + Int(n))]))); i += Int(n)
            case 1: i += 8
            case 5: i += 4
            default: return out
            }
        }
        return out
    }
}

func zlibCompress(_ input: [UInt8]) -> [UInt8] {
    var outLen = compressBound(uLong(input.count))
    var out = [UInt8](repeating: 0, count: Int(outLen))
    let rc = compress2(&out, &outLen, input, uLong(input.count), Z_DEFAULT_COMPRESSION)
    precondition(rc == Z_OK)
    return Array(out.prefix(Int(outLen)))
}

func zlibDecompress(_ input: [UInt8], limit: Int = 1 << 20) -> [UInt8]? {
    var capacity = max(1024, input.count * 8)
    while capacity <= limit {
        var out = [UInt8](repeating: 0, count: capacity)
        var len = uLong(capacity)
        let rc = uncompress(&out, &len, input, uLong(input.count))
        if rc == Z_OK { return Array(out.prefix(Int(len))) }
        if rc != Z_BUF_ERROR { return nil }
        capacity *= 4
    }
    return nil
}

/// The AVConference offers the client puts in MediaStreamOptions, built without AVConference: a binary
/// plist `{avcMediaStreamNegotiatorMediaBlob: zlib(protobuf), avcMediaStreamNegotiatorMode,
/// avcMediaStreamOptionCallID, avcMediaStreamOptionRemoteEndpointInfo}`. The values are what macOS 27's
/// AVConference produces for negotiator mode 8 (stereo audio) and mode 1 (screen video); per session
/// only the SSRC, the call ID and the NTP time change.
public enum MediaOffer {
    public static let audioMode = 8
    public static let videoMode = 1

    /// The capability table (protobuf field 9) of every offer.
    static let capabilities: [[UInt64]] = [
        [4074, 0, 16384], [0, 40000000, 12288], [1, 299], [0, 75000000, 524288], [0, 20000000, 98304],
        [0, 60000000, 262144], [16, 4100], [0, 100000000, 1048576], [4, 6500], [0, 6000000, 131072],
    ]

    static func common(_ w: inout ProtoWriter, ntp: UInt64) {
        w.string(6, "Viceroy 1.7.0")
        w.int(8, 0)
        for c in capabilities { w.message(9) { m in for (i, v) in c.enumerated() { m.int(i + 1, v) } } }
        w.int(13, ntp)
        w.int(14, 2)
        w.int(16, 0)
    }

    /// Media blob of the audio offer (AAC-ELD, stereo, 10 ms packets).
    static func audioBlob(ssrc: UInt32, ntp: UInt64) -> [UInt8] {
        var w = ProtoWriter()
        w.int(1, 1); w.int(2, 1)
        w.message(3) { a in a.int(1, UInt64(ssrc)); a.int(2, 0); a.int(3, 0); a.int(4, 7807); a.int(5, 0); a.int(6, 0) }
        common(&w, ntp: ntp)
        return w.bytes
    }

    /// Media blob of the screen video offer (payloads 123 and 100, four tiles). The server needs a video
    /// offer before it accepts audio; this client never receives the video.
    static func videoBlob(ssrc: UInt32, ntp: UInt64) -> [UInt8] {
        func payload(_ m: inout ProtoWriter, pt: UInt64, features: String, flags: UInt64, repeats: Int) {
            m.message(3) { p in
                p.int(1, pt)
                for _ in 0..<repeats {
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
            payload(&v, pt: 123, features: "FLS;MS:-1;LF:-1;LTR;CABAC;POS:0;EOD:1;HTS:2;RR:3;SW:4;", flags: 1, repeats: 2)
            payload(&v, pt: 100, features: "FLS;LF:-1;POS:5;EOD:1;HTS:2;RR:3;POSE:4;SW:0;", flags: 14, repeats: 1)
            v.int(6, 4); v.int(7, 1); v.int(8, 255); v.int(9, 9); v.int(12, 0); v.int(13, 1)
        }
        common(&w, ntp: ntp)
        return w.bytes
    }

    /// Who the offer comes from: device model, media stack version, OS build (protobuf `f1 0, f2 1, f3, f4, f5`).
    public struct Endpoint: Sendable {
        public var model: String
        public var stackVersion: String
        public var osBuild: String
        public init(model: String, stackVersion: String = "2235.63.5.2", osBuild: String) {
            self.model = model; self.stackVersion = stackVersion; self.osBuild = osBuild
        }
        var encoded: [UInt8] {
            var w = ProtoWriter()
            w.int(1, 0); w.int(2, 1); w.string(3, model); w.string(4, stackVersion); w.string(5, osBuild)
            return w.bytes
        }
    }

    static func plist(mode: Int, blob: [UInt8], callID: UUID, endpoint: Endpoint) -> [UInt8] {
        let dict: [String: Any] = [
            "avcMediaStreamNegotiatorMediaBlob": Data(zlibCompress(blob)),
            "avcMediaStreamNegotiatorMode": mode,
            "avcMediaStreamOptionCallID": callID.uuidString,
            "avcMediaStreamOptionRemoteEndpointInfo": Data(endpoint.encoded),
        ]
        // Serializing a dictionary of plist types cannot fail.
        return Array(try! PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0))
    }

    public static func audio(ssrc: UInt32, ntp: UInt64, callID: UUID = UUID(), endpoint: Endpoint) -> [UInt8] {
        plist(mode: audioMode, blob: audioBlob(ssrc: ssrc, ntp: ntp), callID: callID, endpoint: endpoint)
    }

    public static func video(ssrc: UInt32, ntp: UInt64, callID: UUID = UUID(), endpoint: Endpoint) -> [UInt8] {
        plist(mode: videoMode, blob: videoBlob(ssrc: ssrc, ntp: ntp), callID: callID, endpoint: endpoint)
    }

    /// NTP time: seconds since 1900 in the high 32 bits, fraction in the low 32.
    public static func ntp(_ date: Date = Date()) -> UInt64 {
        let t = date.timeIntervalSince1970 + 2_208_988_800
        return UInt64(t) << 32 | UInt64((t - floor(t)) * 4_294_967_296)
    }
}

/// MediaStreamOptions (client message 0x1c), the media offer. Offsets from the type byte:
/// `+0 u8 0x1c, u8 0 | +2 u16 total-4 | +4 u16 version | +6 u32 flags, little endian | +10 u16 audio_len |
/// +12 u16 video1_len | +14 u16 video2_len | +16 u32 0 | +20 16-byte session UUID | +36 audio key
/// viewer->server | +82 audio key server->viewer | +128 audio offer | video1 keys and offer`.
public struct MediaStreamOptions: Sendable {
    public static let messageType: UInt8 = 0x1c
    public var version: UInt16 = 2
    public var flags: UInt32 = 0
    public var sessionID: UUID
    public var audioKeys: (toServer: [UInt8], toViewer: [UInt8])
    public var audioOffer: [UInt8]
    public var videoKeys: (toServer: [UInt8], toViewer: [UInt8])
    public var videoOffer: [UInt8]

    public init(sessionID: UUID, audioKeys: (toServer: [UInt8], toViewer: [UInt8]), audioOffer: [UInt8],
                videoKeys: (toServer: [UInt8], toViewer: [UInt8]), videoOffer: [UInt8]) {
        self.sessionID = sessionID
        self.audioKeys = audioKeys
        self.audioOffer = audioOffer
        self.videoKeys = videoKeys
        self.videoOffer = videoOffer
    }

    public func encoded() -> [UInt8] {
        var b: [UInt8] = [Self.messageType, 0, 0, 0]
        func u16(_ v: Int) { b += [UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
        u16(Int(version))
        b += [UInt8(flags & 0xff), UInt8(flags >> 8 & 0xff), UInt8(flags >> 16 & 0xff), UInt8(flags >> 24)]
        u16(audioOffer.count); u16(videoOffer.count); u16(0)
        b += [0, 0, 0, 0]
        let u = sessionID.uuid
        b += [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15]
        b += audioKeys.toServer + audioKeys.toViewer + audioOffer
        b += videoKeys.toServer + videoKeys.toViewer + videoOffer
        let size = b.count - 4
        b[2] = UInt8(size >> 8 & 0xff); b[3] = UInt8(size & 0xff)
        return b
    }
}

/// What the server sends in a FramebufferUpdate rectangle with encoding 1010, after the rectangle's
/// u16 length: a u16 version, then
/// - 1: announcement that media is available (`... +8 u16 base UDP port`), sent after SetEncodings;
/// - 2: the answer, `u16 2 || u32 0 || u16 audio_len || u16 video1_len || u16 video2_len || u32 0 || answers`
///   (18-byte header);
/// - 3: an error, `u16 || u32 0 || u16 0 || u16 errorType || u32 subCode`.
public enum MediaMessage: Equatable, Sendable {
    case announcement(basePort: UInt16)
    case answer(audio: [UInt8], video1: [UInt8], video2: [UInt8])
    case error(type: UInt16, subCode: UInt32)
    case unknown(version: UInt16)

    public static let encoding: Int32 = 1010

    public static func parse(_ p: [UInt8]) -> MediaMessage? {
        func u16(_ o: Int) -> Int? { o + 2 <= p.count ? Int(p[o]) << 8 | Int(p[o + 1]) : nil }
        func u32(_ o: Int) -> UInt32? { o + 4 <= p.count ? p[o..<(o + 4)].reduce(0) { $0 << 8 | UInt32($1) } : nil }
        guard let version = u16(0) else { return nil }
        switch version {
        case 1:
            guard let port = u16(8) else { return nil }
            return .announcement(basePort: UInt16(port))
        case 2:
            guard let a = u16(8), let v1 = u16(10), let v2 = u16(12), 18 + a + v1 + v2 <= p.count else { return nil }
            return .answer(audio: Array(p[18..<(18 + a)]), video1: Array(p[(18 + a)..<(18 + a + v1)]),
                           video2: Array(p[(18 + a + v1)..<(18 + a + v1 + v2)]))
        case 3:
            guard let t = u16(10), let s = u32(12) else { return nil }
            return .error(type: UInt16(t), subCode: s)
        default:
            return .unknown(version: UInt16(version))
        }
    }

    /// Codec settings of an audio answer (protobuf message 3 of its media blob): field number to value.
    /// Only for logging; the client does not depend on them.
    public static func audioSettings(_ answer: [UInt8]) -> [Int: UInt64]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(answer), format: nil) as? [String: Any],
              let blob = plist["avcMediaStreamNegotiatorMediaBlob"] as? Data,
              let raw = zlibDecompress(Array(blob)),
              let f3 = ProtoReader.fields(raw)[3]?.first?.bytes else { return nil }
        var out: [Int: UInt64] = [:]
        for (k, vs) in ProtoReader.fields(f3) { if let v = vs.first?.int { out[k] = v } }
        return out
    }
}
