import Foundation
import Security

/// Big-endian writer.
public struct Writer {
    public var bytes: [UInt8] = []
    public init() {}
    public mutating func u8(_ v: UInt8) { bytes.append(v) }
    public mutating func u16(_ v: Int) { bytes += [UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    public mutating func u32(_ v: UInt32) { bytes += [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    public mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    public mutating func u64(_ v: UInt64) { u32(UInt32(v >> 32)); u32(UInt32(v & 0xffff_ffff)) }
    public mutating func raw(_ b: [UInt8]) { bytes += b }
    public mutating func f64(_ v: Double) { u64(v.bitPattern) }
    public mutating func f32(_ v: Float) { u32(v.bitPattern) }
}

/// Big-endian reader over a byte array.
public struct Reader {
    public let bytes: [UInt8]
    public var offset = 0
    public init(_ b: [UInt8]) { bytes = b }
    public var remaining: Int { bytes.count - offset }
    public struct Short: Error {}
    public mutating func take(_ n: Int) throws -> [UInt8] {
        guard n >= 0, remaining >= n else { throw Short() }
        defer { offset += n }
        return Array(bytes[offset..<(offset + n)])
    }
    public mutating func u8() throws -> UInt8 { try take(1)[0] }
    public mutating func u16() throws -> Int { let b = try take(2); return Int(b[0]) << 8 | Int(b[1]) }
    public mutating func u32() throws -> UInt32 { let b = try take(4); return b.reduce(0) { $0 << 8 | UInt32($1) } }
    public mutating func u64() throws -> UInt64 { let b = try take(8); return b.reduce(0) { $0 << 8 | UInt64($1) } }
}

/// Wire pieces of macOS Screen Sharing's SRP login, security type 33 with RSA1 authtype 2
/// (the username travels RSA-encrypted, then SRP-6a) and type 36 (same SRP, username in clear).
/// Layouts, and the notation for two of them, follow the protocol documents of the iShareScreen project
/// (AGPL-3.0; no code was taken) and were checked against macOS 27 with this probe; see
/// docs/macos-screen-sharing-notes.md, "Encrypted session and sound".
public enum AppleSRPLogin {
    /// RSA key request, written in the same segment as the selection byte 33.
    public static let keyRequest: [UInt8] = [0, 0, 0, 10, 1, 0] + Array("RSA1".utf8) + [0, 0, 0, 0]

    /// `u32 payload_len || u16 0 || u16 username_len || username || u16 0 || u8 0`.
    public static func identity(username: String) -> [UInt8] {
        let u = Array(username.utf8)
        var w = Writer()
        w.u32(UInt32(2 + 2 + u.count + 3))
        w.u16(0); w.u16(u.count); w.raw(u); w.u16(0); w.u8(0)
        return w.bytes
    }

    /// Packet 1: RSA1 envelope, authtype 2, carrying the RSA-encrypted identity in a 640-byte body.
    public static func packet1(rsaCiphertext ct: [UInt8]) -> [UInt8] {
        var body = ct
        body += [UInt8](repeating: 0, count: max(0, 640 - ct.count))
        var w = Writer()
        w.u32(UInt32(2 + 4 + 2 + 2 + body.count))
        w.u16(0x0100); w.raw(Array("RSA1".utf8)); w.u16(2); w.u16(ct.count); w.raw(body)
        return w.bytes
    }

    public struct Challenge {
        public var step: UInt8
        public var control: UInt8
        public var N: [UInt8]
        public var g: [UInt8]
        public var salt: [UInt8]
        public var B: [UInt8]
        public var iterations: UInt64
        public var options: String
    }

    /// Parses the bytes after the challenge's u32 total length. Measured on macOS 27 (1165-byte packet):
    /// a 10-byte header `u32 step (2) || u16 (payload_len + 4) || u32 payload_len`, then
    /// `%c control %m N %m g %o salt %m B %q iterations %s options`.
    public static func parseChallenge(_ b: [UInt8]) throws -> Challenge {
        var r = Reader(b)
        let step = UInt8(truncatingIfNeeded: try r.u32())
        _ = try r.u16()
        let payloadLen = Int(try r.u32())
        guard payloadLen == r.remaining else { throw Reader.Short() }
        let control = try r.u8()
        let N = try r.take(r.u16())
        let g = try r.take(r.u16())
        let salt = try r.take(Int(r.u8()))
        let B = try r.take(r.u16())
        let iterations = try r.u64()
        let options = String(decoding: try r.take(r.u16()), as: UTF8.self)
        return Challenge(step: step, control: control, N: N, g: g, salt: salt, B: B, iterations: iterations, options: options)
    }

    /// Packet 2 (type 33): RSA1 envelope, authtype 2, `u16(inner+4) || u16 0 || u16 inner_len || inner || trailer`,
    /// inner = `%m A || %o M1 || %s options || %o client_random`.
    public static func packet2Inner(A: [UInt8], M1: [UInt8], options: String, clientRandom: [UInt8]) -> [UInt8] {
        var w = Writer()
        w.u16(A.count); w.raw(A)
        w.u8(UInt8(M1.count)); w.raw(M1)
        let o = Array(options.utf8)
        w.u16(o.count); w.raw(o)
        w.u8(UInt8(clientRandom.count)); w.raw(clientRandom)
        return w.bytes
    }

    public static func packet2(inner: [UInt8], trailer: [UInt8]) -> [UInt8] {
        var w = Writer()
        w.u32(UInt32(2 + 4 + 2 + 2 + 2 + 2 + inner.count + trailer.count))
        w.u16(0x0100); w.raw(Array("RSA1".utf8)); w.u16(2)
        w.u16(inner.count + 4); w.u16(0); w.u16(inner.count); w.raw(inner); w.raw(trailer)
        return w.bytes
    }

    public struct Proof { public var M2: [UInt8]; public var serverRandom: [UInt8] }

    /// Parses the bytes after the final proof's u32 total length: the same 10-byte header as the
    /// challenge, then `%o M2 || %o server_random || ...`.
    public static func parseProof(_ b: [UInt8]) throws -> Proof {
        var r = Reader(b)
        _ = try r.u32(); _ = try r.u16(); _ = try r.u32()
        let m2 = try r.take(Int(r.u8()))
        let rnd = try r.take(Int(r.u8()))
        return Proof(M2: m2, serverRandom: rnd)
    }

    /// Extracts the DER SubjectPublicKeyInfo from the key response (bytes after its u32 length):
    /// `00 01 || u32 keyLen || SPKI || trailing`.
    public static func parseKeyPacket(_ p: [UInt8]) throws -> [UInt8] {
        guard p.count >= 6 else { throw Reader.Short() }
        let n = Int(p[2]) << 24 | Int(p[3]) << 16 | Int(p[4]) << 8 | Int(p[5])
        guard n > 0, n <= p.count - 6 else { throw Reader.Short() }
        return Array(p[6..<(6 + n)])
    }

    /// RSA PKCS#1 v1.5 encryption with a DER SubjectPublicKeyInfo (the BIT STRING holds the PKCS#1 key).
    public static func rsaEncrypt(_ plain: [UInt8], spki: [UInt8]) throws -> [UInt8] {
        // Find the BIT STRING (tag 03) inside the outer SEQUENCE after the AlgorithmIdentifier.
        func tlv(_ b: [UInt8], _ i: Int) throws -> (tag: UInt8, start: Int, len: Int) {
            guard i + 1 < b.count else { throw Reader.Short() }
            var j = i + 1
            var len = Int(b[j]); j += 1
            if len & 0x80 != 0 {
                let n = len & 0x7f; len = 0
                for _ in 0..<n { len = len << 8 | Int(b[j]); j += 1 }
            }
            return (b[i], j, len)
        }
        let outer = try tlv(spki, 0)
        let alg = try tlv(spki, outer.start)
        let bits = try tlv(spki, alg.start + alg.len)
        guard bits.tag == 3 else { throw Reader.Short() }
        let pkcs1 = Data(spki[(bits.start + 1)..<(bits.start + bits.len)])
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &err),
              let ct = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, Data(plain) as CFData, &err) as Data? else {
            throw Reader.Short()
        }
        return Array(ct)
    }
}
