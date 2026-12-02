import Foundation
import CommonCrypto
import Security
import RFBBase

/// macOS's Mac account login (security type 33, RSA1 authtype 1) as the server checks it, and the
/// AES key it yields, which seeds the encrypted session. Wire format as in `AppleRSASecurityHandler`:
/// the selection byte and a 14-byte key request; the server's RSA public key; the client's
/// AES-128-ECB(key, user[64] ‖ pass[64]) and the AES key encrypted with RSA; then an acknowledgement
/// and the result. The RSA key pair is made once per process.
public enum MockAppleRSAAuth {
    static let keyRequest: [UInt8] = [0, 0, 0, 10, 1, 0] + Array("RSA1".utf8) + [0, 0, 0, 0]

    struct KeyPair: @unchecked Sendable {
        let privateKey: SecKey
        let spki: [UInt8]
    }

    static let keyPair: KeyPair? = {
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        var error: Unmanaged<CFError>?
        guard let priv = SecKeyCreateRandomKey(attrs as CFDictionary, &error), let pub = SecKeyCopyPublicKey(priv),
              let pkcs1 = SecKeyCopyExternalRepresentation(pub, &error) as Data? else { return nil }
        func tlv(_ tag: UInt8, _ v: [UInt8]) -> [UInt8] {
            let n = v.count
            let len: [UInt8] = n < 0x80 ? [UInt8(n)] : n < 0x100 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 0xff)]
            return [tag] + len + v
        }
        let alg = tlv(0x30, tlv(0x06, [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]) + [0x05, 0x00])
        return KeyPair(privateKey: priv, spki: tlv(0x30, alg + tlv(0x03, [0] + Array(pkcs1))))
    }()

    /// The SHA-256 of the key's SPKI in lowercase hex: the fingerprint a client pins for this process's
    /// type 33 server (as `AppleRSASecurityHandler.sha256Fingerprint`).
    public static var hostKeySHA256: String? {
        guard let spki = keyPair?.spki else { return nil }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        spki.withUnsafeBufferPointer { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &digest) }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The key packet after the request: `u32 length || 00 01 || u32 key length || SPKI || 00`.
    static func keyPacket(_ spki: [UInt8]) -> Data {
        var body = ByteBuilder()
        body.u8(0); body.u8(1); body.u32(UInt32(spki.count)); body.bytes(spki); body.u8(0)
        var b = ByteBuilder()
        b.u32(UInt32(body.data.count)); b.bytes(body.data)
        return b.data
    }

    /// Checks the client's credential packet (the bytes after its u32 length). Returns the AES key when
    /// the user name and password match, nil otherwise.
    static func check(_ packet: [UInt8], privateKey: SecKey, username: String, password: String) -> [UInt8]? {
        guard packet.count == 8 + 128 + 2 + 256, Array(packet[0..<8]) == [1, 0] + Array("RSA1".utf8) + [0, 1] else { return nil }
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateDecryptedData(privateKey, .rsaEncryptionPKCS1, Data(packet[138...]) as CFData, &error) as Data?,
              key.count == 16 else { return nil }
        let aes = [UInt8](key)
        var plain = [UInt8](repeating: 0, count: 128)
        var moved = 0
        let cipher = Array(packet[8..<136])
        guard CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), aes, 16, nil,
                      cipher, 128, &plain, 128, &moved) == kCCSuccess else { return nil }
        func field(_ s: ArraySlice<UInt8>) -> String { String(decoding: s.prefix { $0 != 0 }, as: UTF8.self) }
        return field(plain[0..<64]) == username && field(plain[64..<128]) == password ? aes : nil
    }
}
