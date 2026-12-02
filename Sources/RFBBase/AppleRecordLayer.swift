import Foundation
import CommonCrypto
import CryptoKit

/// One direction of macOS Screen Sharing's encrypted session (the record layer it switches to after
/// SetEncryption; see `docs/macos-screen-sharing-notes.md`).
///
/// Wire form of a record: `u16 ciphertext length || ciphertext`. The plaintext is `u16 body length ||
/// body || filler || SHA-1(u32 sequence || everything before the digest)`, filled up to a multiple of
/// 16 bytes. AES-128-CBC chains across records (one cipher context per direction); the sequence number
/// counts records from 0 and keeps counting across rekeys.
public final class AppleRecordCipher: @unchecked Sendable {
    public static let maxBodyLength = 65535 - 2 - 20 - 15
    private var cryptor: CCCryptorRef?
    public private(set) var sequence: UInt32 = 0
    private let encrypt: Bool

    public init(key: [UInt8], iv: [UInt8], encrypt: Bool) throws {
        self.encrypt = encrypt
        try rekey(key: key, iv: iv)
    }

    deinit { if let c = cryptor { CCCryptorRelease(c) } }

    public func rekey(key: [UInt8], iv: [UInt8]) throws {
        guard key.count == 16, iv.count == 16 else { throw RFBError.cryptoFailed("record layer key and IV must be 16 bytes") }
        if let c = cryptor { CCCryptorRelease(c) }
        cryptor = nil
        var ref: CCCryptorRef?
        let st = CCCryptorCreate(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0,
                                 key, key.count, iv, &ref)
        guard st == kCCSuccess, let ref else { throw RFBError.cryptoFailed("CCCryptorCreate failed (\(st))") }
        cryptor = ref
    }

    private func run(_ input: [UInt8]) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let st = CCCryptorUpdate(cryptor, input, input.count, &out, out.count, &moved)
        guard st == kCCSuccess, moved == input.count else { throw RFBError.cryptoFailed("record layer cipher failed (\(st))") }
        return out
    }

    static func digest(sequence: UInt32, _ data: [UInt8]) -> [UInt8] {
        var h = Insecure.SHA1()
        h.update(data: [UInt8(sequence >> 24), UInt8(sequence >> 16 & 0xff), UInt8(sequence >> 8 & 0xff), UInt8(sequence & 0xff)])
        h.update(data: data)
        return Array(h.finalize())
    }

    /// One record (with its u16 length) carrying `body` (at most `maxBodyLength` bytes). Filler is zeros.
    public func seal(_ body: [UInt8]) throws -> [UInt8] {
        guard encrypt, body.count <= Self.maxBodyLength else { throw RFBError.cryptoFailed("record too large") }
        let fill = (16 - (2 + body.count + 20) % 16) % 16
        var plain: [UInt8] = [UInt8(body.count >> 8), UInt8(body.count & 0xff)] + body
        plain += [UInt8](repeating: 0, count: fill)
        plain += Self.digest(sequence: sequence, plain)
        sequence &+= 1
        let ct = try run(plain)
        return [UInt8(ct.count >> 8), UInt8(ct.count & 0xff)] + ct
    }

    /// The body of one record, given its ciphertext (without the u16 length).
    public func open(_ ciphertext: [UInt8]) throws -> [UInt8] {
        guard !encrypt, ciphertext.count >= 32, ciphertext.count % 16 == 0 else {
            throw RFBError.protocolViolation("bad record length \(ciphertext.count)")
        }
        let plain = try run(ciphertext)
        let n = plain.count
        guard Array(plain[(n - 20)...]) == Self.digest(sequence: sequence, Array(plain[..<(n - 20)])) else {
            throw RFBError.protocolViolation("record \(sequence) failed its integrity check")
        }
        sequence &+= 1
        let length = Int(plain[0]) << 8 | Int(plain[1])
        guard length <= n - 22 else { throw RFBError.protocolViolation("bad record body length \(length)") }
        return Array(plain[2..<(2 + length)])
    }

    /// The rekey rectangle's payload, `u32 generation || 16-byte key || 16-byte IV`, each half
    /// AES-128-ECB-encrypted under the current wrap key. The new key is also the next wrap key.
    public static func unwrapRekey(_ payload: [UInt8], wrapKey: [UInt8]) throws -> (key: [UInt8], iv: [UInt8]) {
        guard payload.count == 36, wrapKey.count == 16 else { throw RFBError.protocolViolation("bad rekey payload") }
        return (try ecb(Array(payload[4..<20]), key: wrapKey, encrypt: false),
                try ecb(Array(payload[20..<36]), key: wrapKey, encrypt: false))
    }

    /// The server side of `unwrapRekey` (mock server and tests).
    public static func wrapRekey(key: [UInt8], iv: [UInt8], wrapKey: [UInt8], generation: UInt32 = 1) throws -> [UInt8] {
        [UInt8(generation >> 24), UInt8(generation >> 16 & 0xff), UInt8(generation >> 8 & 0xff), UInt8(generation & 0xff)]
            + (try ecb(key, key: wrapKey, encrypt: true)) + (try ecb(iv, key: wrapKey, encrypt: true))
    }

    static func ecb(_ input: [UInt8], key: [UInt8], encrypt: Bool) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let st = CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                         key, key.count, nil, input, input.count, &out, out.count, &moved)
        guard st == kCCSuccess else { throw RFBError.cryptoFailed("AES-ECB failed (\(st))") }
        return out
    }
}

/// A `ByteStream` that starts as a plain pass-through and can switch either direction to the record
/// layer. The client holds writes from the moment it has asked for encryption until the server's keys
/// arrive (`holdWrites`, then `startSending`); the reader side switches with whatever the `RFBReader`
/// above had already buffered (`startReceiving`).
public final class AppleRecordStream: ByteStream, @unchecked Sendable {
    public enum WriteFraming: Sendable {
        /// One record per client message (what macOS Screen Sharing gets from its own viewer).
        case clientMessages
        /// Records of up to the maximum size, regardless of message boundaries (server side).
        case chunks
    }

    private let inner: ByteStream
    private let framing: WriteFraming
    private let lock = NSLock()
    private var rx: AppleRecordCipher?
    private var tx: AppleRecordCipher?
    private var holding = false
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private var closed = false
    // Receive side, used only by the single reader.
    private var raw: [UInt8] = []
    private var rawOffset = 0
    private var plain: [UInt8] = []

    public init(_ inner: ByteStream, framing: WriteFraming) {
        self.inner = inner
        self.framing = framing
    }

    public var isEncrypted: Bool { lock.withLock { rx != nil && tx != nil } }

    /// From now on writes wait for `startSending` (or fail if the stream closes first).
    public func holdWrites() { lock.withLock { holding = true } }

    /// Encrypts every later write and releases held ones.
    public func startSending(_ cipher: AppleRecordCipher) {
        let w: [CheckedContinuation<Void, Error>] = lock.withLock {
            tx = cipher
            holding = false
            defer { waiters.removeAll() }
            return waiters
        }
        for c in w { c.resume() }
    }

    /// Decrypts everything read from now on. `pushback`: raw bytes the reader above had already taken
    /// from this stream but not consumed; they are the start of the encrypted data.
    public func startReceiving(_ cipher: AppleRecordCipher, pushback: [UInt8]) {
        lock.withLock {
            rx = cipher
            raw = pushback + Array(raw[rawOffset...])
            rawOffset = 0
        }
    }

    public func read(maxLength: Int) async throws -> Data {
        let cipher = lock.withLock { rx }
        guard let cipher else {
            // Plain: hand out pushed-back bytes first (none before the switch), then the inner stream.
            return try await inner.read(maxLength: maxLength)
        }
        while plain.isEmpty {
            let header = try await rawBytes(2)
            let length = Int(header[0]) << 8 | Int(header[1])
            plain = try cipher.open(try await rawBytes(length))
        }
        let n = min(maxLength, plain.count)
        defer { plain.removeFirst(n) }
        return Data(plain.prefix(n))
    }

    private func rawBytes(_ n: Int) async throws -> [UInt8] {
        while lock.withLock({ raw.count - rawOffset }) < n {
            let chunk = try await inner.read(maxLength: 256 * 1024)
            lock.withLock {
                if rawOffset > 0 { raw.removeFirst(rawOffset); rawOffset = 0 }
                raw += chunk
            }
        }
        return lock.withLock {
            defer { rawOffset += n }
            return Array(raw[rawOffset..<(rawOffset + n)])
        }
    }

    public func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let state: Result<Bool, Error> = lock.withLock {
                if closed { return .failure(RFBError.connectionClosed) }
                if holding { waiters.append(c); return .success(false) }
                return .success(true)
            }
            switch state {
            case .failure(let e): c.resume(throwing: e)
            case .success(true): c.resume()
            case .success(false): break
            }
        }
        guard let cipher = lock.withLock({ tx }) else {
            try await inner.write(data)
            return
        }
        var wire = Data()
        let pieces: [Range<Int>] = framing == .clientMessages ? AppleMessages.splitClientMessages(data) : [0..<data.count]
        let bytes = [UInt8](data)
        for piece in pieces {
            var start = piece.lowerBound
            repeat {
                let end = min(piece.upperBound, start + AppleRecordCipher.maxBodyLength)
                wire.append(contentsOf: try cipher.seal(Array(bytes[start..<end])))
                start = end
            } while start < piece.upperBound
        }
        try await inner.write(wire)
    }

    public func close() {
        let w: [CheckedContinuation<Void, Error>] = lock.withLock {
            closed = true
            defer { waiters.removeAll() }
            return waiters
        }
        for c in w { c.resume(throwing: RFBError.connectionClosed) }
        inner.close()
    }
}
