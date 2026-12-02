import Foundation
import CryptoKit
import CommonCrypto

public enum SRPHash: Sendable {
    case sha1, sha512
    public func callAsFunction(_ parts: [UInt8]...) -> [UInt8] {
        var data = [UInt8]()
        for p in parts { data += p }
        switch self {
        case .sha1: return Array(Insecure.SHA1.hash(data: data))
        case .sha512: return Array(SHA512.hash(data: data))
        }
    }
    public var length: Int { self == .sha1 ? 20 : 64 }
}

public enum SRPError: Error, Equatable {
    case badParameters(String)
    case badServerKey
    case serverProofMismatch
}

/// Client side of SRP-6a as RFC 5054 defines it (k = H(N | PAD(g)), u = H(PAD(A) | PAD(B)),
/// x = H(s | H(I | ":" | P))), with the session key and proofs of the RFC 2945 family:
/// K = H(S), M1 = H(H(N) xor H(PAD(g)) | H(I) | s | A | B | K), M2 = H(A | M1 | K). The padded g in M1
/// is what corecrypto (the library screensharingd uses) does; checked against it in the tests.
/// macOS Screen Sharing uses it with the RFC 5054 4096-bit group, g = 5, SHA-512, an empty identity
/// and the password replaced by PBKDF2-HMAC-SHA512(password, salt, iterations, 128 bytes).
public struct SRPClient {
    public let hash: SRPHash
    public let N: [UInt8]
    public let g: [UInt8]
    let field: MontgomeryField

    public init(hash: SRPHash, N: [UInt8], g: [UInt8]) throws {
        guard let f = MontgomeryField(modulus: N) else { throw SRPError.badParameters("modulus") }
        self.hash = hash
        self.N = Array(N.drop(while: { $0 == 0 }))
        self.g = Array(g.drop(while: { $0 == 0 }))
        field = f
    }

    var width: Int { N.count }
    func pad(_ x: [UInt8]) -> [UInt8] {
        let x = Array(x.drop(while: { $0 == 0 }))
        return [UInt8](repeating: 0, count: max(0, width - x.count)) + x
    }
    func num(_ x: [UInt8]) -> [UInt64] { BigNum.limbs(x) }
    func out(_ x: [UInt64]) -> [UInt8] { BigNum.bytes(x, width: width)! }

    public var k: [UInt8] { hash(N, pad(g)) }

    public func x(identity: [UInt8], password: [UInt8], salt: [UInt8]) -> [UInt8] {
        hash(salt, hash(identity, Array(":".utf8), password))
    }

    public func verifier(x: [UInt8]) -> [UInt8] { out(field.pow(num(g), num(x))) }

    /// A = g^a mod N, padded to the modulus width.
    public func publicKey(a: [UInt8]) -> [UInt8] { out(field.pow(num(g), num(a))) }

    public struct Session {
        public let A: [UInt8]
        public let S: [UInt8]
        public let K: [UInt8]
        public let M1: [UInt8]
        public let expectedM2: [UInt8]
    }

    /// Computes the client's view of the session for the server's B and the client secret a.
    public func session(identity: [UInt8], password: [UInt8], salt: [UInt8], B: [UInt8], a: [UInt8]) throws -> Session {
        let Bn = num(B)
        guard !BigNum.isZero(field.reduce(Bn)) else { throw SRPError.badServerKey }
        let A = publicKey(a: a)
        let u = hash(pad(A), pad(B))
        guard !BigNum.isZero(num(u)) else { throw SRPError.badServerKey }
        let xv = x(identity: identity, password: password, salt: salt)
        let gx = field.pow(num(g), num(xv))
        let kgx = field.mulMod(field.reduce(num(k)), gx)
        let base = field.subMod(field.reduce(Bn), kgx)
        let exponent = BigNum.add(num(a), BigNum.mul(num(u), num(xv)))
        let S = out(field.pow(base, exponent))
        let K = hash(S)
        let hN = hash(N), hg = hash(pad(g))  // corecrypto hashes g padded to the modulus width
        let xorNg = zip(hN, hg).map { $0 ^ $1 }
        let M1 = hash(xorNg, hash(identity), salt, A, pad(B), K)
        let M2 = hash(A, M1, K)
        return Session(A: A, S: S, K: K, M1: M1, expectedM2: M2)
    }

    /// The RFC 5054 4096-bit group (also RFC 3526 group 16).
    public static let rfc5054_4096: [UInt8] = hexBytes("""
    FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD\
    EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED\
    EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F\
    83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B\
    E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510\
    15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7\
    ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C\
    BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A92108011A723C12A787E6D7\
    88719A10BDBA5B2699C327186AF4E23C1A946834B6150BDA2583E9CA2AD44CE8DBBBC2DB04DE8EF92E8EFC141FBECAA6\
    287C59474E6BC05D99B2964FA090C3A2233BA186515BE7ED1F612970CEE2D7AFB81BDD762170481CD0069127D5B05AA9\
    93B4EA988D8FDDC186FFB7DC90A6C08F4DF435C934063199FFFFFFFFFFFFFFFF
    """)
}

/// PBKDF2-HMAC-SHA512 via CommonCrypto.
public func pbkdf2SHA512(password: [UInt8], salt: [UInt8], iterations: UInt32, length: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: length)
    let status = password.withUnsafeBufferPointer { p in
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                             password.count, salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512),
                             iterations, &out, length)
    }
    precondition(status == kCCSuccess)
    return out
}

/// The first wrap key after an SRP login: the first 16 bytes of SHA-256 over the SRP session key K.
public func initialWrapKey(sessionKey K: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: K).prefix(16)) }

/// AES-128-ECB (the legacy type 33 login packs the credentials with it).
public func aesECB(_ input: [UInt8], key: [UInt8], encrypt: Bool) throws -> [UInt8] {
    var out = [UInt8](repeating: 0, count: input.count)
    var moved = 0
    let st = CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                     key, key.count, nil, input, input.count, &out, out.count, &moved)
    guard st == kCCSuccess else { throw SRPError.badParameters("AES-ECB \(st)") }
    return out
}

public func hexBytes(_ s: String) -> [UInt8] {
    let clean = s.filter { $0.isHexDigit }
    var out = [UInt8]()
    var it = clean.makeIterator()
    while let a = it.next(), let b = it.next() { out.append(UInt8(String([a, b]), radix: 16)!) }
    return out
}

public func hexString(_ b: some Sequence<UInt8>) -> String { b.map { String(format: "%02x", $0) }.joined() }
