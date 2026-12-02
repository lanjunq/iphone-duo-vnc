import Foundation
import Testing
@testable import RFBMedia

func hex(_ s: String) -> [UInt8] {
    let c = Array(s.filter(\.isHexDigit))
    return stride(from: 0, to: c.count, by: 2).map { UInt8(String(c[$0...$0 + 1]), radix: 16)! }
}
func hexString(_ b: some Sequence<UInt8>) -> String { b.map { String(format: "%02x", $0) }.joined() }

// MARK: - SRTP

// RFC 6188 7.2: AES_256_CM_PRF key derivation.
@Test func srtpKeyDerivationVector() {
    let k = SRTPKeys(masterKey: hex("f0f04914b513f2763a1b1fa130f10e2998f6f6e43e4309d1e622a0e332b9f1b6"),
                     masterSalt: hex("3b04803de51ee7c96423ab5b78d2"))
    #expect(hexString(k.rtpKey) == "5ba1064e30ec51613cad926c5a28ef731ec7fb397f70a960653caf06554cd8c4")
    #expect(hexString(k.rtpSalt) == "fa31791685ca444a9e07c6c64e93")
    #expect(hexString(k.rtpAuth) == "fd9c32d39ed5fbb5a9dc96b30818454d1313dc05")
}

// RFC 6188 7.1: AES-256-CM keystream.
@Test func aes256CounterKeystreamVector() {
    let ks = aesCounterKeystream(key: hex("57f82fe3613fd170a85ec93c40b1f0922ec4cb0dc025b58272147cc438944a98"),
                                 iv: hex("f0f1f2f3f4f5f6f7f8f9fafbfcfd0000"), length: 48)
    #expect(hexString(ks) == "92bdd28a93c3f52511c677d08b5515a49da71b2378a854f67050756ded165bac63c4868b7096d88421b563b8c94c9a31")
}

func rtpPacket(seq: UInt16, ts: UInt32 = 0, ssrc: UInt32 = 0x0102_0304, payload: [UInt8]) -> [UInt8] {
    [0x80, 101, UInt8(seq >> 8), UInt8(seq & 0xff)] + be32(ts) + be32(ssrc) + payload
}

@Test func srtpRoundTripRolloverReplayAndForgery() throws {
    let blob = (0..<46).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 3) }
    let tx = SRTPSender(keys: SRTPKeys(blob: blob))
    let rx = SRTPReceiver(keys: SRTPKeys(blob: blob))
    for (seq, roc) in [(UInt16(65534), UInt32(0)), (65535, 0), (0, 1), (1, 1)] {
        tx.rolloverCounter = roc
        let payload = (0..<40).map { UInt8(truncatingIfNeeded: Int(seq) &+ $0) }
        let p = try tx.protectRTP(rtpPacket(seq: seq, payload: payload))
        #expect(Array(p[12..<52]) != payload)
        let (h, clear) = try rx.unprotectRTP(p)
        #expect(h.sequence == seq && clear == payload)
    }
    // The same packet again is a replay.
    let again = try tx.protectRTP(rtpPacket(seq: 1, payload: [9]))
    #expect(throws: SRTPError.replayed) { try rx.unprotectRTP(again) }
    // A late packet inside the window is accepted once.
    let late = try { tx.rolloverCounter = 0; return try tx.protectRTP(rtpPacket(seq: 65533, payload: [7])) }()
    #expect(try rx.unprotectRTP(late).1 == [7])
    var forged = try { tx.rolloverCounter = 1; return try tx.protectRTP(rtpPacket(seq: 2, payload: [1, 2, 3])) }()
    forged[13] ^= 0x01
    #expect(throws: SRTPError.authentication) { try rx.unprotectRTP(forged) }
    // SRTCP round trip of a receiver report.
    let rr: [UInt8] = [0x81, 201, 0, 1] + be32(0xabcd_ef01)
    #expect(try rx.unprotectRTCP(tx.protectRTCP(rr)) == rr)
}

// MARK: - Negotiation messages

@Test func offerPlistAndBlob() throws {
    let endpoint = MediaOffer.Endpoint(model: "iPhone1,1", osBuild: "1A1")
    let offer = MediaOffer.audio(ssrc: 0x1234_5678, ntp: 0xeeba_0000_0000_0000, endpoint: endpoint)
    let any = try PropertyListSerialization.propertyList(from: Data(offer), format: nil)
    let plist = try #require(any as? [String: Any])
    #expect(plist["avcMediaStreamNegotiatorMode"] as? Int == 8)
    #expect(UUID(uuidString: plist["avcMediaStreamOptionCallID"] as? String ?? "") != nil)
    let blobData = try #require(plist["avcMediaStreamNegotiatorMediaBlob"] as? Data)
    let blob = try #require(zlibDecompress(Array(blobData)))
    let f = ProtoReader.fields(blob)
    #expect(f[1]?.first?.int == 1 && f[6]?.first?.bytes == Array("Viceroy 1.7.0".utf8))
    #expect(f[9]?.count == 10 && f[13]?.first?.int == 0xeeba_0000_0000_0000)
    let f3 = try #require(f[3]?.first?.bytes)
    let audio = ProtoReader.fields(f3)
    #expect(audio[1]?.first?.int == 0x1234_5678 && audio[4]?.first?.int == 7807)
    let epData = try #require(plist["avcMediaStreamOptionRemoteEndpointInfo"] as? Data)
    let ep = ProtoReader.fields(Array(epData))
    #expect(ep[3]?.first?.bytes == Array("iPhone1,1".utf8))

    let video = MediaOffer.video(ssrc: 7, ntp: 1, endpoint: endpoint)
    let vany = try PropertyListSerialization.propertyList(from: Data(video), format: nil)
    let vplist = try #require(vany as? [String: Any])
    #expect(vplist["avcMediaStreamNegotiatorMode"] as? Int == 1)
    let vblobData = try #require(vplist["avcMediaStreamNegotiatorMediaBlob"] as? Data)
    let vblob = try #require(zlibDecompress(Array(vblobData)))
    let v5bytes = try #require(ProtoReader.fields(vblob)[5]?.first?.bytes)
    let v5 = ProtoReader.fields(v5bytes)
    #expect(v5[1]?.first?.int == 7 && v5[3]?.count == 2 && v5[6]?.first?.int == 4)
}

@Test func mediaStreamOptionsLayout() {
    let a = ([UInt8](repeating: 0xa1, count: 46), [UInt8](repeating: 0xa2, count: 46))
    let v = ([UInt8](repeating: 0xb1, count: 46), [UInt8](repeating: 0xb2, count: 46))
    let id = UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))
    var m = MediaStreamOptions(sessionID: id, audioKeys: a, audioOffer: [UInt8](repeating: 0xaa, count: 10),
                               videoKeys: v, videoOffer: [UInt8](repeating: 0xbb, count: 7))
    m.flags = 0x07
    let b = m.encoded()
    #expect(b.count == 0x80 + 10 + 0x5c + 7)
    #expect(b[0] == 0x1c && b[1] == 0 && Int(b[2]) << 8 | Int(b[3]) == b.count - 4)
    #expect(Array(b[4..<6]) == [0, 2] && Array(b[6..<10]) == [7, 0, 0, 0])
    #expect(Array(b[10..<20]) == [0, 10, 0, 7, 0, 0, 0, 0, 0, 0])
    #expect(b[0x14] == 1 && b[0x23] == 16 && b[0x24] == 0xa1 && b[0x52] == 0xa2 && b[0x80] == 0xaa)
    #expect(b[0x8a] == 0xb1 && b[0x8a + 46] == 0xb2 && b[0x8a + 92] == 0xbb)
}

@Test func mediaMessagesAsMacOSSendsThem() throws {
    // Announcement and error exactly as macOS 27 sent them (rectangle payload after its u16 length).
    #expect(MediaMessage.parse(hex("0001000100000000170c00000001170d0000000100000000000000000000000000000000"))
            == .announcement(basePort: 5900))
    #expect(MediaMessage.parse(hex("00030001000000000000000200000000")) == .error(type: 2, subCode: 0))
    // Answer header as macOS 27 sent it: 0002 0002 00000000 013c 01b9 0000 00000000.
    #expect(hex("0002000200000000013c01b9000000000000").count == 18)
    var p: [UInt8] = [0, 2, 0, 2, 0, 0, 0, 0, 0, 3, 0, 2, 0, 0, 0, 0, 0, 0]
    p += [1, 2, 3, 4, 5]
    #expect(MediaMessage.parse(p) == .answer(audio: [1, 2, 3], video1: [4, 5], video2: []))
    #expect(MediaMessage.parse([0, 2, 0, 2, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0]) == nil)  // lengths past the end
    #expect(MediaMessage.parse([0]) == nil)
    #expect(MediaMessage.parse([0, 7]) == .unknown(version: 7))
}

// MARK: - Negotiator

@Test func negotiatorHappyPath() throws {
    let n = SoundNegotiator(endpoint: .init(model: "iPhone1,1", osBuild: "1A1"))
    let t0 = Date(timeIntervalSince1970: 1000)
    let offer = n.makeOffer(now: t0)
    #expect(offer[0] == 0x1c && Array(offer[36..<82]) == n.audioToServer && Array(offer[82..<128]) == n.audioToViewer)
    #expect(n.check(now: t0 + 1, firstAudioAt: nil, videoBytes: 0) == nil)
    #expect(!n.handle(.announcement(basePort: 5900), now: t0 + 1))
    #expect(n.handle(.answer(audio: [1], video1: [2], video2: []), now: t0 + 1))
    #expect(n.check(now: t0 + 2, firstAudioAt: nil, videoBytes: 0) == nil)
    #expect(n.check(now: t0 + 2.5, firstAudioAt: t0 + 2.4, videoBytes: 0) == nil)
    #expect(n.state == .streaming)
    #expect(n.check(now: t0 + 3, firstAudioAt: t0 + 2.4, videoBytes: 1_000_000) == nil)
    #expect(n.check(now: t0 + 4, firstAudioAt: t0 + 2.4, videoBytes: 3_100_000) == .unexpectedVideo)
    #expect(n.check(now: t0 + 5, firstAudioAt: t0 + 2.4, videoBytes: 3_100_000) == nil)  // reported once
}

@Test func negotiatorFailures() {
    let t0 = Date(timeIntervalSince1970: 1000)
    let endpoint = MediaOffer.Endpoint(model: "iPhone1,1", osBuild: "1A1")
    let a = SoundNegotiator(endpoint: endpoint)
    _ = a.makeOffer(now: t0)
    #expect(a.check(now: t0 + 5.1, firstAudioAt: nil, videoBytes: 0) == .noAnswer)
    let b = SoundNegotiator(endpoint: endpoint)
    _ = b.makeOffer(now: t0)
    #expect(!b.handle(.error(type: 2, subCode: 0), now: t0 + 0.2))
    #expect(b.state == .failed(.refused(type: 2, subCode: 0)))
    let c = SoundNegotiator(endpoint: endpoint)
    _ = c.makeOffer(now: t0)
    #expect(c.handle(.answer(audio: [1], video1: [], video2: []), now: t0 + 0.5))
    #expect(c.check(now: t0 + 3.6, firstAudioAt: nil, videoBytes: 0) == .noAudio)
}

// MARK: - Codec and receiver

func sine(seconds: Double, frequency: Double = 440, amplitude: Float = 0.5) -> [Float] {
    var pcm = [Float]()
    for i in 0..<Int(48000 * seconds) {
        let s = Float(sin(2 * Double.pi * frequency * Double(i) / 48000)) * amplitude
        pcm += [s, s]
    }
    return pcm
}

@Test func aacEldRoundTripWithServerConfig() throws {
    // Encoder configured like the server (ELD with SBR); the decoder uses the server's AudioSpecificConfig.
    let enc = try AACELDEncoder()
    let units = try enc.encode(sine(seconds: 0.5))
    #expect(units.count > 40)
    let dec = try AACELDDecoder()
    var out = [Float]()
    for u in units { out += try dec.decode(u) }
    let tail = Array(out.suffix(48000 / 4 * 2)).enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
    let rms = sqrt(tail.map { $0 * $0 }.reduce(0, +) / Float(tail.count))
    #expect(abs(rms - 0.354) < 0.08)
    var crossings = 0
    for i in 1..<tail.count where (tail[i - 1] < 0) != (tail[i] < 0) { crossings += 1 }
    #expect(abs(crossings - 220) < 15)
}

@Test func esdsCookieMatchesEncoder() throws {
    let enc = try AACELDEncoder(sbr: false)
    _ = try enc.encode([Float](repeating: 0, count: 960 * 4))
    #expect(esdsCookie(audioSpecificConfig: hex("f8e65000")) == enc.magicCookie)
}

final class PCMCollector: @unchecked Sendable {
    let lock = NSLock()
    var samples: [Float] = []
    func add(_ s: [Float]) { lock.withLock { samples += s } }
    var count: Int { lock.withLock { samples.count } }
}

func udpSocket() -> (Int32, UInt16) {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
    _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
    var tv = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    return (fd, UInt16(bigEndian: a.sin_port))
}

func sendUDP(_ fd: Int32, _ bytes: [UInt8], port: UInt16) {
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = port.bigEndian
    _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
}

/// Picks two free UDP ports for the receiver (tests must not use 5900/5901).
func freePorts() -> (UInt16, UInt16) {
    let (a, pa) = udpSocket(), (b, pb) = udpSocket()
    close(a); close(b)
    return (pa, pb)
}

@Test func audioReceiverDecodesAuthenticPacketsAndReports() async throws {
    let toViewer = SRTPKeys.randomBlob(), toServer = SRTPKeys.randomBlob()
    let (audioPort, videoPort) = freePorts()
    let collector = PCMCollector()
    let receiver = try AudioReceiver(toViewerKey: toViewer, toServerKey: toServer, audioPort: audioPort,
                                     videoPort: videoPort) { collector.add($0) }
    try receiver.start()
    defer { receiver.stop() }
    let (server, _) = udpSocket()
    defer { close(server) }
    let srtp = SRTPSender(keys: SRTPKeys(blob: toViewer))
    let units = try AACELDEncoder().encode(sine(seconds: 0.3))
    for (i, u) in units.enumerated() {
        sendUDP(server, try srtp.protectRTP(rtpPacket(seq: UInt16(100 + i), ts: UInt32(i * 480), payload: u)), port: audioPort)
    }
    // A forged packet and video are counted, not decoded.
    sendUDP(server, rtpPacket(seq: 1, payload: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]), port: audioPort)
    sendUDP(server, [UInt8](repeating: 0, count: 1000), port: videoPort)
    // The receiver report comes back to the server's address within about a second.
    var buf = [UInt8](repeating: 0, count: 1500)
    let n = recv(server, &buf, buf.count, 0)
    #expect(n > 0)
    if n > 0 {
        let rr = try SRTPReceiver(keys: SRTPKeys(blob: toServer)).unprotectRTCP(Array(buf.prefix(n)))
        #expect(rr[1] == 201 && Array(rr[8..<12]) == be32(0x0102_0304))
    }
    let s = receiver.stats
    #expect(s.audioPackets == units.count && s.rejectedPackets == 1 && s.videoBytes == 1000 && s.decodeErrors == 0)
    #expect(collector.count >= (units.count - 3) * 960)
}
