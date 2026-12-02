import Foundation
import HPCore
import RFBCore
import RFBMedia

// usage: hpprobe [--host H] [--port N] --env-file PATH [--out DIR] <command> [options]
// commands:
//   sectypes                 version + security types only, then close (no login)
//   login                    SRP login, record layer, framebuffer updates for --seconds
//   media                    login, then MediaStreamOptions (0x1c) and receive UDP media
// media options:
//   --video-mode M           also offer video stream 1 from AVConference mode M (default: audio only)
//   --msg-version V          0x1c message version (default 2)    --flags F   0x1c flags (default 0)
//   --display WxH            send SetDisplayConfiguration before SetEncodings
//   --seconds S              how long to stay after the offer (default 20)
//   --input                  send pointer moves during the media session and watch for updates
//   --key KEYSYM@SEC         press and release KEYSYM (hex) SEC seconds after the offer
//   --no-rtcp                do not send receiver reports
// The env file holds DUOVNC_USER and DUOVNC_PASS; their values are never printed.

var args = Array(CommandLine.arguments.dropFirst())
func opt(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
func flag(_ name: String) -> Bool { if let i = args.firstIndex(of: name) { args.remove(at: i); return true }; return false }

let host = opt("--host") ?? "127.0.0.1"
let port = UInt16(opt("--port") ?? "5900")!
let envFile = opt("--env-file")
let outDir = opt("--out") ?? FileManager.default.currentDirectoryPath
let seconds = Double(opt("--seconds") ?? "20")!
let videoMode = opt("--video-mode").map { Int64($0)! }
let msgVersion = UInt16(opt("--msg-version") ?? "2")!
let mediaFlags = UInt32(opt("--flags") ?? "0")!
let displayArg = opt("--display")
let inputTest = flag("--input")
let keyArg = opt("--key")
let noRTCP = flag("--no-rtcp")
let logRects = flag("--log-rects")
let videoRTCP = flag("--video-rtcp")
let setDisplay = opt("--set-display")
let ownOffer = opt("--own-offer")  // any value: send the app's offers (RFBMedia) instead of AVConference's
let tag = opt("--tag") ?? "run"
let clientInitArg = opt("--client-init") ?? "0x81"
// The agent sends media from <server addr>:5900.. to <client addr>:5900..; over loopback both ends would be
// 127.0.0.1:5900, so connect from 127.0.0.1 to another local address of this Mac (--host) instead.
let sourceAddr = opt("--source")
let udpBase = UInt16(opt("--udp-base") ?? "5900")!
let command = args.first ?? "sectypes"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
logPath = "\(outDir)/\(tag).log"

func readEnv(_ path: String) -> [String: String] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read env file") }
    var out: [String: String] = [:]
    for raw in text.split(whereSeparator: \.isNewline) {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
        guard let eq = line.firstIndex(of: "=") else { continue }
        var v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        if v.count >= 2, let f = v.first, f == v.last, f == "\"" || f == "'" { v = String(v.dropFirst().dropLast()) }
        out[line[..<eq].trimmingCharacters(in: .whitespaces)] = v
    }
    return out
}

// MARK: - Handshake

let conn = Conn(host: host, port: port, source: sourceAddr)
log("connected from local port \(conn.localPort)")
let version = String(decoding: try conn.read(12), as: UTF8.self)
log("server version \(version.debugDescription)")
conn.sendRaw(Array("RFB 003.889\n".utf8))
let typeCount = Int(try conn.u8())
let types = try conn.read(typeCount)
log("security types \(types)")
if command == "sectypes" { conn.close(); flushLog(); exit(0) }

guard let envFile else { fail("--env-file is required") }
let env = readEnv(envFile)
guard let user = env["DUOVNC_USER"], let pass = env["DUOVNC_PASS"] else { fail("env file needs DUOVNC_USER and DUOVNC_PASS") }

var wrapKey: [UInt8]
if command == "legacy" {
    // Type 33, RSA1 authtype 1: the login this project ships (AES-128-ECB credentials under an RSA-wrapped key).
    conn.sendRaw([33] + AppleSRPLogin.keyRequest)
    let kl = Int(try conn.u32())
    let spkiLegacy = try AppleSRPLogin.parseKeyPacket(try conn.read(kl))
    let aesKey = randomBytes(16)
    func field(_ s: String) -> [UInt8] { let u = Array(s.utf8); return u + [0] + randomBytes(64 - u.count - 1) }
    let creds = try aesECB(field(user) + field(pass), key: aesKey, encrypt: true)
    let wrappedKey = try AppleSRPLogin.rsaEncrypt(aesKey, spki: spkiLegacy)
    var content: [UInt8] = [1, 0] + Array("RSA1".utf8) + [0, 1] + creds + [0, 1] + wrappedKey
    var w = Writer(); w.u32(UInt32(content.count)); w.raw(content)
    conn.sendRaw(w.bytes)
    content = []
    let ack = try conn.read(4), res = try conn.u32()
    log("legacy login: ack \(hexString(ack)) result \(res)")
    guard res == 0 else { fail("legacy login failed") }
    wrapKey = aesKey
} else {
    // Type 33, RSA1 authtype 2 (SRP). Selection byte and key request in one segment.
    conn.sendRaw([33] + AppleSRPLogin.keyRequest)
    let keyLen = Int(try conn.u32())
    let keyPacket = try conn.read(keyLen)
    let spki = try AppleSRPLogin.parseKeyPacket(keyPacket)
    log("server RSA key: \(spki.count) bytes DER")
    let identity = AppleSRPLogin.identity(username: user)
    let rsaCT = try AppleSRPLogin.rsaEncrypt(identity, spki: spki)
    conn.sendRaw(AppleSRPLogin.packet1(rsaCiphertext: rsaCT))
    let chLen = Int(try conn.u32())
    let chBytes = try conn.read(chLen)
    let challenge: AppleSRPLogin.Challenge
    do { challenge = try AppleSRPLogin.parseChallenge(chBytes) } catch {
        fail("cannot parse SRP challenge (\(chLen) bytes): \(hexString(chBytes.prefix(32)))")
    }
    log("SRP challenge: step \(challenge.step) N \(challenge.N.count * 8) bit g \(hexString(challenge.g)) salt \(challenge.salt.count) B \(challenge.B.count) iterations \(challenge.iterations) options \"\(challenge.options)\"")
    guard challenge.N == SRPClient.rfc5054_4096, challenge.g == [5] else { fail("unexpected SRP group") }
    let srp = try SRPClient(hash: .sha512, N: challenge.N, g: challenge.g)
    let derived = pbkdf2SHA512(password: Array(pass.utf8), salt: challenge.salt, iterations: UInt32(challenge.iterations), length: 128)
    let session = try srp.session(identity: [], password: derived, salt: challenge.salt, B: challenge.B, a: randomBytes(32))
    let inner = AppleSRPLogin.packet2Inner(A: session.A, M1: session.M1, options: challenge.options, clientRandom: randomBytes(16))
    conn.sendRaw(AppleSRPLogin.packet2(inner: inner, trailer: []))
    let prLen = Int(try conn.u32())
    let prBytes = try conn.read(prLen)
    log("proof packet head: \(hexString(prBytes.prefix(16)))")
    log("server proof packet: \(prLen) bytes")
    let proof = try AppleSRPLogin.parseProof(prBytes)
    let result = try conn.u32()
    log("M2 \(proof.M2 == session.expectedM2 ? "verified" : "MISMATCH"), SecurityResult \(result)")
    guard result == 0, proof.M2 == session.expectedM2 else { fail("login failed") }
    wrapKey = initialWrapKey(sessionKey: session.K)
}
let tLogin = now()

// ClientInit flags: bit 0x40 asks for the session-select phase (screensharingd: tbnz flags, #6), which a
// non-console account then has to answer; 0x81 skips it.
let clientInitFlags = UInt8(clientInitArg.replacingOccurrences(of: "0x", with: ""), radix: 16)!
conn.sendRaw([clientInitFlags])
var fbWidth = try conn.u16(), fbHeight = try conn.u16()
let pf = try conn.read(16)
let nameLen = Int(try conn.u32())
let nameBytes = try conn.read(nameLen)
log("ServerInit \(fbWidth)x\(fbHeight) bpp \(pf[0]) name \(nameLen) bytes")
// With ClientInit 0xC1, macOS appends `u16 len || len bytes` (u16 1, u32 5, u32 0, 64-byte host name) to ServerInit.
if clientInitFlags & 0x40 != 0 {
    let extLen = try conn.u16()
    let ext = try conn.read(extLen)
    log("ServerInit extension: \(extLen) bytes, head \(hexString(ext.prefix(10)))")
}

// Cleartext prelude: ViewerInfo, SetEncryption(1), SetEncryption(2), all at once.
conn.sendRaw(Msg.viewerInfo() + [UInt8](AppleMessages.startEncryption) + [UInt8](AppleMessages.confirmEncryption))

// MARK: - Server message loop

var fbUpdates = 0, fbRects = 0, fbBytes = 0
var updateLog: [(t: Double, rects: Int, bytes: Int, area: Int)] = []
var answerReceived: [UInt8]?
var mediaAnnounce: [UInt8]?
let stateLock = NSLock()
var lastUpdateRects: [(Int, Int, Int, Int)] = []

func handleRekey(_ payload: [UInt8]) throws {
    let r = try AppleRecordCipher.unwrapRekey(payload, wrapKey: wrapKey)
    let generation = UInt32(payload[0]) << 24 | UInt32(payload[1]) << 16 | UInt32(payload[2]) << 8 | UInt32(payload[3])
    wrapKey = r.key
    if conn.rx == nil {
        conn.rx = try AppleRecordCipher(key: r.key, iv: r.iv, encrypt: false)
        conn.tx = try AppleRecordCipher(key: r.key, iv: r.iv, encrypt: true)
        log("rekey generation \(generation): record layer on")
    } else {
        try conn.rx!.rekey(key: r.key, iv: r.iv)
        try conn.tx!.rekey(key: r.key, iv: r.iv)
        log("rekey generation \(generation): keys rotated")
    }
}

/// Reads a u16-prefixed rectangle payload.
func prefixed() throws -> [UInt8] { try conn.read(conn.u16()) }

func readMessage() throws {
    let type = try conn.u8()
    switch type {
    case 0:
        _ = try conn.u8()
        let n = try conn.u16()
        var bytes = 0, area = 0
        var rects: [(Int, Int, Int, Int)] = []
        for _ in 0..<n {
            let x = try conn.u16(), y = try conn.u16(), w = try conn.u16(), h = try conn.u16()
            let enc = try conn.i32()
            switch enc {
            case 16, 6:
                let len = Int(try conn.u32()); _ = try conn.read(len); bytes += len; area += w * h; rects.append((x, y, w, h))
            case 0:
                let len = w * h * Int(pf[0] / 8); _ = try conn.read(len); bytes += len; area += w * h; rects.append((x, y, w, h))
            case 0x44f:
                // In the clear the 36-byte payload follows directly; check for a u16 length just in case.
                let first = try conn.read(2)
                let payload: [UInt8] = first == [0, 36] ? try conn.read(36) : first + (try conn.read(34))
                try handleRekey(payload)
            case 0x3f2:
                let p = try prefixed(); mediaAnnounce = p
                log("media message 0x3f2 rect \(x),\(y) \(w)x\(h) (\(p.count) bytes): \(hexString(p.prefix(48)))")
                // Version 2 carries the answer: the AVConference answers follow a 16-byte header.
                if p.count > 16 && p[1] == 2 { answerReceived = p }
            case 0x451, 0x453, 0x455, 0x456:
                let p = try prefixed()
                log(String(format: "pseudo 0x%x rect %d,%d %dx%d payload %d: %@", enc, x, y, w, h, p.count, hexString(p.prefix(96))))
                if enc == 0x451 { fbWidth = max(fbWidth, w); fbHeight = max(fbHeight, h) }
            case 0x450:
                _ = try conn.u32(); let cl = Int(try conn.u32()); _ = try conn.read(cl)
            case -239:
                _ = try conn.read(w * h * 4 + (w + 7) / 8 * h)
            case -223:
                fbWidth = w; fbHeight = h; log("desktop size \(w)x\(h)")
            default:
                let rest = conn.rx != nil ? conn.discardRestOfRecord() : []
                log(String(format: "unknown encoding 0x%x (%d) rect %d,%d %dx%d, dropped %d bytes: %@", enc, enc, x, y, w, h, rest.count, hexString(rest.prefix(64))))
            }
        }
        if !rects.isEmpty {
            stateLock.lock()
            fbUpdates += 1; fbRects += rects.count; fbBytes += bytes
            updateLog.append((now(), rects.count, bytes, area)); lastUpdateRects = rects
            if logRects { log("update: " + rects.map { "\($0.0),\($0.1) \($0.2)x\($0.3)" }.joined(separator: "; ") + " \(bytes) B") }
            stateLock.unlock()
        }
    case 2: log("bell")
    case 3:
        _ = try conn.read(3); let l = Int(try conn.u32()); _ = try conn.read(l); log("ServerCutText \(l) bytes")
    case 0x1c:
        // MediaStreamOptions answer: same 4-byte prefix as the offer, size = total - 4.
        _ = try conn.u8()
        let size = try conn.u16()
        let body = try conn.read(size)
        let rest = conn.rx != nil ? conn.discardRestOfRecord() : []
        answerReceived = [0x1c, 0, UInt8(size >> 8), UInt8(size & 0xff)] + body + rest
        log("MediaStreamOptions answer 0x1c: size \(size) (+\(rest.count) left in record)")
    default:
        let rest = conn.rx != nil ? conn.discardRestOfRecord() : []
        log(String(format: "server message 0x%02x, %d bytes: %@", type, rest.count, hexString(rest.prefix(96))))
        if conn.rx == nil { fail("unknown cleartext message; cannot resync") }
    }
}

// Wait for the rekey in the clear (give up after 10 s).
Thread.detachNewThread { pause(10); if conn.rx == nil { log("no rekey within 10 s"); flushLog(); exit(4) } }
while conn.rx == nil { try readMessage() }
log(String(format: "record layer on %.3f s after login", now() - tLogin))

if let d = displayArg {
    let p = d.split(separator: "x").map { Int($0)! }
    conn.send(Msg.displayConfiguration(width: p[0] * 2, height: p[1] * 2, scaledWidth: p[0], scaledHeight: p[1]))
    log("sent SetDisplayConfiguration \(d)")
}
conn.send(Msg.setPixelFormat32())
let encodings: [Int32] = [16, 6, 0, 1010, 0x451, 0x44f]
conn.send(Msg.setEncodings(encodings))
if let sd = setDisplay {
    // SetDisplay (0x0d): `0d || u8 combine_all || u16 0 || u32 display_id`.
    let id = UInt32(sd)!
    var w = Writer(); w.u8(0x0d); w.u8(id == 0 ? 1 : 0); w.u16(0); w.u32(id)
    conn.send(w.bytes)
    log("sent SetDisplay \(hexString(w.bytes))")
}
conn.send(Msg.updateRequest(incremental: false, w: fbWidth, h: fbHeight))
conn.send(Msg.autoUpdate(w: fbWidth, h: fbHeight))
log("sent SetPixelFormat, SetEncodings \(encodings), FramebufferUpdateRequest, AutoFrameBufferUpdate")

var finishing = false
let reader = Thread {
    do { while true { try readMessage() } } catch _ where finishing { return } catch is ConnectionClosed {
        log("server closed the connection"); flushLog(); exit(2)
    } catch { log("reader error: \(error)"); flushLog(); exit(3) }
}
reader.start()

func pause(_ s: Double) { Thread.sleep(forTimeInterval: s) }
func requestLoop(until end: Double) {
    // Incremental requests every 100 ms on top of the auto-update, as a classic client would.
    while now() < end {
        conn.send(Msg.updateRequest(incremental: true, w: fbWidth, h: fbHeight))
        pause(0.1)
    }
}
func rate(since start: Double) -> String {
    stateLock.lock(); defer { stateLock.unlock() }
    let u = updateLog.filter { $0.t >= start }
    let dur = max(0.001, now() - start)
    let bytes = u.reduce(0) { $0 + $1.bytes }
    return String(format: "%d updates (%.1f/s), %d rects, %.0f kB (%.0f kbit/s)", u.count, Double(u.count) / dur,
                  u.reduce(0) { $0 + $1.rects }, Double(bytes) / 1000, Double(bytes) * 8 / 1000 / dur)
}

let tBase = now()
requestLoop(until: tBase + (command == "login" ? seconds : 5))
log("framebuffer before media: " + rate(since: tBase))
if command == "login" || command == "legacy" { conn.close(); flushLog(); exit(0) }

// MARK: - Media

let tcpLocal = conn.localPort
var udpPorts: [UDPPort] = []
var mediaStats: [UInt16: (packets: Int, bytes: Int, rtcp: Int, sizes: [Int], first: Double?, last: Double)] = [:]
let mediaLock = NSLock()
let audioKeyV2S = randomBytes(46), audioKeyS2V = randomBytes(46)
let videoKeyV2S = randomBytes(46), videoKeyS2V = randomBytes(46)
let audioRx = SRTPReceiver(keys: SRTPKeys(blob: audioKeyS2V))
let videoRx = SRTPReceiver(keys: SRTPKeys(blob: videoKeyS2V))
let audioTx = SRTPSender(keys: SRTPKeys(blob: audioKeyV2S))
let videoTx = SRTPSender(keys: SRTPKeys(blob: videoKeyV2S))
var serverVideoSSRC: UInt32?
var serverVideoPeer: sockaddr_in?
var audioPayloads: [[UInt8]] = []
var audioArrivals: [(t: Double, seq: UInt16, ts: UInt32, size: Int)] = []
var serverAudioSSRC: UInt32?
var serverAudioPeer: sockaddr_in?
var srtpFailures = 0
var rtcpSeen: [String] = []

func handleUDP(localPort: UInt16, _ p: [UInt8], from: sockaddr_in) {
    mediaLock.lock(); defer { mediaLock.unlock() }
    var s = mediaStats[localPort] ?? (0, 0, 0, [], nil, 0)
    let isRTCP = p.count > 1 && (192...223).contains(p[1])
    if s.first == nil { log("first UDP packet on local port \(localPort) from \(describe(from)): \(p.count) bytes, byte1 \(p.count > 1 ? p[1] : 0)") }
    s.first = s.first ?? now(); s.last = now()
    if isRTCP { s.rtcp += 1 } else { s.packets += 1; s.bytes += p.count; if s.sizes.count < 100000 { s.sizes.append(p.count) } }
    mediaStats[localPort] = s
    if isRTCP {
        for rx in [audioRx, videoRx] {
            if let clear = try? rx.unprotectRTCP(p) {
                if rx === videoRx, clear.count >= 8 {
                    serverVideoSSRC = UInt32(clear[4]) << 24 | UInt32(clear[5]) << 16 | UInt32(clear[6]) << 8 | UInt32(clear[7])
                    serverVideoPeer = from
                }
                if rtcpSeen.count < 20 { rtcpSeen.append("port \(localPort) PT \(clear[1]) len \(clear.count): \(hexString(clear.prefix(48)))") }
                break
            }
        }
        return
    }
    if let (h, payload) = try? audioRx.unprotectRTP(p) {
        if serverAudioSSRC == nil {
            serverAudioSSRC = h.ssrc; serverAudioPeer = from
            log("audio SRTP ok: PT \(h.payloadType) ssrc \(String(format: "%08x", h.ssrc)) seq \(h.sequence) payload \(payload.count): \(hexString(payload.prefix(24)))")
        }
        audioPayloads.append(payload)
        audioArrivals.append((now(), h.sequence, h.timestamp, p.count))
    } else if let (h, payload) = try? videoRx.unprotectRTP(p) {
        if s.packets == 1 { log("video SRTP ok: PT \(h.payloadType) ssrc \(String(format: "%08x", h.ssrc)) payload \(payload.count): \(hexString(payload.prefix(16)))") }
    } else {
        srtpFailures += 1
        if srtpFailures <= 3 { log("SRTP auth failed for packet of \(p.count) bytes on port \(localPort): \(hexString(p.prefix(16)))") }
    }
}

// The agent sends audio to <client>:5900 and video to <client>:5901 (its log: "remoteAddress ... port 5900").
for p in [udpBase, udpBase &+ 1, udpBase &+ 2] {
    if let u = UDPPort(port: p, address: sourceAddr ?? "127.0.0.1") { udpPorts.append(u); u.start { handleUDP(localPort: p, $0, from: $1) } }
    else { log("could not bind UDP \(p)") }
}
log("listening on UDP \(udpPorts.map(\.port))")

guard let audioNeg = AVC.Negotiator(mode: 8) else { fail("no AVConference audio negotiator") }
var audioOffer = audioNeg.offer
log("audio offer (AVConference mode 8): \(audioOffer.count) bytes\n" + describeAVCBlob(audioOffer))
var videoNeg: AVC.Negotiator?
var videoOffer: [UInt8] = []
if let vm = videoMode {
    videoNeg = AVC.Negotiator(mode: vm)
    videoOffer = videoNeg?.offer ?? []
    log("video offer (AVConference mode \(vm)): \(videoOffer.count) bytes")
}
/// Checks that the app's offer (RFBMedia) has the same fields and values as AVConference's, given the
/// same SSRC and NTP time (field 9's entries come in a different order each time, so compare multisets).
func compareOwn(_ avcOffer: [UInt8], video: Bool) {
    func blob(_ offer: [UInt8]) -> [UInt8]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(offer), format: nil) as? [String: Any],
              let d = plist["avcMediaStreamNegotiatorMediaBlob"] as? Data else { return nil }
        return zlibInflate(Array(d))
    }
    guard let theirs = blob(avcOffer) else { return }
    let f = protoFields(theirs)
    let inner = protoFields(f[video ? 5 : 3]?.first?.bytes ?? [])
    let ssrc = UInt32(inner[1]?.first?.int ?? 0), ntp = f[13]?.first?.int ?? 0
    let endpoint = MediaOffer.Endpoint(model: "iPhone17,1", osBuild: "23A341")
    let mineOffer = video ? MediaOffer.video(ssrc: ssrc, ntp: ntp, endpoint: endpoint) : MediaOffer.audio(ssrc: ssrc, ntp: ntp, endpoint: endpoint)
    guard let mine = blob(mineOffer) else { return }
    func canon(_ b: [UInt8]) -> [String] {
        protoFields(b).flatMap { k, vs in vs.map { "\(k):" + ($0.int.map { String($0) } ?? hexString($0.bytes ?? [])) } }.sorted()
    }
    log("app \(video ? "video" : "audio") offer vs AVConference: \(canon(mine) == canon(theirs) ? "same fields and values" : "DIFFERENT")")
}
compareOwn(audioOffer, video: false)
if videoMode == 1 { compareOwn(videoOffer, video: true) }
if ownOffer != nil {
    let endpoint = MediaOffer.Endpoint(model: "iPhone17,1", osBuild: "23A341")
    audioOffer = MediaOffer.audio(ssrc: .random(in: 1...UInt32.max), ntp: MediaOffer.ntp(), endpoint: endpoint)
    videoOffer = MediaOffer.video(ssrc: .random(in: 1...UInt32.max), ntp: MediaOffer.ntp(), endpoint: endpoint)
    log("using the app's offers: audio \(audioOffer.count) bytes, video \(videoOffer.count) bytes")
}
var mso = MediaStreamOptions(sessionID: UUID(), audioKeys: (audioKeyV2S, audioKeyS2V), audioOffer: audioOffer,
                             videoKeys: (videoKeyV2S, videoKeyS2V), videoOffer: videoOffer)
mso.version = msgVersion
mso.flags = mediaFlags
let offerMsg = mso.encoded()
try? Data(offerMsg).write(to: URL(fileURLWithPath: "\(outDir)/\(tag)-offer.bin"))
let tOffer = now()
conn.send(offerMsg)
log(String(format: "offer epoch %.3f", tOffer))
log("sent MediaStreamOptions: \(offerMsg.count) bytes, version \(msgVersion), flags \(mediaFlags), audio \(audioOffer.count), video1 \(videoOffer.count)")

// Receiver reports on the audio stream once packets arrive.
var rtcpSent = 0
if videoRTCP {
    // Receiver report plus a PLI (RFC 4585 PSFB FMT 1) and a legacy FIR (PT 192) on the video port, once a second.
    Thread.detachNewThread {
        let mySSRC = UInt32.random(in: 1...UInt32.max)
        while true {
            pause(1)
            mediaLock.lock(); let ssrc = serverVideoSSRC, peer = serverVideoPeer; mediaLock.unlock()
            guard let ssrc, let peer, udpPorts.count > 1 else { continue }
            var w = Writer()
            w.u8(0x81); w.u8(201); w.u16(7); w.u32(mySSRC)
            w.u32(ssrc); w.u32(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0)
            w.u8(0x81); w.u8(206); w.u16(2); w.u32(mySSRC); w.u32(ssrc)
            w.u8(0x80); w.u8(192); w.u16(1); w.u32(ssrc)
            udpPorts[1].send(videoTx.protectRTCP(w.bytes), to: peer)
        }
    }
}
if !noRTCP {
    Thread.detachNewThread {
        let mySSRC = UInt32.random(in: 1...UInt32.max)
        while true {
            pause(1)
            mediaLock.lock(); let ssrc = serverAudioSSRC, peer = serverAudioPeer; mediaLock.unlock()
            guard let ssrc, let peer, let sock = udpPorts.first else { continue }
            var w = Writer()
            w.u8(0x81); w.u8(201); w.u16(7); w.u32(mySSRC)
            w.u32(ssrc); w.u32(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0)
            sock.send(audioTx.protectRTCP(w.bytes), to: peer)
            rtcpSent += 1
        }
    }
}

// KEYSYM[+KEYSYM...]@SEC[,SEC...][;...]: press the keys in order, release in reverse, at each time.
for k in (keyArg ?? "").split(separator: ";") {
    let parts = k.split(separator: "@")
    let syms = parts[0].split(separator: "+").map { UInt32($0.replacingOccurrences(of: "0x", with: ""), radix: 16)! }
    let times = (parts.count > 1 ? parts[1].split(separator: ",").map { Double($0)! } : [5])
    Thread.detachNewThread {
        var last = 0.0
        for at in times {
            pause(at - last); last = at
            for s in syms { conn.send(Msg.key(s, down: true)); pause(0.03) }
            for s in syms.reversed() { conn.send(Msg.key(s, down: false)); pause(0.03) }
            log("sent keys \(syms.map { String(format: "0x%x", $0) }.joined(separator: "+"))")
        }
    }
}

var answerLogged = false
let tEnd = tOffer + seconds
var inputSentAt: Double?
var inputTarget: (Int, Int)?
var lastReport = now()
while now() < tEnd {
    conn.send(Msg.updateRequest(incremental: true, w: fbWidth, h: fbHeight))
    if !answerLogged, let a = answerReceived {
        answerLogged = true
        try? Data(a).write(to: URL(fileURLWithPath: "\(outDir)/\(tag)-answer.bin"))
        log(String(format: "answer after %.3f s: %d bytes: %@", now() - tOffer, a.count, hexString(a.prefix(160))))
        let marker = Array("bplist00".utf8)
        var starts: [Int] = []
        var idx = 0
        while idx + 8 <= a.count { if Array(a[idx..<(idx + 8)]) == marker { starts.append(idx) }; idx += 1 }
        log("answer header (\(starts.first ?? 0) bytes): \(hexString(a.prefix(starts.first ?? 16)))")
        for (i, st) in starts.enumerated() {
            let e = i + 1 < starts.count ? starts[i + 1] : a.count
            let blob = Array(a[st..<e])
            log("answer blob \(i) at \(st), \(blob.count) bytes:\n" + describeAVCBlob(blob))
        }
        // `a` is the 1010 rectangle's payload; RFBMedia parses it like the app does.
        if case .answer(let audio, let v1, let v2)? = MediaMessage.parse(a) {
            log("answer: audio \(audio.count) video1 \(v1.count) video2 \(v2.count); audio settings \(MediaMessage.audioSettings(audio).map { String(describing: $0.sorted { $0.key < $1.key }) } ?? "nil")")
            if ownOffer == nil { log("client audio negotiator: " + audioNeg.setAnswer(audio).prefix(200)) }
        }
    }
    if inputTest, now() - tOffer > 6, inputSentAt == nil {
        let x = fbWidth / 3, y = fbHeight / 3
        inputTarget = (x, y)
        stateLock.lock(); lastUpdateRects = []; stateLock.unlock()
        conn.send(Msg.pointer(x: x, y: y))
        inputSentAt = now()
        log("sent PointerEvent to \(x),\(y)")
    }
    if now() - lastReport >= 2 {
        lastReport = now()
        mediaLock.lock()
        let summary = mediaStats.sorted { $0.key < $1.key }.map { "udp \($0.key): rtp \($0.value.packets) (\($0.value.bytes) B) rtcp \($0.value.rtcp)" }.joined(separator: "; ")
        let ap = audioPayloads.count
        mediaLock.unlock()
        log("t+\(Int(now() - tOffer))s fb: " + rate(since: now() - 2) + " | " + (summary.isEmpty ? "no UDP yet" : summary) + " | audio decrypted \(ap), rtcp sent \(rtcpSent)")
    }
    pause(0.1)
}
log("framebuffer during media (from offer): " + rate(since: tOffer))
finishing = true
if let t = inputSentAt { log(String(format: "pointer test: sent at +%.1f s", t - tOffer)) }
conn.close()

// MARK: - Results

mediaLock.lock()
for (p, s) in mediaStats.sorted(by: { $0.key < $1.key }) {
    let sizes = s.sizes.sorted()
    let dur = max(0.001, s.last - (s.first ?? s.last))
    log("UDP \(p): \(s.packets) RTP, \(s.rtcp) RTCP, \(s.bytes) bytes in \(String(format: "%.1f", dur)) s = \(String(format: "%.1f", Double(s.bytes) * 8 / 1000 / dur)) kbit/s; size min \(sizes.first ?? 0) median \(sizes.isEmpty ? 0 : sizes[sizes.count / 2]) max \(sizes.last ?? 0)")
}
if let first = mediaStats.values.compactMap(\.first).min() { log(String(format: "first media packet %.3f s after the offer", first - tOffer)) }
log("SRTP failures \(srtpFailures)")
for r in rtcpSeen { log("RTCP " + r) }
if audioArrivals.count > 2 {
    let gaps = zip(audioArrivals.dropFirst(), audioArrivals).map { $0.t - $1.t }.sorted()
    let tsSteps = Set(zip(audioArrivals.dropFirst(), audioArrivals).map { Int($0.ts) - Int($1.ts) })
    log(String(format: "audio inter-arrival ms: p50 %.1f p95 %.1f max %.1f; timestamp steps %@", gaps[gaps.count / 2] * 1000,
               gaps[Int(Double(gaps.count) * 0.95)] * 1000, gaps.last! * 1000, String(describing: tsSteps.sorted().prefix(8))))
}
let payloads = audioPayloads
mediaLock.unlock()

if !payloads.isEmpty {
    try? Data(payloads.map { p -> [UInt8] in [UInt8(p.count >> 8), UInt8(p.count & 0xff)] + p }.flatMap { $0 })
        .write(to: URL(fileURLWithPath: "\(outDir)/\(tag)-audio-payloads.bin"))
    let sizes = payloads.map(\.count).sorted()
    log("audio payload bytes: min \(sizes.first!) median \(sizes[sizes.count / 2]) max \(sizes.last!)")
    mediaLock.lock()
    let nonSilent = audioArrivals.enumerated().filter { $0.element.size > 26 }.map { String(format: "%.2f", $0.element.t - tOffer) }
    mediaLock.unlock()
    log("packets larger than 26 bytes: \(nonSilent.count), at +s: \(nonSilent.prefix(40).joined(separator: " "))")
    for (name, asc, sbr) in [("eld-sbr", "f8e65132e000", true), ("eld", "f8e65000", false)] {
        do {
            let dec = try AACELDDecoder(audioSpecificConfig: hexBytes(asc), sbr: sbr)
            var pcm: [Float] = []
            var errors = 0
            for p in payloads { do { pcm += try dec.decode(p) } catch { errors += 1 } }
            let peak = pcm.map { abs($0) }.max() ?? 0
            let rms = pcm.isEmpty ? 0 : sqrt(pcm.map { $0 * $0 }.reduce(0, +) / Float(pcm.count))
            let path = "\(outDir)/\(tag)-audio-\(name).wav"
            try wavData(interleaved: pcm, sampleRate: 48000, channels: 2).write(to: URL(fileURLWithPath: path))
            log(String(format: "decoded %@ (%@): %d frames (%.2f s), %d errors, peak %.4f rms %.5f -> %@", name, asc, pcm.count / 2,
                       Double(pcm.count) / 2 / 48000, errors, peak, rms, path))
        } catch { log("decoder \(name): \(error)") }
    }
}
flushLog()
