import Foundation
import Testing
@testable import HPCore

// RFC 5054 Appendix B (SHA-1, 1024-bit group): checks the SRP-6a arithmetic and the k/u/x formulas.
@Test func rfc5054Vector() throws {
    let N = hexBytes("""
    EEAF0AB9ADB38DD69C33F80AFA8FC5E86072618775FF3C0B9EA2314C9C256576D674DF7496EA81D3383B4813D692C6E0\
    E0D5D8E250B98BE48E495C1D6089DAD15DC7D7B46154D6B6CE8EF4AD69B15D4982559B297BCF1885C529F566660E57EC\
    68EDBC3C05726CC02FD4CBF4976EAA9AFD5138FE8376435B9FC61D2FC0EB06E3
    """)
    let srp = try SRPClient(hash: .sha1, N: N, g: [2])
    #expect(hexString(srp.k) == "7556aa045aef2cdd07abaf0f665c3e818913186f")
    let salt = hexBytes("BEB25379D1A8581EB5A727673A2441EE")
    let x = srp.x(identity: Array("alice".utf8), password: Array("password123".utf8), salt: salt)
    #expect(hexString(x) == "94b7555aabe9127cc58ccf4993db6cf84d16c124")
    #expect(hexString(srp.verifier(x: x)) == """
    7e273de8696ffc4f4e337d05b4b375beb0dde1569e8fa00a9886d8129bada1f1822223ca1a605b530e379ba4729fdc59\
    f105b4787e5186f5c671085a1447b52a48cf1970b4fb6f8400bbf4cebfbb168152e08ab5ea53d15c1aff87b2b9da6e04\
    e058ad51cc72bfc9033b564e26480d78e955a5e29e7ab245db2be315e2099afb
    """)
    let a = hexBytes("60975527035CF2AD1989806F0407210BC81EDC04E2762A56AFD529DDDA2D4393")
    let B = hexBytes("""
    BD0C61512C692C0CB6D041FA01BB152D4916A1E77AF46AE105393011BAF38964DC46A0670DD125B95A981652236F99D9\
    B681CBF87837EC996C6DA04453728610D0C6DDB58B318885D7D82C7F8DEB75CE7BD4FBAA37089E6F9C6059F388838E7A\
    00030B331EB76840910440B1B27AAEAEEB4012B7D7665238A8E3FB004B117B58
    """)
    let s = try srp.session(identity: Array("alice".utf8), password: Array("password123".utf8), salt: salt, B: B, a: a)
    #expect(hexString(s.A) == """
    61d5e490f6f1b79547b0704c436f523dd0e560f0c64115bb72557ec44352e8903211c04692272d8b2d1a5358a2cf1b6e\
    0bfcf99f921530ec8e39356179eae45e42ba92aeaced825171e1e8b9af6d9c03e1327f44be087ef06530e69f66615261\
    eef54073ca11cf5858f0edfdfe15efeab349ef5d76988a3672fac47b0769447b
    """)
    #expect(hexString(s.S) == """
    b0dc82babcf30674ae450c0287745e7990a3381f63b387aaf271a10d233861e359b48220f7c4693c9ae12b0a6f67809f\
    0876e2d013800d6c41bb59b6d5979b5c00a172b4a2a5903a0bdcaf8a709585eb2afafa8f3499b200210dcc1f10eb3394\
    3cd67fc88a2f39a4be5bec4ec0a3212dc346d7e474b29ede8a469ffeca686e5a
    """)
}

@Test func bigNumReduceAndMul() throws {
    let f = try #require(MontgomeryField(modulus: [0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0d]))  // 2^64 + 13
    // (2^64 + 12)^2 mod (2^64 + 13) = 1
    let a = BigNum.limbs([0x01, 0, 0, 0, 0, 0, 0, 0, 0x0c])
    #expect(BigNum.minimalBytes(f.mulMod(a, a)) == [1])
    #expect(BigNum.minimalBytes(f.reduce(BigNum.mul(a, a))) == [1])
    #expect(BigNum.minimalBytes(f.subMod([3], [5])) == BigNum.minimalBytes(BigNum.limbs([0x01, 0, 0, 0, 0, 0, 0, 0, 0x0b])))
}

// Oracle: the server side of corecrypto's SRP (libcorecrypto, what screensharingd links) accepts our
// M1 and returns the M2 we expect, with the parameters macOS uses: 4096-bit group, SHA-512, empty
// identity, PBKDF2-derived password. The verifier is made the way the local directory makes it
// (ccsrp_generate_verifier with username "" and the 128-byte PBKDF2 output).
@Test func corecryptoServerAcceptsOurProof() throws {
    let cc = try #require(CoreCryptoSRP())
    let salt = (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) }
    let derived = pbkdf2SHA512(password: Array("example password".utf8), salt: salt, iterations: 1000, length: 128)
    let server = try cc.server(password: derived, salt: salt)
    let srp = try SRPClient(hash: .sha512, N: SRPClient.rfc5054_4096, g: [5])
    let a = (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) }
    let s = try srp.session(identity: [], password: derived, salt: salt, B: server.B, a: a)
    let m2 = try #require(cc.verify(server: server, A: s.A, M1: s.M1, salt: salt))
    #expect(m2 == s.expectedM2)
    #expect(cc.sessionKey(server) == s.K)
}
