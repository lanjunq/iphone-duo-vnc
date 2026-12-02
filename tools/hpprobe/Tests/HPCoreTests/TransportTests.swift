import Foundation
import CommonCrypto
import CryptoKit
import Testing
@testable import HPCore

@Test func recordLayerRoundTripAndLayout() throws {
    let key = (0..<16).map { UInt8($0) }, iv = (0..<16).map { UInt8(0xa0 + $0) }
    let tx = try RecordCipher(key: key, iv: iv, encrypt: true)
    let rx = try RecordCipher(key: key, iv: iv, encrypt: false)
    let bodies: [[UInt8]] = [Msg.setEncodings([16, 6, 0, 1010]), [], Array(repeating: 0x5a, count: 300)]
    var wire: [UInt8] = []
    for b in bodies { wire += try tx.seal(b) }
    // Independent check: one CBC pass over all ciphertexts gives each record's plaintext, and each
    // record's last 20 bytes are SHA-1(u32 seq || the rest).
    var cts: [[UInt8]] = []
    var r = Reader(wire)
    while r.remaining > 0 { cts.append(try r.take(r.u16())) }
    #expect(cts.map(\.count) == [48, 32, 336])
    let all = cts.flatMap { $0 }
    var plain = [UInt8](repeating: 0, count: all.count)
    var moved = 0
    #expect(CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, key, 16, iv, all, all.count, &plain, plain.count, &moved) == kCCSuccess)
    var off = 0
    for (seq, ct) in cts.enumerated() {
        let p = Array(plain[off..<(off + ct.count)]); off += ct.count
        let digest = Array(Insecure.SHA1.hash(data: [0, 0, 0, UInt8(seq)] + p.dropLast(20)))
        #expect(Array(p.suffix(20)) == digest)
        #expect(Int(p[0]) << 8 | Int(p[1]) == bodies[seq].count)
    }
    for (i, ct) in cts.enumerated() { #expect(try rx.open(ct) == bodies[i]) }
}

@Test func recordLayerRejectsTampering() throws {
    let key = [UInt8](repeating: 1, count: 16), iv = [UInt8](repeating: 2, count: 16)
    let tx = try RecordCipher(key: key, iv: iv, encrypt: true)
    let rx = try RecordCipher(key: key, iv: iv, encrypt: false)
    var rec = Array(try tx.seal([1, 2, 3]).dropFirst(2))
    rec[rec.count - 1] ^= 1
    #expect(throws: RecordError.integrity(seq: 0)) { try rx.open(rec) }
}

@Test func rekeyUnwrap() throws {
    let wrap = [UInt8](repeating: 7, count: 16)
    let k = (0..<16).map { UInt8($0 * 3) }, v = (0..<16).map { UInt8($0 * 5) }
    let payload: [UInt8] = [0, 0, 0, 1] + (try aesECB(k, key: wrap, encrypt: true)) + (try aesECB(v, key: wrap, encrypt: true))
    let r = try unwrapRekey(payload, wrapKey: wrap)
    #expect(r.generation == 1 && r.key == k && r.iv == v)
}

// RFC 6188 7.2: AES_256_CM_PRF key derivation.
@Test func srtpKeyDerivationRFC6188() {
    let keys = SRTPKeys(masterKey: hexBytes("f0f04914b513f2763a1b1fa130f10e2998f6f6e43e4309d1e622a0e332b9f1b6"),
                        masterSalt: hexBytes("3b04803de51ee7c96423ab5b78d2"))
    #expect(hexString(keys.rtpKey) == "5ba1064e30ec51613cad926c5a28ef731ec7fb397f70a960653caf06554cd8c4")
    #expect(hexString(keys.rtpSalt) == "fa31791685ca444a9e07c6c64e93")
    #expect(hexString(keys.rtpAuth) == "fd9c32d39ed5fbb5a9dc96b30818454d1313dc05")
}

// RFC 6188 7.1: AES-256-CM keystream.
@Test func aes256CounterModeRFC6188() {
    let ks = aesCTRKeystream(key: hexBytes("57f82fe3613fd170a85ec93c40b1f0922ec4cb0dc025b58272147cc438944a98"),
                             iv: hexBytes("f0f1f2f3f4f5f6f7f8f9fafbfcfd0000"), length: 48)
    #expect(hexString(ks) == "92bdd28a93c3f52511c677d08b5515a49da71b2378a854f67050756ded165bac63c4868b7096d88421b563b8c94c9a31")
}

func rtp(seq: UInt16, ts: UInt32 = 0, ssrc: UInt32 = 0x1234_5678, payload: [UInt8]) -> [UInt8] {
    var w = Writer()
    w.u8(0x80); w.u8(101); w.u16(Int(seq)); w.u32(ts); w.u32(ssrc); w.raw(payload)
    return w.bytes
}

@Test func srtpRoundTripRolloverAndTamper() throws {
    let blob = (0..<46).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 3) }
    let tx = SRTPSender(keys: SRTPKeys(masterBlob: blob))
    let rx = SRTPReceiver(keys: SRTPKeys(masterBlob: blob))
    for (seq, roc) in [(UInt16(65534), UInt32(0)), (65535, 0), (0, 1), (1, 1)] {
        tx.roc = roc
        let payload = (0..<50).map { UInt8(truncatingIfNeeded: Int(seq) &+ $0) }
        let p = try tx.protectRTP(rtp(seq: seq, payload: payload))
        #expect(Array(p[12..<62]) != payload)
        let (h, clear) = try rx.unprotectRTP(p)
        #expect(h.sequence == seq && clear == payload)
    }
    var bad = try tx.protectRTP(rtp(seq: 2, payload: [1, 2, 3]))
    bad[13] ^= 0x40
    #expect(throws: SRTPError.authentication) { try rx.unprotectRTP(bad) }
    // SRTCP: an RR round trip.
    var rr = Writer()
    rr.u8(0x80); rr.u8(201); rr.u16(1); rr.u32(0xabcd_ef01)
    let sp = tx.protectRTCP(rr.bytes)
    #expect(try rx.unprotectRTCP(sp) == rr.bytes)
}

@Test func mediaStreamOptionsLayout() {
    let a1 = [UInt8](repeating: 0xa1, count: 46), a2 = [UInt8](repeating: 0xa2, count: 46)
    let v1 = [UInt8](repeating: 0xb1, count: 46), v2 = [UInt8](repeating: 0xb2, count: 46)
    var m = MediaStreamOptions(sessionID: [UInt8](repeating: 0x55, count: 16), audioKeys: (a1, a2),
                               audioOffer: [UInt8](repeating: 0xaa, count: 10), video1Keys: (v1, v2),
                               video1Offer: [UInt8](repeating: 0xbb, count: 7))
    m.flags = 0x07
    let b = m.encode()
    #expect(b.count == 0x80 + 10 + 0x5c + 7)
    #expect(b[0] == 0x1c && Int(b[2]) << 8 | Int(b[3]) == b.count - 4)
    #expect(Array(b[6..<10]) == [7, 0, 0, 0])
    #expect(Array(b[10..<16]) == [0, 10, 0, 7, 0, 0])
    #expect(b[0x14] == 0x55 && b[0x24] == 0xa1 && b[0x52] == 0xa2 && b[0x80] == 0xaa)
    #expect(b[0x80 + 10] == 0xb1 && b[0x80 + 10 + 46] == 0xb2 && b[0x80 + 10 + 92] == 0xbb)
}

@Test func viewerInfoLayout() {
    let v = Msg.viewerInfo()
    #expect(v.count == 66 && v[0] == 0x21 && v[3] == 62)
    #expect(v[34] == 0b1011_0000)  // bits 0, 2, 3 (MSB first)
}

@Test func aacEldRoundTrip() throws {
    let enc = try AACELDEncoder()
    var pcm = [Float]()
    for i in 0..<(48000 / 2) {
        let s = Float(sin(2 * Double.pi * 440 * Double(i) / 48000) * 0.5)
        pcm += [s, s]
    }
    let units = try enc.encode(pcm)
    #expect(units.count > 40)
    let cookie = enc.magicCookie
    #expect(!cookie.isEmpty)
    let dec = try AACELDDecoder(audioSpecificConfig: cookie)
    var out = [Float]()
    for u in units { out += try dec.decode(u) }
    #expect(out.count >= pcm.count - 480 * 2 * 4)
    // Steady-state RMS close to that of a 0.5 sine (0.354) and a 440 Hz zero-crossing rate.
    let tail = Array(out.suffix(48000 / 4 * 2)).enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
    let rms = sqrt(tail.map { $0 * $0 }.reduce(0, +) / Float(tail.count))
    #expect(abs(rms - 0.354) < 0.08)
    var crossings = 0
    for i in 1..<tail.count where (tail[i - 1] < 0) != (tail[i] < 0) { crossings += 1 }
    #expect(abs(crossings - 220) < 15)   // 0.25 s of 440 Hz
}

@Test func aacEldDecoderAcceptsServerConfigs() throws {
    _ = try AACELDDecoder(audioSpecificConfig: hexBytes("f8e65132e000"), sbr: true)
    _ = try AACELDDecoder(audioSpecificConfig: hexBytes("f8e65000"), sbr: false)
}

@Test func wavHeader() {
    let d = wavData(interleaved: [0, 0.5, -0.5, 1], sampleRate: 48000, channels: 2)
    #expect(d.count == 44 + 8)
    #expect(String(decoding: d.prefix(4), as: UTF8.self) == "RIFF")
}

@Test func esdsCookieMatchesEncoderShape() throws {
    let enc = try AACELDEncoder(sbr: false)
    _ = try enc.encode([Float](repeating: 0, count: 960 * 4))
    #expect(esdsCookie(audioSpecificConfig: hexBytes("f8e65000")) == enc.magicCookie)
}

@Test func ownOffersRoundTrip() throws {
    let blob = MediaOffer.audioBlob(ssrc: 0x1234_5678, ntp: 0xeeba_0000_0000_0000)
    let f = ProtoReader.fields(blob)
    #expect(f[1]?.first?.int == 1 && f[6]?.first?.bytes == Array("Viceroy 1.7.0".utf8))
    let audio = ProtoReader.fields(f[3]!.first!.bytes!)
    #expect(audio[1]?.first?.int == 0x1234_5678 && audio[4]?.first?.int == 7807)
    #expect(f[9]?.count == 10 && f[13]?.first?.int == 0xeeba_0000_0000_0000)
    let offer = try MediaOffer.offer(mode: 8, blob: blob, callID: UUID(), endpoint: nil)
    let plist = try #require(try PropertyListSerialization.propertyList(from: Data(offer), format: nil) as? [String: Any])
    #expect(plist["avcMediaStreamNegotiatorMode"] as? Int == 8)
    #expect(zlibDecompress(Array(plist["avcMediaStreamNegotiatorMediaBlob"] as! Data)) == blob)
    let minimal = MediaOffer.videoBlob(ssrc: 7, ntp: 0, minimal: true)
    #expect(ProtoReader.fields(minimal)[9] == nil && ProtoReader.fields(minimal)[5] != nil)
}

@Test func mediaAnswerParse() throws {
    // Answer layout as macOS 27 sends it in the 0x3f2 rectangle (after its u16 length).
    var a = ProtoWriter(); a.int(1, 1); a.int(2, 1)
    a.message(3) { m in m.int(1, 99); m.int(4, 5632); m.int(5, 1536); m.int(6, 1) }
    let audioAnswer = try MediaOffer.offer(mode: 8, blob: a.bytes, callID: UUID(), endpoint: nil)
    var w = Writer()
    w.u16(2); w.u16(2); w.u32(0); w.u16(audioAnswer.count); w.u16(3); w.u16(0); w.u32(0)
    w.raw(audioAnswer); w.raw([1, 2, 3])
    let parsed = try MediaAnswer.parse(w.bytes)
    #expect(parsed.version == 2 && parsed.audio == audioAnswer && parsed.video1 == [1, 2, 3] && parsed.video2.isEmpty)
    #expect(MediaAnswer.audioSettings(parsed.audio)?[4] == 5632)
}
