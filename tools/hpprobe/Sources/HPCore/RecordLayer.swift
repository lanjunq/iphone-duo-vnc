import Foundation
import CommonCrypto
import CryptoKit

public enum RecordError: Error, Equatable {
    case badLength(Int)
    case integrity(seq: UInt32)
    case crypto(Int32)
}

/// One direction of the AES-128-CBC record layer macOS Screen Sharing uses after login.
///
/// Wire form: `u16 ciphertext_len || ciphertext`. Plaintext: `u16 body_len || body || filler ||
/// SHA-1(u32 seq || everything before the digest)`, padded with filler to a 16-byte multiple.
/// The CBC chain runs across records (one cipher context per direction) and the sequence number
/// counts records from 0.
public final class RecordCipher {
    private var cryptor: CCCryptorRef?
    public private(set) var sequence: UInt32 = 0
    let encrypt: Bool

    public init(key: [UInt8], iv: [UInt8], encrypt: Bool) throws {
        self.encrypt = encrypt
        try rekey(key: key, iv: iv)
    }

    deinit { if let c = cryptor { CCCryptorRelease(c) } }

    /// Installs a new key and IV; the sequence number keeps counting.
    public func rekey(key: [UInt8], iv: [UInt8]) throws {
        if let c = cryptor { CCCryptorRelease(c) }
        var ref: CCCryptorRef?
        let st = CCCryptorCreate(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0,
                                 key, key.count, iv, &ref)
        guard st == kCCSuccess, let ref else { throw RecordError.crypto(st) }
        cryptor = ref
    }

    private func run(_ input: [UInt8]) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let st = CCCryptorUpdate(cryptor, input, input.count, &out, out.count, &moved)
        guard st == kCCSuccess, moved == input.count else { throw RecordError.crypto(st) }
        return out
    }

    static func digest(seq: UInt32, _ data: [UInt8]) -> [UInt8] {
        var h = Insecure.SHA1()
        h.update(data: [UInt8(seq >> 24), UInt8(seq >> 16 & 0xff), UInt8(seq >> 8 & 0xff), UInt8(seq & 0xff)])
        h.update(data: data)
        return Array(h.finalize())
    }

    /// Encrypts one message body into one record (with its u16 length prefix).
    public func seal(_ body: [UInt8], filler: [UInt8]? = nil) throws -> [UInt8] {
        precondition(encrypt && body.count <= 0xffff)
        let fillLen = (16 - (2 + body.count + 20) % 16) % 16
        var plain: [UInt8] = [UInt8(body.count >> 8), UInt8(body.count & 0xff)] + body
        plain += filler.map { Array($0.prefix(fillLen)) } ?? [UInt8](repeating: 0, count: fillLen)
        plain += Self.digest(seq: sequence, plain)
        sequence &+= 1
        let ct = try run(plain)
        return [UInt8(ct.count >> 8), UInt8(ct.count & 0xff)] + ct
    }

    /// Decrypts one record's ciphertext (without the u16 prefix) and returns its body.
    public func open(_ ciphertext: [UInt8]) throws -> [UInt8] {
        precondition(!encrypt)
        guard !ciphertext.isEmpty, ciphertext.count % 16 == 0, ciphertext.count >= 32 else {
            throw RecordError.badLength(ciphertext.count)
        }
        let plain = try run(ciphertext)
        let n = plain.count
        guard Array(plain[(n - 20)...]) == Self.digest(seq: sequence, Array(plain[..<(n - 20)])) else {
            throw RecordError.integrity(seq: sequence)
        }
        sequence &+= 1
        let len = Int(plain[0]) << 8 | Int(plain[1])
        guard len <= n - 22 else { throw RecordError.badLength(len) }
        return Array(plain[2..<(2 + len)])
    }
}

/// The rekey payload (encoding 0x44f): `u32 generation || 16B key || 16B iv`, each half
/// AES-128-ECB-encrypted under the current wrap key. The recovered key also becomes the next wrap key.
public func unwrapRekey(_ payload: [UInt8], wrapKey: [UInt8]) throws -> (generation: UInt32, key: [UInt8], iv: [UInt8]) {
    guard payload.count >= 36 else { throw RecordError.badLength(payload.count) }
    let gen = UInt32(payload[0]) << 24 | UInt32(payload[1]) << 16 | UInt32(payload[2]) << 8 | UInt32(payload[3])
    return (gen, try aesECB(Array(payload[4..<20]), key: wrapKey, encrypt: false),
            try aesECB(Array(payload[20..<36]), key: wrapKey, encrypt: false))
}

public func aesECB(_ input: [UInt8], key: [UInt8], encrypt: Bool) throws -> [UInt8] {
    var out = [UInt8](repeating: 0, count: input.count)
    var moved = 0
    let st = CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                     key, key.count, nil, input, input.count, &out, out.count, &moved)
    guard st == kCCSuccess else { throw RecordError.crypto(st) }
    return out
}

/// The initial wrap key after an SRP login: the first 16 bytes of SHA-256 over the SRP session key K.
public func initialWrapKey(sessionKey K: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: K).prefix(16)) }
