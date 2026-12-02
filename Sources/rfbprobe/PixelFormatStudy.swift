// Pixel format study for rfbprobe (--study): measures what a server sends for other pixel formats
// than the app's fixed bgrx8888. It runs its own small RFB session (the app's RFBClient and decoders
// only speak 32 bpp) with a decoder for any true-colour format of 8, 16 or 32 bits per pixel.
//
//   rfbprobe <host> --env-file PATH --study 32,16,32q [--phase S] [--move-every S] [--study-out DIR]
//            [--switch-reencode] [--switch-mode inline|reconnect]
//
// Each listed format is one phase of --phase seconds. The first format goes out with ClientInit
// (as the app does on macOS Screen Sharing); later ones are switched to mid-session (inline: a
// SetPixelFormat, optionally SetEncodings again, and a non-incremental request, sent when no
// request is outstanding if possible) or with a new connection (reconnect). Within a phase the probe
// keeps one incremental request outstanding, like the app, and --move-every S moves the pointer
// (never a button) between a few points to cause hover changes. Every update is printed as one line
// ("U ...") with its bytes, pixels, timing and ZRLE tile statistics; --study-out writes the first
// full frame of each phase as PNG plus the received cursor shapes.
//
// `rfbprobe --zrle-emulate a.png b.png ... [--emulate-level N]` encodes images offline with a ZRLE
// encoder in each format (to compare formats on content the live session cannot show).

import CoreGraphics
import Foundation
import ImageIO
import RFBCore
import RFBMockServer
import zlib

// MARK: - Formats

struct StudyFormat {
    let name: String
    let pf: PixelFormat

    static func named(_ s: String) -> StudyFormat? {
        switch s {
        case "32": return StudyFormat(name: "32", pf: .bgrx8888)
        case "16", "565": return StudyFormat(name: "16", pf: PixelFormat(bitsPerPixel: 16, depth: 16, bigEndian: false, trueColor: true,
                                                         redMax: 31, greenMax: 63, blueMax: 31,
                                                         redShift: 11, greenShift: 5, blueShift: 0))
        case "15", "555": return StudyFormat(name: "15", pf: PixelFormat(bitsPerPixel: 16, depth: 15, bigEndian: false, trueColor: true,
                                                         redMax: 31, greenMax: 31, blueMax: 31,
                                                         redShift: 10, greenShift: 5, blueShift: 0))
        // 32 bpp with fewer colour bits, aligned to the top of each byte: still B, G, R, X on the wire
        // (the app's decoders work unchanged) but the server has fewer distinct values to compress.
        case "32q", "32q565": return StudyFormat(name: "32q", pf: PixelFormat(bitsPerPixel: 32, depth: 16, bigEndian: false, trueColor: true,
                                                         redMax: 31, greenMax: 63, blueMax: 31,
                                                         redShift: 19, greenShift: 10, blueShift: 3))
        case "32q6": return StudyFormat(name: "32q6", pf: PixelFormat(bitsPerPixel: 32, depth: 18, bigEndian: false, trueColor: true,
                                                         redMax: 63, greenMax: 63, blueMax: 63,
                                                         redShift: 18, greenShift: 10, blueShift: 2))
        default: return nil
        }
    }

    var bytesPerPixel: Int { Int(pf.bitsPerPixel) / 8 }

    /// RFC 6143 7.7.6: 3 bytes when 32 bpp, depth <= 24 and the colour bits fit in the low 3 bytes.
    var cpixelBytes: Int {
        if pf.bitsPerPixel == 32, pf.depth <= 24, pf.trueColor {
            let top = [Int(pf.redShift) + bitWidth(pf.redMax), Int(pf.greenShift) + bitWidth(pf.greenMax),
                       Int(pf.blueShift) + bitWidth(pf.blueMax)].max()!
            if top <= 24 { return 3 }
        }
        return bytesPerPixel
    }

    /// Reads one little-endian pixel value of `n` bytes.
    @inline(__always) static func value(_ p: UnsafePointer<UInt8>, _ n: Int) -> UInt32 {
        switch n {
        case 1: return UInt32(p[0])
        case 2: return UInt32(p[0]) | UInt32(p[1]) << 8
        case 3: return UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16
        default: return UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16 | UInt32(p[3]) << 24
        }
    }

    /// Pixel value -> 0xFFRRGGBB (stored little-endian this is B, G, R, A).
    func argb(_ v: UInt32) -> UInt32 {
        func ch(_ shift: UInt8, _ max: UInt16) -> UInt32 {
            let c = (v >> UInt32(shift)) & UInt32(max)
            return max == 0 ? 0 : (c * 255 + UInt32(max) / 2) / UInt32(max)
        }
        return 0xFF00_0000 | ch(pf.redShift, pf.redMax) << 16 | ch(pf.greenShift, pf.greenMax) << 8 | ch(pf.blueShift, pf.blueMax)
    }

    /// 0x..RRGGBB -> pixel value in this format (rounded).
    func pixel(fromARGB c: UInt32) -> UInt32 {
        func ch(_ v8: UInt32, _ shift: UInt8, _ max: UInt16) -> UInt32 {
            ((v8 * UInt32(max) + 127) / 255) << UInt32(shift)
        }
        return ch((c >> 16) & 0xff, pf.redShift, pf.redMax) | ch((c >> 8) & 0xff, pf.greenShift, pf.greenMax)
            | ch(c & 0xff, pf.blueShift, pf.blueMax)
    }

    /// Lookup table pixel value -> ARGB for formats up to 16 bpp.
    func makeLUT() -> [UInt32]? {
        guard pf.bitsPerPixel <= 16 else { return nil }
        return (0..<(1 << Int(pf.bitsPerPixel))).map { argb(UInt32($0)) }
    }
}

private func bitWidth(_ v: UInt16) -> Int { v == 0 ? 0 : 16 - v.leadingZeroBitCount }

// MARK: - Counting stream

final class StudyStream: ByteStream, @unchecked Sendable {
    let base: ByteStream
    private let lock = NSLock()
    private var _received = 0
    /// Simulated link: reads are paced to this many bytes per second (TCP flow control then slows the
    /// server down as a slow link would). nil = as fast as the transport delivers.
    let bytesPerSecond: Double?
    private var paceStart: Date?
    init(_ base: ByteStream, bytesPerSecond: Double? = nil) { self.base = base; self.bytesPerSecond = bytesPerSecond }
    var received: Int { lock.withLock { _received } }
    func read(maxLength: Int) async throws -> Data {
        let d = try await base.read(maxLength: bytesPerSecond == nil ? maxLength : min(maxLength, 16 * 1024))
        let total = lock.withLock { () -> Int in _received += d.count; return _received }
        if let bps = bytesPerSecond {
            // Virtual link clock: each chunk occupies the link for count / bps seconds after the
            // previous one (no credit builds up while the server is quiet).
            let due = lock.withLock { () -> Date in
                let now = Date()
                let startAt = max(paceStart ?? now, now)
                paceStart = startAt.addingTimeInterval(Double(d.count) / bps)
                return paceStart!
            }
            let wait = due.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        }
        return d
    }
    func write(_ data: Data) async throws { try await base.write(data) }
    func close() { base.close() }
}

enum StudyMessages {
    static func setPixelFormat(_ pf: PixelFormat) -> Data {
        var b = ByteBuilder(); b.u8(0); b.zeros(3); b.bytes(pf.encoded()); return b.data
    }
    static func setEncodings(_ list: [Int32]) -> Data {
        var b = ByteBuilder(); b.u8(2); b.u8(0); b.u16(UInt16(list.count)); for e in list { b.i32(e) }; return b.data
    }
    static func request(incremental: Bool, w: Int, h: Int) -> Data {
        var b = ByteBuilder(); b.u8(3); b.u8(incremental ? 1 : 0); b.u16(0); b.u16(0); b.u16(UInt16(w)); b.u16(UInt16(h)); return b.data
    }
    static func pointer(x: Int, y: Int) -> Data {
        var b = ByteBuilder(); b.u8(5); b.u8(0); b.u16(UInt16(x)); b.u16(UInt16(y)); return b.data
    }
    /// The app's SetEncodings list (DefaultDecoders order plus the pseudo-encodings it sends).
    static let appEncodings: [Int32] = [RFBEncoding.copyRect, RFBEncoding.tight, RFBEncoding.zrle, RFBEncoding.zlib,
                                        RFBEncoding.hextile, RFBEncoding.rre, RFBEncoding.raw, RFBEncoding.cursor,
                                        RFBEncoding.desktopSize, RFBEncoding.lastRect,
                                        RFBEncoding.jpegQuality(6), RFBEncoding.compressionLevel(6)]
}

// MARK: - Decoder for any true-colour format

struct TileStats {
    var solid = 0, packed = 0, raw = 0, plainRLE = 0, paletteRLE = 0
    var inflated = 0          // ZRLE/Zlib bytes after inflate
    var compressed = 0        // ZRLE/Zlib payload bytes
    var paletteEntries = 0
    mutating func add(_ o: TileStats) {
        solid += o.solid; packed += o.packed; raw += o.raw; plainRLE += o.plainRLE; paletteRLE += o.paletteRLE
        inflated += o.inflated; compressed += o.compressed; paletteEntries += o.paletteEntries
    }
    var summary: String {
        "tiles solid=\(solid) packed=\(packed) praw=\(raw) plainRLE=\(plainRLE) palRLE=\(paletteRLE) palEntries=\(paletteEntries) inflated=\(inflated) z=\(compressed)"
    }
}

final class StudyDecoder {
    var width = 0, height = 0
    var fb: [UInt32] = []
    var format: StudyFormat
    private var lut: [UInt32]?
    let zrle = InflateStream()
    let zlibStream = InflateStream()
    var decodeSeconds: Double = 0
    var inflateSeconds: Double = 0

    init(format: StudyFormat) { self.format = format; lut = format.makeLUT() }

    func setFormat(_ f: StudyFormat) { format = f; lut = f.makeLUT() }

    func resize(_ w: Int, _ h: Int) { width = w; height = h; fb = Array(repeating: 0xFF00_0000, count: w * h) }

    @inline(__always) func colour(_ v: UInt32) -> UInt32 {
        if let lut { return lut[Int(v)] }
        return format.argb(v)
    }

    func putPixels(_ r: RFBRect, _ src: [UInt8]) {
        let n = format.bytesPerPixel
        src.withUnsafeBufferPointer { s in
            var p = s.baseAddress!
            for y in 0..<r.height {
                var i = (r.y + y) * width + r.x
                for _ in 0..<r.width { fb[i] = colour(StudyFormat.value(p, n)); p += n; i += 1 }
            }
        }
    }

    func decodeZRLE(_ r: RFBRect, payload: [UInt8]) throws -> TileStats {
        let maxOut = r.width * r.height * 4 + ((r.width + 63) / 64) * ((r.height + 63) / 64) * 600 + 64
        let ti = Date()
        let data = try zrle.inflate(payload, maxOutputSize: maxOut)
        inflateSeconds += Date().timeIntervalSince(ti)
        let t0 = Date()
        defer { decodeSeconds += Date().timeIntervalSince(t0) }
        var st = TileStats()
        st.inflated = data.count
        st.compressed = payload.count
        let cp = format.cpixelBytes
        var pos = 0
        func u8() throws -> Int {
            guard pos < data.count else { throw RFBError.decodeFailed("ZRLE short") }
            defer { pos += 1 }
            return Int(data[pos])
        }
        func cpixel() throws -> UInt32 {
            guard pos + cp <= data.count else { throw RFBError.decodeFailed("ZRLE short") }
            let v = data.withUnsafeBufferPointer { StudyFormat.value($0.baseAddress! + pos, cp) }
            pos += cp
            return colour(v)
        }
        func runLen() throws -> Int {
            var len = 1
            while true { let b = try u8(); len += b; if b != 255 { break } }
            return len
        }
        var ty = 0
        while ty < r.height {
            let th = min(64, r.height - ty)
            var tx = 0
            while tx < r.width {
                let tw = min(64, r.width - tx)
                let total = tw * th
                func put(_ i: Int, _ c: UInt32) {
                    let row = i / tw, col = i % tw
                    fb[(r.y + ty + row) * width + r.x + tx + col] = c
                }
                let sub = try u8()
                switch sub {
                case 0:
                    st.raw += 1
                    for i in 0..<total { put(i, try cpixel()) }
                case 1:
                    st.solid += 1
                    let c = try cpixel()
                    for i in 0..<total { put(i, c) }
                case 2...16:
                    st.packed += 1; st.paletteEntries += sub
                    var pal: [UInt32] = []
                    for _ in 0..<sub { pal.append(try cpixel()) }
                    let bits = sub == 2 ? 1 : (sub <= 4 ? 2 : 4)
                    let rowBytes = (tw * bits + 7) / 8
                    for row in 0..<th {
                        let base = pos + row * rowBytes
                        guard base + rowBytes <= data.count else { throw RFBError.decodeFailed("ZRLE short") }
                        for col in 0..<tw {
                            let bit = col * bits
                            let idx = (Int(data[base + bit >> 3]) >> (8 - bits - (bit & 7))) & ((1 << bits) - 1)
                            guard idx < sub else { throw RFBError.decodeFailed("bad index") }
                            put(row * tw + col, pal[idx])
                        }
                    }
                    pos += rowBytes * th
                case 128:
                    st.plainRLE += 1
                    var i = 0
                    while i < total {
                        let c = try cpixel(); let l = try runLen()
                        guard i + l <= total else { throw RFBError.decodeFailed("run overflow") }
                        for k in i..<(i + l) { put(k, c) }
                        i += l
                    }
                case 130...255:
                    st.paletteRLE += 1
                    let n = sub - 128
                    st.paletteEntries += n
                    var pal: [UInt32] = []
                    for _ in 0..<n { pal.append(try cpixel()) }
                    var i = 0
                    while i < total {
                        let b = try u8()
                        let idx = b & 0x7f
                        guard idx < n else { throw RFBError.decodeFailed("bad index") }
                        let l = b & 0x80 != 0 ? try runLen() : 1
                        guard i + l <= total else { throw RFBError.decodeFailed("run overflow") }
                        for k in i..<(i + l) { put(k, pal[idx]) }
                        i += l
                    }
                default:
                    throw RFBError.decodeFailed("ZRLE subencoding \(sub)")
                }
                tx += 64
            }
            ty += 64
        }
        guard pos == data.count else { throw RFBError.decodeFailed("ZRLE: \(data.count - pos) bytes left over (wrong CPIXEL size?)") }
        return st
    }

    /// True when a sample of the framebuffer is all (near) black.
    var looksBlack: Bool {
        stride(from: 0, to: fb.count, by: 997).allSatisfy { fb[$0] & 0x00F0_F0F0 == 0 }
    }

    func png(_ path: String) {
        writeARGB(fb, width: width, height: height, to: path)
    }
}

func writeARGB(_ px: [UInt32], width: Int, height: Int, to path: String) {
    let data = px.withUnsafeBufferPointer { Data(buffer: $0) }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    guard width > 0, let provider = CGDataProvider(data: data as CFData),
          let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
    else { print("cannot write \(path)"); return }
    CGImageDestinationAddImage(dest, img, nil)
    _ = CGImageDestinationFinalize(dest)
}

// MARK: - Live session

struct StudyOptions {
    var formats: [StudyFormat] = []
    var phase: Double = 8
    var moveEvery: Double?
    var out: String?
    var reencodeOnSwitch = false
    var reconnect = false
    var rateMbit: Double?
    var forceSwitchAfter: Double?
}

final class StudyState: @unchecked Sendable {
    let lock = NSLock()
    var outstanding = false
    var pendingSwitch: StudyFormat?
    var stop = false
}

func runStudy(host: String, port: UInt16, credential: RFBCredential, o: StudyOptions) async -> Int32 {
    if o.reconnect {
        var code: Int32 = 0
        for (i, f) in o.formats.enumerated() {
            print("=== connection \(i + 1): format \(f.name) from ClientInit")
            let c = await studySession(host: host, port: port, credential: credential, formats: [f], o: o, tag: "c\(i + 1)")
            if c != 0 { code = c }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return code
    }
    return await studySession(host: host, port: port, credential: credential, formats: o.formats, o: o, tag: "s")
}

func studySession(host: String, port: UInt16, credential: RFBCredential, formats: [StudyFormat],
                  o: StudyOptions, tag: String) async -> Int32 {
    let stream: StudyStream
    do {
        stream = StudyStream(try await NWByteStream.connect(host: host, port: port, timeout: 10),
                             bytesPerSecond: o.rateMbit.map { $0 * 1_000_000 / 8 })
    } catch {
        print("connect failed: \(error)"); return 2
    }
    defer { stream.close() }
    let reader = RFBReader(stream: stream)
    let dec = StudyDecoder(format: formats[0])
    let t0 = Date()
    func now() -> Double { Date().timeIntervalSince(t0) * 1000 }
    let w: Int, h: Int
    do {
        let version = try await reader.bytes(12)
        let line = String(decoding: version.prefix(11), as: UTF8.self)
        let apple = line == "RFB 003.889"
        try await stream.write(Data((apple ? "RFB 003.889\n" : "RFB 003.008\n").utf8))
        let n = Int(try await reader.u8())
        guard n > 0 else { print("server refused"); return 2 }
        let offered = try await reader.bytes(n)
        guard let handler = DefaultSecurity.handlers.first(where: { offered.contains($0.securityType) && $0.canHandle(credential) }) else {
            print("no usable security type in \(offered)"); return 2
        }
        let outcome = try await handler.selectAndAuthenticate(reader: reader, stream: stream, credential: credential,
                                                              context: SecurityContext(serverVersion: line))
        if outcome == .readSecurityResult {
            guard try await reader.u32() == 0 else { print("authentication failed"); return 2 }
        }
        let setup = StudyMessages.setPixelFormat(formats[0].pf) + StudyMessages.setEncodings(StudyMessages.appEncodings)
        try await stream.write(Data([1]) + setup)
        w = Int(try await reader.u16()); h = Int(try await reader.u16())
        let native = try PixelFormat(decoding: try await reader.bytes(16))
        let nameLen = Int(try await reader.u32())
        _ = try await reader.bytes(nameLen)
        print("[\(tag)] ServerInit \(w)x\(h) native \(native.bitsPerPixel) bpp depth \(native.depth); requested format \(formats[0].name) (cpixel \(formats[0].cpixelBytes) B)")
        dec.resize(w, h)
    } catch {
        print("handshake failed: \(error)"); return 2
    }

    let state = StudyState()
    func send(_ d: Data) { Task { try? await stream.write(d) } }
    var lastRequestAt = now()
    func request(_ incremental: Bool) async {
        lastRequestAt = now()
        state.lock.withLock { state.outstanding = true }
        try? await stream.write(StudyMessages.request(incremental: incremental, w: w, h: h))
    }

    // Controller: phase switches and pointer moves.
    let controller = Task {
        let points = [(w / 2, h / 2), (w * 30 / 100, h * 75 / 100), (w * 66 / 100, h * 75 / 100),
                      (w * 40 / 100, h * 52 / 100), (w * 31 / 100, h * 26 / 100), (w * 45 / 100, h * 59 / 100)]
        var k = 0
        var nextMove = o.moveEvery ?? .infinity
        for i in formats.indices {
            let phaseEnd = Double(i + 1) * o.phase
            while true {
                let t = Date().timeIntervalSince(t0)
                if t >= phaseEnd { break }
                if t >= nextMove {
                    let p = points[k % points.count]; k += 1
                    try? await stream.write(StudyMessages.pointer(x: p.0, y: p.1))
                    nextMove += o.moveEvery ?? .infinity
                }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            if i + 1 < formats.count {
                let next = formats[i + 1]
                state.lock.withLock { state.pendingSwitch = next }
                // If the receive loop does not pick it up within --switch-force-after seconds (nothing
                // changes on screen, so the incremental request stays unanswered), switch with the
                // request outstanding. An update already on its way then arrives in the OLD format.
                guard let force = o.forceSwitchAfter else { continue }
                try? await Task.sleep(nanoseconds: UInt64(force * 1e9))
                let still = state.lock.withLock { () -> Bool in
                    if state.pendingSwitch != nil { state.pendingSwitch = nil; return true }
                    return false
                }
                if still {
                    print(String(format: "%8.0f ms switch to %@ WITH a request outstanding", now(), next.name))
                    dec.setFormat(next)   // decoder follows the server's next answer
                    var msg = StudyMessages.setPixelFormat(next.pf)
                    if o.reencodeOnSwitch { msg += StudyMessages.setEncodings(StudyMessages.appEncodings) }
                    msg += StudyMessages.request(incremental: false, w: w, h: h)
                    try? await stream.write(msg)
                }
            }
        }
        state.lock.withLock { state.stop = true }
    }

    var code: Int32 = 0
    var updateNo = 0
    var phaseFirstFull: Set<String> = []
    var cursorNo = 0
    var fullNext = true
    await request(false)
    readLoop: while !state.lock.withLock({ state.stop }) {
        do {
            let before = stream.received
            let type = try await reader.u8()
            let firstByte = now()
            switch type {
            case 0:
                try await reader.skip(1)
                let count = Int(try await reader.u16())
                var pixels = 0, rects = 0
                var encs: [Int32: Int] = [:]
                var st = TileStats()
                var full = false
                var geometry: [String] = []
                dec.decodeSeconds = 0; dec.inflateSeconds = 0
                for _ in 0..<count {
                    let x = Int(try await reader.u16()), y = Int(try await reader.u16())
                    let rw = Int(try await reader.u16()), rh = Int(try await reader.u16())
                    let enc = try await reader.i32()
                    let r = RFBRect(x: x, y: y, width: rw, height: rh)
                    encs[enc, default: 0] += 1
                    if enc >= 0 { geometry.append("\(x),\(y),\(rw)x\(rh)") }
                    switch enc {
                    case RFBEncoding.lastRect: break
                    case RFBEncoding.cursor:
                        let n = dec.format.bytesPerPixel
                        let px = try await reader.bytes(rw * rh * n)
                        let mask = try await reader.bytes((rw + 7) / 8 * rh)
                        cursorNo += 1
                        var visible = 0
                        var img = [UInt32](repeating: 0, count: rw * rh)
                        px.withUnsafeBufferPointer { p in
                            for i in 0..<(rw * rh) {
                                let on = mask[(i / rw) * ((rw + 7) / 8) + (i % rw) / 8] & (0x80 >> UInt8(i % rw % 8)) != 0
                                if on { visible += 1; img[i] = dec.colour(StudyFormat.value(p.baseAddress! + i * n, n)) }
                                else { img[i] = 0xFF80_8080 }
                            }
                        }
                        print(String(format: "%8.0f ms cursor %dx%d hotspot %d,%d in format %@: %d bytes, %d visible px",
                                     firstByte, rw, rh, x, y, dec.format.name, px.count + mask.count, visible))
                        if let out = o.out { writeARGB(img, width: rw, height: rh, to: "\(out)/\(tag)-cursor\(cursorNo)-\(dec.format.name).png") }
                    case RFBEncoding.desktopSize:
                        dec.resize(rw, rh); print("desktop size \(rw)x\(rh)")
                    case RFBEncoding.zrle:
                        let len = Int(try await reader.u32())
                        let payload = try await reader.bytes(len)
                        st.add(try dec.decodeZRLE(r, payload: payload))
                        pixels += rw * rh; rects += 1
                    case RFBEncoding.zlib:
                        let len = Int(try await reader.u32())
                        let payload = try await reader.bytes(len)
                        let raw = try dec.zlibStream.inflate(payload, exactOutputSize: rw * rh * dec.format.bytesPerPixel)
                        st.inflated += raw.count; st.compressed += len
                        dec.putPixels(r, raw); pixels += rw * rh; rects += 1
                    case RFBEncoding.raw:
                        let raw = try await reader.bytes(rw * rh * dec.format.bytesPerPixel)
                        dec.putPixels(r, raw); pixels += rw * rh; rects += 1
                    case RFBEncoding.copyRect:
                        let sx = Int(try await reader.u16()), sy = Int(try await reader.u16())
                        let copy = (0..<rh).map { yy in Array(dec.fb[((sy + yy) * dec.width + sx)..<((sy + yy) * dec.width + sx + rw)]) }
                        for yy in 0..<rh { for xx in 0..<rw { dec.fb[(y + yy) * dec.width + x + xx] = copy[yy][xx] } }
                        pixels += rw * rh; rects += 1
                    default:
                        throw RFBError.unsupportedEncoding(enc)
                    }
                    if rw == dec.width && rh == dec.height && x == 0 && y == 0 { full = true }
                }
                let done = now()
                updateNo += 1
                let bytes = stream.received - before
                let encList = encs.map { "\($0.key)x\($0.value)" }.sorted().joined(separator: ",")
                let kind = fullNext ? "full-req" : "incr"
                print(String(format: "U %@ #%d fmt=%@ %@ bytes=%d px=%d rects=%d enc=%@ req->first=%.0f first->done=%.0f decode=%.1f inflate=%.1f black=%@ at=%.0f %@ rects@ %@",
                             tag, updateNo, dec.format.name, kind, bytes, pixels, rects, encList,
                             firstByte - lastRequestAt, done - firstByte, dec.decodeSeconds * 1000, dec.inflateSeconds * 1000, full ? (dec.looksBlack ? "yes" : "no") : "-", done, st.summary, geometry.prefix(4).joined(separator: ";")))
                if full && !phaseFirstFull.contains(dec.format.name), let out = o.out {
                    phaseFirstFull.insert(dec.format.name)
                    dec.png("\(out)/\(tag)-full-\(dec.format.name).png")
                }
                state.lock.withLock { state.outstanding = false }
                // Next request; a pending format switch goes out first, while nothing is outstanding.
                if let next = state.lock.withLock({ () -> StudyFormat? in defer { state.pendingSwitch = nil }; return state.pendingSwitch }) {
                    print(String(format: "%8.0f ms switch to %@ with no request outstanding", now(), next.name))
                    dec.setFormat(next)
                    var msg = StudyMessages.setPixelFormat(next.pf)
                    if o.reencodeOnSwitch { msg += StudyMessages.setEncodings(StudyMessages.appEncodings) }
                    try? await stream.write(msg)
                    fullNext = true
                    await request(false)
                } else {
                    fullNext = false
                    await request(true)
                }
            case 1:
                try await reader.skip(1); _ = try await reader.u16()
                let n = Int(try await reader.u16()); try await reader.skip(n * 6)
                print("SetColourMapEntries \(n)")
            case 2: print("bell")
            case 3:
                try await reader.skip(3)
                let len = Int(Int32(bitPattern: try await reader.u32()).magnitude)
                try await reader.skip(len)
                print(String(format: "%8.0f ms server cut text (%d bytes, not shown)", firstByte, len))
            default:
                print("unknown message \(type)"); code = 2; break readLoop
            }
        } catch {
            print(String(format: "%8.0f ms session error: %@", now(), "\(error)"))
            code = 2
            break
        }
    }
    controller.cancel()
    if let out = o.out { dec.png("\(out)/\(tag)-last-\(dec.format.name).png") }
    print("[\(tag)] total bytes received \(stream.received)")
    return code
}

// MARK: - Offline ZRLE emulation

func loadARGB(_ path: String) -> (px: [UInt32], w: Int, h: Int)? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let w = img.width, h = img.height
    var px = [UInt32](repeating: 0, count: w * h)
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    px.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return (px, w, h)
}

/// Deflates `input` in one stream with a final Z_SYNC_FLUSH (as a server does per rectangle).
func deflateSize(_ input: [UInt8], level: Int32) -> Int { deflateBytes(input, level: level).count }

func deflateBytes(_ input: [UInt8], level: Int32) -> [UInt8] {
    var s = z_stream()
    deflateInit_(&s, level, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
    defer { deflateEnd(&s) }
    var out = [UInt8](repeating: 0, count: Int(deflateBound(&s, uLong(input.count))) + 1024)
    var produced = 0
    input.withUnsafeBufferPointer { inp in
        out.withUnsafeMutableBufferPointer { ob in
            s.next_in = UnsafeMutablePointer(mutating: inp.baseAddress)
            s.avail_in = uInt(inp.count)
            s.next_out = ob.baseAddress
            s.avail_out = uInt(ob.count)
            deflate(&s, Z_SYNC_FLUSH)
            produced = ob.count - Int(s.avail_out)
        }
    }
    return Array(out[0..<produced])
}

/// ZRLE tile stream for `px` (w x h, pixel values in format `f`), choosing the smallest subencoding.
func zrleTiles(_ px: [UInt32], w: Int, h: Int, cp: Int, rawOnly: Bool = false) -> [UInt8] {
    var out = [UInt8](); out.reserveCapacity(w * h)
    func putC(_ v: UInt32) { for i in 0..<cp { out.append(UInt8((v >> (8 * UInt32(i))) & 0xff)) } }
    func runBytes(_ l: Int) -> Int { (l - 1) / 255 + 1 }
    func putRun(_ l: Int) { var r = l - 1; while r >= 255 { out.append(255); r -= 255 }; out.append(UInt8(r)) }
    var ty = 0
    while ty < h {
        let th = min(64, h - ty)
        var tx = 0
        while tx < w {
            let tw = min(64, w - tx)
            var t = [UInt32](); t.reserveCapacity(tw * th)
            for y in 0..<th { t.append(contentsOf: px[((ty + y) * w + tx)..<((ty + y) * w + tx + tw)]) }
            var pal: [UInt32: Int] = [:]
            var order: [UInt32] = []
            for c in t where pal[c] == nil { if pal.count >= 128 { break }; pal[c] = order.count; order.append(c) }
            let palOK = pal.count <= 127
            var runs: [(UInt32, Int)] = []
            var i = 0
            while i < t.count { var j = i + 1; while j < t.count && t[j] == t[i] { j += 1 }; runs.append((t[i], j - i)); i = j }
            let rawSize = 1 + cp * t.count
            var best = (0, rawSize)
            if rawOnly { out.append(0); for c in t { putC(c) }; tx += 64; continue }
            if palOK && order.count == 1 { best = (1, 1 + cp) }
            if palOK && order.count >= 2 && order.count <= 16 {
                let bits = order.count == 2 ? 1 : (order.count <= 4 ? 2 : 4)
                let s = 1 + cp * order.count + (tw * bits + 7) / 8 * th
                if s < best.1 { best = (2, s) }
            }
            let plain = 1 + runs.reduce(0) { $0 + cp + runBytes($1.1) }
            if plain < best.1 { best = (128, plain) }
            if palOK && order.count >= 2 {
                let s = 1 + cp * order.count + runs.reduce(0) { $0 + ($1.1 == 1 ? 1 : 1 + runBytes($1.1)) }
                if s < best.1 { best = (130, s) }
            }
            switch best.0 {
            case 0: out.append(0); for c in t { putC(c) }
            case 1: out.append(1); putC(order[0])
            case 2:
                out.append(UInt8(order.count)); for c in order { putC(c) }
                let bits = order.count == 2 ? 1 : (order.count <= 4 ? 2 : 4)
                for y in 0..<th {
                    var byte = 0, nb = 0
                    for x in 0..<tw {
                        byte = byte << bits | pal[t[y * tw + x]]!; nb += bits
                        if nb == 8 { out.append(UInt8(byte)); byte = 0; nb = 0 }
                    }
                    if nb > 0 { out.append(UInt8(byte << (8 - nb))) }
                }
            case 128: out.append(128); for r in runs { putC(r.0); putRun(r.1) }
            default:
                out.append(UInt8(128 + order.count)); for c in order { putC(c) }
                for r in runs {
                    if r.1 == 1 { out.append(UInt8(pal[r.0]!)) } else { out.append(UInt8(pal[r.0]! | 0x80)); putRun(r.1) }
                }
            }
            tx += 64
        }
        ty += 64
    }
    return out
}

func runEmulation(_ paths: [String], level: Int32, crop: (Int, Int, Int, Int)?) {
    let formats = ["32", "32q6", "32q", "16", "15"].compactMap(StudyFormat.named)
    for path in paths {
        guard var img = loadARGB(path) else { print("cannot read \(path)"); continue }
        if let (cx, cy, cw, ch) = crop {
            var c = [UInt32](); c.reserveCapacity(cw * ch)
            for y in cy..<(cy + ch) { c.append(contentsOf: img.px[(y * img.w + cx)..<(y * img.w + cx + cw)]) }
            img = (c, cw, ch)
        }
        var line = "E \((path as NSString).lastPathComponent) \(img.w)x\(img.h) level \(level):"
        var base = 0, baseApple = 0
        for f in formats {
            let vals = img.px.map { f.pixel(fromARGB: $0) }
            let t0 = Date()
            let tiles = zrleTiles(vals, w: img.w, h: img.h, cp: f.cpixelBytes)
            let z = deflateSize(tiles, level: level)
            let appleTiles = zrleTiles(vals, w: img.w, h: img.h, cp: f.cpixelBytes, rawOnly: true)
            let appleZ = deflateBytes(appleTiles, level: level)
            let zApple = appleZ.count
            // Inflate time of the server-like stream (best of 5), as the app's ZRLE decoder pays it.
            var best = Double.infinity
            for _ in 0..<5 {
                let s = InflateStream()
                let ti = Date()
                _ = try? s.inflate(appleZ, maxOutputSize: appleTiles.count)
                best = min(best, Date().timeIntervalSince(ti))
            }
            let rawBytes = img.w * img.h * f.bytesPerPixel
            let zl = deflateSize(vals.flatMap { v in (0..<f.bytesPerPixel).map { UInt8((v >> (8 * UInt32($0))) & 0xff) } }, level: level)
            if f.name == "32" { base = z }
            if f.name == "32" { baseApple = zApple }
            line += String(format: " | %@: inflate %.1f ms; rawtiles %d (%.0f%%) besttiles %d (%.0f%%) zlib %d raw %d [%.1fs]", f.name, best * 1000,
                           zApple, Double(zApple) / Double(max(baseApple, 1)) * 100, z,
                           Double(z) / Double(max(base, 1)) * 100, zl, rawBytes, Date().timeIntervalSince(t0))
        }
        print(line)
    }
}

// MARK: - Decode benchmark

/// `--decode-bench a.png`: encodes the picture once per client pixel format the way macOS Screen
/// Sharing does (ZRLE, raw tiles, zlib level 1), then times the app's ZRLEDecoder on it (best of 10,
/// each run on a fresh decoder so the zlib stream starts clean).
func runDecodeBench(_ path: String) async {
    guard let img = loadARGB(path) else { print("cannot read \(path)"); return }
    let fb = Framebuffer(width: img.w, height: img.h)
    fb.withMutablePixels { buf, _, _ in
        img.px.withUnsafeBytes { src in buf.copyMemory(from: src) }
    }
    let rect = RFBRect(x: 0, y: 0, width: img.w, height: img.h)
    for format in WirePixelFormat.allCases {
        guard let encoded = try? MockZRLEEncoder(level: 1, forcedMode: .raw, format: format).encode(rect, from: fb).first else {
            print("encode failed"); return
        }
        var best = Double.infinity
        for _ in 0..<10 {
            let decoder = ZRLEDecoder()
            decoder.pixelFormat = format
            let (a, b) = PipeByteStream.makePair()
            try? await a.write(encoded.payload)
            let reader = RFBReader(stream: b, chunkSize: 1 << 26)
            let target = Framebuffer(width: img.w, height: img.h)
            let t0 = Date()
            do { try await decoder.decode(rect: rect, reader: reader, framebuffer: target) } catch { print("decode failed: \(error)"); return }
            best = min(best, Date().timeIntervalSince(t0))
            a.close()
        }
        print(String(format: "B %@ %@ %dx%d: %d bytes, ZRLE decode %.1f ms (best of 10)", (path as NSString).lastPathComponent,
                     format.rawValue, img.w, img.h, encoded.payload.count, best * 1000))
    }
}
