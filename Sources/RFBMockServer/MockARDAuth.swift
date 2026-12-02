import Foundation
import CommonCrypto
import CryptoKit
import RFBBase

/// Apple Remote Desktop login (security type 30) as the server checks it, so a client's Mac account
/// login can be exercised against the mock. Wire format as in `ARDSecurityHandler` (client side):
/// the server sends generator, key length, prime and its public value; the client answers with
/// AES-128-ECB(MD5(shared secret), user[64] ‖ pass[64]) followed by its public value.
///
/// For tests only: the Diffie-Hellman group is deliberately tiny (a 64-bit prime) and provides no
/// security at all. It exists so the client's real type-30 login can be exercised against the mock
/// (loopback `rfbmock`, in-process tests); the point is the message flow and the credential check.
public enum MockARDAuth {
    /// 2^64 - 59, the largest 64-bit prime.
    static let prime: UInt64 = 0xFFFF_FFFF_FFFF_FFC5
    static let generator: UInt16 = 2
    static let keyLength: Int = 8
    static let fieldSize: Int = 64

    /// A fresh private exponent in [2, p - 2].
    static func randomPrivateKey() -> UInt64 {
        var rng = SystemRandomNumberGenerator()
        return UInt64.random(in: 2...(prime - 2), using: &rng)
    }

    /// The server's greeting after the selection byte: generator, key length, prime, public value.
    static func greeting(privateKey: UInt64) -> Data {
        var b = ByteBuilder()
        b.u16(generator)
        b.u16(UInt16(keyLength))
        b.bytes(bigEndian(prime))
        b.bytes(bigEndian(power(UInt64(generator), privateKey)))
        return b.data
    }

    /// Checks the client's 128-byte ciphertext against `username` / `password`, given the client's
    /// public value and the server's private exponent.
    static func check(cipher: [UInt8], clientPublic: [UInt8], privateKey: UInt64,
                      username: String, password: String) throws -> Bool {
        guard cipher.count == 2 * fieldSize, clientPublic.count == keyLength else { return false }
        let publicValue: UInt64 = clientPublic.reduce(0) { ($0 << 8) | UInt64($1) }
        guard publicValue > 1, publicValue < prime - 1 else { return false }
        let key: [UInt8] = Array(Insecure.MD5.hash(data: bigEndian(power(publicValue, privateKey))))
        let plain: [UInt8] = try aes128ECBDecrypt(cipher, key: key)
        let user: [UInt8] = cString(plain[0..<fieldSize])
        let pass: [UInt8] = cString(plain[fieldSize..<(2 * fieldSize)])
        return MockVNCAuth.constantTimeEqual(user, Array(username.utf8))
            && MockVNCAuth.constantTimeEqual(pass, Array(password.utf8))
    }

    /// base^exponent mod p, square and multiply.
    static func power(_ base: UInt64, _ exponent: UInt64) -> UInt64 {
        var result: UInt64 = 1
        var b: UInt64 = base % prime
        var e: UInt64 = exponent
        while e > 0 {
            if e & 1 == 1 { result = multiply(result, b) }
            b = multiply(b, b)
            e >>= 1
        }
        return result
    }

    static func multiply(_ a: UInt64, _ b: UInt64) -> UInt64 {
        prime.dividingFullWidth(a.multipliedFullWidth(by: b)).remainder
    }

    static func bigEndian(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) }
    }

    /// The bytes before the first NUL.
    static func cString(_ field: ArraySlice<UInt8>) -> [UInt8] {
        Array(field.prefix { $0 != 0 })
    }

    static func aes128ECBDecrypt(_ data: [UInt8], key: [UInt8]) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: data.count)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                             key, key.count, nil, data, data.count, &out, out.count, &moved)
        guard status == CCCryptorStatus(kCCSuccess), moved == data.count else {
            throw RFBError.cryptoFailed("CCCrypt AES failed (\(status))")
        }
        return out
    }
}
