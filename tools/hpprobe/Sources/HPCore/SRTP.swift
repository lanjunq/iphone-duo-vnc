import Foundation
import CommonCrypto
import CryptoKit

public enum SRTPError: Error, Equatable {
    case short
    case authentication
    case replay
}

/// SRTP / SRTCP with AES-256 counter mode and HMAC-SHA1-80 (RFC 3711 with the AES-256 key
/// derivation of RFC 6188), key derivation rate 0. The master key blob is 32 bytes of key followed
/// by 14 bytes of salt.
public struct SRTPKeys {
    public let rtpKey: [UInt8], rtpAuth: [UInt8], rtpSalt: [UInt8]
    public let rtcpKey: [UInt8], rtcpAuth: [UInt8], rtcpSalt: [UInt8]

    public init(masterBlob: [UInt8]) {
        precondition(masterBlob.count == 46)
        self.init(masterKey: Array(masterBlob[0..<32]), masterSalt: Array(masterBlob[32..<46]))
    }

    public init(masterKey: [UInt8], masterSalt: [UInt8]) {
        func derive(_ label: UInt8, _ n: Int) -> [UInt8] {
            var x = masterSalt
            x[7] ^= label
            return aesCTRKeystream(key: masterKey, iv: x + [0, 0], length: n)
        }
        rtpKey = derive(0, 32); rtpAuth = derive(1, 20); rtpSalt = derive(2, 14)
        rtcpKey = derive(3, 32); rtcpAuth = derive(4, 20); rtcpSalt = derive(5, 14)
    }
}

/// AES-256 counter mode keystream: blocks AES(iv + i) for i = 0, 1, ... (iv's low 16 bits count).
public func aesCTRKeystream(key: [UInt8], iv: [UInt8], length: Int) -> [UInt8] {
    var counterBlocks = [UInt8]()
    counterBlocks.reserveCapacity((length + 15) / 16 * 16)
    var block = iv
    for _ in 0..<((length + 15) / 16) {
        counterBlocks += block
        var i = 15
        while i >= 0 { block[i] &+= 1; if block[i] != 0 { break }; i -= 1 }
    }
    let ks = (try? aesECB(counterBlocks, key: key, encrypt: true)) ?? []
    return Array(ks.prefix(length))
}

func hmacSHA1(_ key: [UInt8], _ parts: [UInt8]...) -> [UInt8] {
    var h = HMAC<Insecure.SHA1>(key: SymmetricKey(data: key))
    for p in parts { h.update(data: p) }
    return Array(h.finalize())
}

public struct RTPHeader {
    public var payloadType: UInt8
    public var marker: Bool
    public var sequence: UInt16
    public var timestamp: UInt32
    public var ssrc: UInt32
    public var headerLength: Int

    public static func parse(_ p: [UInt8]) throws -> RTPHeader {
        guard p.count >= 12, p[0] >> 6 == 2 else { throw SRTPError.short }
        var len = 12 + Int(p[0] & 0x0f) * 4
        if p[0] & 0x10 != 0 {
            guard p.count >= len + 4 else { throw SRTPError.short }
            len += 4 + (Int(p[len + 2]) << 8 | Int(p[len + 3])) * 4
        }
        guard p.count >= len else { throw SRTPError.short }
        return RTPHeader(payloadType: p[1] & 0x7f, marker: p[1] & 0x80 != 0,
                         sequence: UInt16(p[2]) << 8 | UInt16(p[3]),
                         timestamp: UInt32(p[4]) << 24 | UInt32(p[5]) << 16 | UInt32(p[6]) << 8 | UInt32(p[7]),
                         ssrc: UInt32(p[8]) << 24 | UInt32(p[9]) << 16 | UInt32(p[10]) << 8 | UInt32(p[11]),
                         headerLength: len)
    }
}

/// Receiving side of one SRTP session (one key, any number of SSRCs).
public final class SRTPReceiver {
    let keys: SRTPKeys
    struct State { var roc: UInt32; var highest: UInt16 }
    var states: [UInt32: State] = [:]
    public init(keys: SRTPKeys) { self.keys = keys }

    static func iv(salt: [UInt8], ssrc: UInt32, index: UInt64) -> [UInt8] {
        var iv = salt + [0, 0]
        for i in 0..<4 { iv[4 + i] ^= UInt8(truncatingIfNeeded: ssrc >> UInt32(24 - 8 * i)) }
        for i in 0..<6 { iv[8 + i] ^= UInt8(truncatingIfNeeded: index >> UInt64(40 - 8 * i)) }
        return iv
    }

    /// Verifies and decrypts an SRTP packet; returns the header and the clear payload.
    public func unprotectRTP(_ packet: [UInt8]) throws -> (RTPHeader, [UInt8]) {
        guard packet.count >= 12 + 10 else { throw SRTPError.short }
        let body = Array(packet.dropLast(10))
        let tag = Array(packet.suffix(10))
        let h = try RTPHeader.parse(body)
        // RFC 3711 3.3.1 index guess.
        let st = states[h.ssrc]
        var roc = st?.roc ?? 0
        if let st {
            let s = Int(h.sequence), sl = Int(st.highest)
            if sl < 32768 { if s - sl > 32768 { roc = st.roc &- 1 } }
            else if sl - 32768 > s { roc = st.roc &+ 1 }
        }
        let rocBytes: [UInt8] = [UInt8(roc >> 24), UInt8(roc >> 16 & 0xff), UInt8(roc >> 8 & 0xff), UInt8(roc & 0xff)]
        guard Array(hmacSHA1(keys.rtpAuth, body, rocBytes).prefix(10)) == tag else { throw SRTPError.authentication }
        let index = UInt64(roc) << 16 | UInt64(h.sequence)
        let payload = Array(body[h.headerLength...])
        let ks = aesCTRKeystream(key: keys.rtpKey, iv: Self.iv(salt: keys.rtpSalt, ssrc: h.ssrc, index: index), length: payload.count)
        let clear = zip(payload, ks).map { $0 ^ $1 }
        if let st {
            let newIndex = index, oldIndex = UInt64(st.roc) << 16 | UInt64(st.highest)
            if newIndex > oldIndex { states[h.ssrc] = State(roc: roc, highest: h.sequence) }
        } else {
            states[h.ssrc] = State(roc: roc, highest: h.sequence)
        }
        return (h, clear)
    }

    /// Verifies and decrypts an SRTCP packet; returns the clear compound packet (trailer removed).
    public func unprotectRTCP(_ packet: [UInt8]) throws -> [UInt8] {
        guard packet.count >= 8 + 4 + 10 else { throw SRTPError.short }
        let authPart = Array(packet.dropLast(10))
        let tag = Array(packet.suffix(10))
        guard Array(hmacSHA1(keys.rtcpAuth, authPart).prefix(10)) == tag else { throw SRTPError.authentication }
        let e = authPart.suffix(4)
        let word = e.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let encrypted = word & 0x8000_0000 != 0
        let index = UInt64(word & 0x7fff_ffff)
        var body = Array(authPart.dropLast(4))
        if encrypted {
            let ssrc = UInt32(body[4]) << 24 | UInt32(body[5]) << 16 | UInt32(body[6]) << 8 | UInt32(body[7])
            let ks = aesCTRKeystream(key: keys.rtcpKey, iv: Self.iv(salt: keys.rtcpSalt, ssrc: ssrc, index: index), length: body.count - 8)
            for i in 8..<body.count { body[i] ^= ks[i - 8] }
        }
        return body
    }
}

/// Sending side (used by tests and for RTCP receiver reports).
public final class SRTPSender {
    let keys: SRTPKeys
    public var roc: UInt32 = 0
    public var rtcpIndex: UInt32 = 0
    public init(keys: SRTPKeys) { self.keys = keys }

    public func protectRTP(_ packet: [UInt8]) throws -> [UInt8] {
        let h = try RTPHeader.parse(packet)
        let index = UInt64(roc) << 16 | UInt64(h.sequence)
        var out = packet
        let ks = aesCTRKeystream(key: keys.rtpKey, iv: SRTPReceiver.iv(salt: keys.rtpSalt, ssrc: h.ssrc, index: index),
                                 length: packet.count - h.headerLength)
        for i in h.headerLength..<out.count { out[i] ^= ks[i - h.headerLength] }
        let rocBytes: [UInt8] = [UInt8(roc >> 24), UInt8(roc >> 16 & 0xff), UInt8(roc >> 8 & 0xff), UInt8(roc & 0xff)]
        return out + hmacSHA1(keys.rtpAuth, out, rocBytes).prefix(10)
    }

    public func protectRTCP(_ packet: [UInt8]) -> [UInt8] {
        var out = packet
        let ssrc = UInt32(out[4]) << 24 | UInt32(out[5]) << 16 | UInt32(out[6]) << 8 | UInt32(out[7])
        let ks = aesCTRKeystream(key: keys.rtcpKey, iv: SRTPReceiver.iv(salt: keys.rtcpSalt, ssrc: ssrc, index: UInt64(rtcpIndex)),
                                 length: out.count - 8)
        for i in 8..<out.count { out[i] ^= ks[i - 8] }
        let word = 0x8000_0000 | rtcpIndex
        rtcpIndex = (rtcpIndex + 1) & 0x7fff_ffff
        out += [UInt8(word >> 24), UInt8(word >> 16 & 0xff), UInt8(word >> 8 & 0xff), UInt8(word & 0xff)]
        return out + hmacSHA1(keys.rtcpAuth, out).prefix(10)
    }
}
