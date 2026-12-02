import Foundation
import CommonCrypto
import CryptoKit

public enum SRTPError: Error, Equatable {
    case malformed
    case authentication
    case replayed
}

/// SRTP / SRTCP session keys for AES-256 counter mode with HMAC-SHA1-80 (RFC 3711, with the AES-256
/// key derivation of RFC 6188), key derivation rate 0. macOS Screen Sharing sends each stream's
/// master key as a 46-byte blob: 32 bytes of key, then 14 bytes of salt.
public struct SRTPKeys: Sendable {
    public static let blobLength = 46
    let rtpKey: [UInt8], rtpAuth: [UInt8], rtpSalt: [UInt8]
    let rtcpKey: [UInt8], rtcpAuth: [UInt8], rtcpSalt: [UInt8]

    public init(blob: [UInt8]) {
        precondition(blob.count == Self.blobLength, "SRTP key blob must be 46 bytes")
        self.init(masterKey: Array(blob[0..<32]), masterSalt: Array(blob[32..<46]))
    }

    public init(masterKey: [UInt8], masterSalt: [UInt8]) {
        func derive(_ label: UInt8, _ n: Int) -> [UInt8] {
            var x = masterSalt
            x[7] ^= label
            return aesCounterKeystream(key: masterKey, iv: x + [0, 0], length: n)
        }
        rtpKey = derive(0, 32); rtpAuth = derive(1, 20); rtpSalt = derive(2, 14)
        rtcpKey = derive(3, 32); rtcpAuth = derive(4, 20); rtcpSalt = derive(5, 14)
    }

    /// A fresh random key blob.
    public static func randomBlob() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: blobLength)
        _ = SecRandomCopyBytes(kSecRandomDefault, blobLength, &b)
        return b
    }
}

/// AES counter mode keystream: AES(iv), AES(iv + 1), ... truncated to `length`.
func aesCounterKeystream(key: [UInt8], iv: [UInt8], length: Int) -> [UInt8] {
    guard length > 0 else { return [] }
    let blocks = (length + 15) / 16
    var counters = [UInt8]()
    counters.reserveCapacity(blocks * 16)
    var block = iv
    for _ in 0..<blocks {
        counters += block
        var i = 15
        while i >= 0 { block[i] &+= 1; if block[i] != 0 { break }; i -= 1 }
    }
    var out = [UInt8](repeating: 0, count: counters.count)
    var moved = 0
    let st = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                     key, key.count, nil, counters, counters.count, &out, out.count, &moved)
    precondition(st == kCCSuccess)
    return Array(out.prefix(length))
}

func hmacSHA1(_ key: [UInt8], _ parts: [UInt8]...) -> [UInt8] {
    var h = HMAC<Insecure.SHA1>(key: SymmetricKey(data: key))
    for p in parts { h.update(data: p) }
    return Array(h.finalize())
}

func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }

/// The fixed part of an RTP header.
public struct RTPHeader: Equatable, Sendable {
    public var payloadType: UInt8
    public var marker: Bool
    public var sequence: UInt16
    public var timestamp: UInt32
    public var ssrc: UInt32
    /// Header length including CSRCs and the extension.
    public var length: Int

    public static func parse(_ p: [UInt8]) throws -> RTPHeader {
        guard p.count >= 12, p[0] >> 6 == 2 else { throw SRTPError.malformed }
        var len = 12 + Int(p[0] & 0x0f) * 4
        if p[0] & 0x10 != 0 {
            guard p.count >= len + 4 else { throw SRTPError.malformed }
            len += 4 + (Int(p[len + 2]) << 8 | Int(p[len + 3])) * 4
        }
        guard p.count >= len else { throw SRTPError.malformed }
        return RTPHeader(payloadType: p[1] & 0x7f, marker: p[1] & 0x80 != 0,
                         sequence: UInt16(p[2]) << 8 | UInt16(p[3]),
                         timestamp: UInt32(p[4]) << 24 | UInt32(p[5]) << 16 | UInt32(p[6]) << 8 | UInt32(p[7]),
                         ssrc: UInt32(p[8]) << 24 | UInt32(p[9]) << 16 | UInt32(p[10]) << 8 | UInt32(p[11]),
                         length: len)
    }

    /// RTCP shares the port (rtcp-mux): its second byte is a packet type in 192...223.
    public static func isRTCP(_ p: [UInt8]) -> Bool { p.count >= 2 && (192...223).contains(p[1]) }
}

/// The receiving side of one SRTP session: authenticates and decrypts SRTP and SRTCP packets, with a
/// rollover counter and a 64-packet replay window per SSRC.
public final class SRTPReceiver {
    let keys: SRTPKeys
    private struct State { var roc: UInt32; var highest: UInt16; var window: UInt64 }
    private var states: [UInt32: State] = [:]
    private var rtcpHighest: [UInt32: UInt32] = [:]

    public init(keys: SRTPKeys) { self.keys = keys }

    static func iv(salt: [UInt8], ssrc: UInt32, index: UInt64) -> [UInt8] {
        var iv = salt + [0, 0]
        for i in 0..<4 { iv[4 + i] ^= UInt8(truncatingIfNeeded: ssrc >> UInt32(24 - 8 * i)) }
        for i in 0..<6 { iv[8 + i] ^= UInt8(truncatingIfNeeded: index >> UInt64(40 - 8 * i)) }
        return iv
    }

    /// Returns the header and the clear payload. Throws for a forged, malformed or replayed packet;
    /// the caller drops it and carries on (RFC 3711: never tear the stream down for one packet).
    public func unprotectRTP(_ packet: [UInt8]) throws -> (RTPHeader, [UInt8]) {
        guard packet.count >= 12 + 10 else { throw SRTPError.malformed }
        let body = Array(packet.dropLast(10))
        let h = try RTPHeader.parse(body)
        let st = states[h.ssrc]
        // RFC 3711 3.3.1: guess the rollover counter of this packet.
        var roc = st?.roc ?? 0
        if let st {
            let s = Int(h.sequence), sl = Int(st.highest)
            if sl < 32768 {
                if s - sl > 32768 { roc = st.roc &- 1 }
            } else if sl - 32768 > s {
                roc = st.roc &+ 1
            }
        }
        let index = UInt64(roc) << 16 | UInt64(h.sequence)
        if let st {
            let highestIndex = UInt64(st.roc) << 16 | UInt64(st.highest)
            if index <= highestIndex {
                let delta = highestIndex - index
                if delta >= 64 || st.window & (1 << delta) != 0 { throw SRTPError.replayed }
            }
        }
        guard Array(hmacSHA1(keys.rtpAuth, body, be32(roc)).prefix(10)) == Array(packet.suffix(10)) else {
            throw SRTPError.authentication
        }
        let payload = Array(body[h.length...])
        let ks = aesCounterKeystream(key: keys.rtpKey, iv: Self.iv(salt: keys.rtpSalt, ssrc: h.ssrc, index: index),
                                     length: payload.count)
        var clear = payload
        for i in clear.indices { clear[i] ^= ks[i] }
        if let st {
            let highestIndex = UInt64(st.roc) << 16 | UInt64(st.highest)
            if index > highestIndex {
                let shift = index - highestIndex
                states[h.ssrc] = State(roc: roc, highest: h.sequence, window: shift >= 64 ? 1 : (st.window << shift) | 1)
            } else {
                states[h.ssrc]!.window |= 1 << (highestIndex - index)
            }
        } else {
            states[h.ssrc] = State(roc: roc, highest: h.sequence, window: 1)
        }
        return (h, clear)
    }

    /// Returns the clear compound RTCP packet (SRTCP trailer removed).
    public func unprotectRTCP(_ packet: [UInt8]) throws -> [UInt8] {
        guard packet.count >= 8 + 4 + 10 else { throw SRTPError.malformed }
        let authPart = Array(packet.dropLast(10))
        guard Array(hmacSHA1(keys.rtcpAuth, authPart).prefix(10)) == Array(packet.suffix(10)) else {
            throw SRTPError.authentication
        }
        let word = authPart.suffix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var body = Array(authPart.dropLast(4))
        let ssrc = UInt32(body[4]) << 24 | UInt32(body[5]) << 16 | UInt32(body[6]) << 8 | UInt32(body[7])
        let index = word & 0x7fff_ffff
        if let last = rtcpHighest[ssrc], index <= last { throw SRTPError.replayed }
        rtcpHighest[ssrc] = index
        if word & 0x8000_0000 != 0 {
            let ks = aesCounterKeystream(key: keys.rtcpKey, iv: Self.iv(salt: keys.rtcpSalt, ssrc: ssrc, index: UInt64(index)),
                                         length: body.count - 8)
            for i in 8..<body.count { body[i] ^= ks[i - 8] }
        }
        return body
    }
}

/// The sending side: SRTCP for receiver reports, and SRTP for tests and the mock server.
public final class SRTPSender {
    let keys: SRTPKeys
    public var rolloverCounter: UInt32 = 0
    private var rtcpIndex: UInt32 = 0

    public init(keys: SRTPKeys) { self.keys = keys }

    public func protectRTP(_ packet: [UInt8]) throws -> [UInt8] {
        let h = try RTPHeader.parse(packet)
        let index = UInt64(rolloverCounter) << 16 | UInt64(h.sequence)
        var out = packet
        let ks = aesCounterKeystream(key: keys.rtpKey, iv: SRTPReceiver.iv(salt: keys.rtpSalt, ssrc: h.ssrc, index: index),
                                     length: packet.count - h.length)
        for i in h.length..<out.count { out[i] ^= ks[i - h.length] }
        return out + hmacSHA1(keys.rtpAuth, out, be32(rolloverCounter)).prefix(10)
    }

    /// Encrypts an RTCP compound packet (its first 8 bytes stay clear) and appends the E-flag index and tag.
    public func protectRTCP(_ packet: [UInt8]) -> [UInt8] {
        precondition(packet.count >= 8)
        var out = packet
        let ssrc = UInt32(out[4]) << 24 | UInt32(out[5]) << 16 | UInt32(out[6]) << 8 | UInt32(out[7])
        let ks = aesCounterKeystream(key: keys.rtcpKey, iv: SRTPReceiver.iv(salt: keys.rtcpSalt, ssrc: ssrc, index: UInt64(rtcpIndex)),
                                     length: out.count - 8)
        for i in 8..<out.count { out[i] ^= ks[i - 8] }
        out += be32(0x8000_0000 | rtcpIndex)
        rtcpIndex = (rtcpIndex + 1) & 0x7fff_ffff
        return out + hmacSHA1(keys.rtcpAuth, out).prefix(10)
    }
}
