import Foundation
import CommonCrypto
import CryptoKit
import Testing
@testable import RFBBase

@Test func recordCipherLayoutAndRoundTrip() throws {
    let key = (0..<16).map { UInt8($0) }, iv = (0..<16).map { UInt8(0xa0 + $0) }
    let tx = try AppleRecordCipher(key: key, iv: iv, encrypt: true)
    let rx = try AppleRecordCipher(key: key, iv: iv, encrypt: false)
    let bodies: [[UInt8]] = [[2, 0, 0, 1, 0, 0, 0, 16], [], [UInt8](repeating: 0x5a, count: 300)]
    var records: [[UInt8]] = []
    for b in bodies {
        let r = try tx.seal(b)
        #expect(Int(r[0]) << 8 | Int(r[1]) == r.count - 2)
        records.append(Array(r.dropFirst(2)))
    }
    #expect(records.map(\.count) == [32, 32, 336])
    // Independently: one CBC pass over all records gives each plaintext; its last 20 bytes are
    // SHA-1(u32 sequence || the rest) and it starts with the body length.
    let all = records.flatMap { $0 }
    var plain = [UInt8](repeating: 0, count: all.count)
    var moved = 0
    #expect(CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, key, 16, iv, all, all.count, &plain, plain.count, &moved) == kCCSuccess)
    var offset = 0
    for (seq, r) in records.enumerated() {
        let p = Array(plain[offset..<(offset + r.count)]); offset += r.count
        #expect(Array(p.suffix(20)) == Array(Insecure.SHA1.hash(data: [0, 0, 0, UInt8(seq)] + p.dropLast(20))))
        #expect(Int(p[0]) << 8 | Int(p[1]) == bodies[seq].count)
    }
    for (i, r) in records.enumerated() { #expect(try rx.open(r) == bodies[i]) }
}

@Test func recordCipherRejectsTamperingAndBadLengths() throws {
    let key = [UInt8](repeating: 1, count: 16), iv = [UInt8](repeating: 2, count: 16)
    let tx = try AppleRecordCipher(key: key, iv: iv, encrypt: true)
    let rx = try AppleRecordCipher(key: key, iv: iv, encrypt: false)
    var r = Array(try tx.seal([1, 2, 3]).dropFirst(2))
    r[r.count - 1] ^= 1
    #expect(throws: RFBError.self) { try rx.open(r) }
    #expect(throws: RFBError.self) { try rx.open([UInt8](repeating: 0, count: 17)) }
    #expect(throws: RFBError.self) { try tx.seal([UInt8](repeating: 0, count: AppleRecordCipher.maxBodyLength + 1)) }
}

@Test func rekeyWrapRoundTrip() throws {
    let wrap = [UInt8](repeating: 7, count: 16)
    let k = (0..<16).map { UInt8($0 * 3) }, v = (0..<16).map { UInt8($0 * 5) }
    let payload = try AppleRecordCipher.wrapRekey(key: k, iv: v, wrapKey: wrap)
    #expect(payload.count == 36 && Array(payload[0..<4]) == [0, 0, 0, 1])
    let (key, iv) = try AppleRecordCipher.unwrapRekey(payload, wrapKey: wrap)
    #expect(key == k && iv == v)
}

@Test func splitClientMessages() {
    var d = Data()
    d += Data([5, 0, 0, 1, 0, 2])                               // pointer
    d += Data([4, 1, 0, 0, 0, 0, 0, 0x61])                      // key
    d += Data([2, 0, 0, 2, 0, 0, 0, 16, 0, 0, 0, 0])            // SetEncodings, 2 entries
    d += AppleMessages.viewerInfo(understoodServerTypes: [20])
    d += AppleMessages.startEncryption + AppleMessages.confirmEncryption
    d += Data([0x1c, 0, 0, 4, 1, 2, 3, 4])                      // MediaStreamOptions, size 4
    d += Data([6, 0, 0, 0, 0, 0, 0, 2, 0x41, 0x42])             // ClientCutText "AB"
    d += Data([0x7f, 1, 2])                                     // unknown: the rest in one piece
    #expect(AppleMessages.splitClientMessages(d).map(\.count) == [6, 8, 12, 66, 12, 8, 8, 10, 3])
    #expect(AppleMessages.splitClientMessages(Data([3, 0, 0])).map(\.count) == [3])  // incomplete
}

/// Client and server record streams over a pipe: plain at first, then the server switches sending
/// first (its rekey goes out in the clear), the client switches with what its reader had buffered.
@Test func recordStreamsSwitchMidStream() async throws {
    let (a, b) = PipeByteStream.makePair()
    let client = AppleRecordStream(a, framing: .clientMessages)
    let server = AppleRecordStream(b, framing: .chunks)
    let clientReader = RFBReader(stream: client), serverReader = RFBReader(stream: server)
    let key = [UInt8](repeating: 9, count: 16), iv = [UInt8](repeating: 8, count: 16)

    // Server: a clear message, then encrypted ones, written in one burst.
    try await server.write(Data("clear".utf8))
    server.startSending(try AppleRecordCipher(key: key, iv: iv, encrypt: true))
    let big = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0) })
    try await server.write(big)
    #expect(try await clientReader.string(5) == "clear")
    // The reader already buffered some ciphertext; the switch takes it back.
    client.startReceiving(try AppleRecordCipher(key: key, iv: iv, encrypt: false), pushback: clientReader.takeBuffered())
    #expect(Data(try await clientReader.bytes(big.count)) == big)

    // Client: held writes go out encrypted once keys arrive, one record per message.
    client.holdWrites()
    let held = Task { try await client.write(Data([5, 0, 0, 1, 0, 2]) + Data([3, 0, 0, 0, 0, 0, 0, 0, 1, 1])) }
    try await Task.sleep(nanoseconds: 50_000_000)
    client.startSending(try AppleRecordCipher(key: key, iv: iv, encrypt: true))
    try await held.value
    server.startReceiving(try AppleRecordCipher(key: key, iv: iv, encrypt: false), pushback: serverReader.takeBuffered())
    #expect(try await serverReader.bytes(16) == [5, 0, 0, 1, 0, 2, 3, 0, 0, 0, 0, 0, 0, 0, 1, 1])
    client.close()
}

@Test func heldWriteFailsWhenClosed() async {
    let (a, _) = PipeByteStream.makePair()
    let s = AppleRecordStream(a, framing: .clientMessages)
    s.holdWrites()
    let t = Task { try await s.write(Data([1])) }
    try? await Task.sleep(nanoseconds: 20_000_000)
    s.close()
    await #expect(throws: RFBError.connectionClosed) { try await t.value }
}
