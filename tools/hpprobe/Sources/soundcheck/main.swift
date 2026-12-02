import Foundation
import RFBCore
import RFBMedia

// usage: soundcheck --host ADDR --source ADDR --env-file PATH [--seconds S] [--out FILE.wav]
//
// Runs the app's own sound path against a real Mac: RFBClient with the encrypted session, then the
// media offer built by RFBMedia (no AVConference), AudioReceiver on UDP 5900/5901, PCM to a WAV file.
// On one Mac over loopback both ends would be 127.0.0.1:5900, so connect from --source (127.0.0.1)
// to another address of the same Mac (--host). Starts at most one media session per run. The env file
// holds DUOVNC_USER and DUOVNC_PASS; their values are never printed.

var args = Array(CommandLine.arguments.dropFirst())
func opt(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func say(_ s: String) { print(String(format: "[%.3f] ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)) + s); fflush(stdout) }

guard let host = opt("--host"), let source = opt("--source"), let envPath = opt("--env-file") else {
    print("usage: soundcheck --host ADDR --source ADDR --env-file PATH [--seconds S] [--out FILE.wav]"); exit(64)
}
let seconds = Double(opt("--seconds") ?? "10")!
let outPath = opt("--out")
var env: [String: String] = [:]
for line in ((try? String(contentsOfFile: envPath, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline) {
    guard let eq = line.firstIndex(of: "=") else { continue }
    env[String(line[..<eq]).trimmingCharacters(in: .whitespaces)] = String(line[line.index(after: eq)...])
        .trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
}
guard let user = env["DUOVNC_USER"], let pass = env["DUOVNC_PASS"] else { print("env file needs DUOVNC_USER, DUOVNC_PASS"); exit(64) }

/// A blocking TCP socket bound to a chosen source address, as a ByteStream.
final class SocketStream: ByteStream, @unchecked Sendable {
    let fd: Int32
    let queue = DispatchQueue(label: "soundcheck.read")
    init(host: String, source: String, port: UInt16) {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var src = sockaddr_in(); src.sin_family = sa_family_t(AF_INET); src.sin_addr.s_addr = inet_addr(source)
        var dst = sockaddr_in(); dst.sin_family = sa_family_t(AF_INET); dst.sin_addr.s_addr = inet_addr(host); dst.sin_port = port.bigEndian
        let len = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafePointer(to: &src, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }) == 0,
              withUnsafePointer(to: &dst, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) } }) == 0
        else { print("connect failed: \(String(cString: strerror(errno)))"); exit(1) }
        var one: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, 4)
    }
    func read(maxLength: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { c in
            queue.async { [fd] in
                var buf = [UInt8](repeating: 0, count: max(1, min(maxLength, 1 << 20)))
                let n = Darwin.read(fd, &buf, buf.count)
                if n <= 0 { c.resume(throwing: RFBError.connectionClosed) } else { c.resume(returning: Data(buf.prefix(n))) }
            }
        }
    }
    func write(_ data: Data) async throws {
        var off = 0
        let bytes = [UInt8](data)
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
            if n <= 0 { throw RFBError.connectionClosed }
            off += n
        }
    }
    func close() { shutdown(fd, SHUT_RDWR) }
}

func describe(_ m: MediaMessage?) -> String {
    guard let m else { return "unparsed" }
    guard case .answer(let a, let v1, let v2) = m else { return String(describing: m) }
    let settings = MediaMessage.audioSettings(a).map { String(describing: $0.sorted { $0.key < $1.key }) } ?? "-"
    return "answer audio \(a.count) video1 \(v1.count) video2 \(v2.count), audio settings \(settings)"
}

final class PCM: @unchecked Sendable {
    let lock = NSLock()
    var samples: [Float] = []
    func add(_ s: [Float]) { lock.withLock { samples += s } }
}

var cfg = RFBClientConfiguration.standard(host: host, credential: .macAccount(username: user, password: pass))
cfg.appleEncryptedSession = true
let client = RFBClient(configuration: cfg, stream: SocketStream(host: host, source: source, port: 5900))
let pcm = PCM()
let negotiator = SoundNegotiator(endpoint: MediaOffer.Endpoint(model: "iPhone17,1", osBuild: "23A341"))
var receiver: AudioReceiver?
var announced = false
var offeredAt: Date?
var pictures = 0

let info = try await client.connect()
say("connected \(info.width)x\(info.height), encrypted session \(client.isAppleEncryptedSession)")
let events = Task {
    for await e in client.events {
        switch e {
        case .framebufferUpdated: pictures += 1
        case .appleMedia(let p):
            let m = MediaMessage.parse(p)
            say("media message: " + describe(m))
            guard let m else { break }
            if case .announcement = m { announced = true }
            if negotiator.handle(m, now: Date()) {
                let r = try AudioReceiver(toViewerKey: negotiator.audioToViewer, toServerKey: negotiator.audioToServer) { pcm.add($0) }
                try r.start()
                receiver = r
                say("receiving on UDP 5900/5901")
            }
        case .closed(let err): say("closed \(String(describing: err))"); return
        default: break
        }
    }
}
// Like the app: offer once the picture is up and the Mac's input warm-up (2.5 s) passed.
let deadline = Date().addingTimeInterval(15)
while (!announced || pictures == 0) && Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
guard announced else { say("no media announcement"); exit(2) }
try await Task.sleep(nanoseconds: 2_500_000_000)
let offer = negotiator.makeOffer(now: Date())
offeredAt = Date()
client.sendAppleMedia(offer)
say(String(format: "offer sent: %d bytes (epoch %.3f)", offer.count, offeredAt!.timeIntervalSince1970))
let end = Date().addingTimeInterval(seconds)
var lastState = ""
while Date() < end {
    try await Task.sleep(nanoseconds: 250_000_000)
    let s = receiver?.stats
    if let f = negotiator.check(now: Date(), firstAudioAt: s?.firstAudioAt, videoBytes: s?.videoBytes ?? 0) { say("failure: \(f)") }
    let state = String(describing: negotiator.state)
    if state != lastState { say("state \(state)"); lastState = state }
}
let stats = receiver?.stats ?? AudioReceiver.Stats()
say("stats: audio packets \(stats.audioPackets), bytes \(stats.audioBytes), rtcp \(stats.rtcpPackets), rejected \(stats.rejectedPackets), video bytes \(stats.videoBytes), decode errors \(stats.decodeErrors), reports sent \(stats.reportsSent), pictures \(pictures)")
if let first = stats.firstAudioAt, let offeredAt { say(String(format: "first audio %.3f s after the offer", first.timeIntervalSince(offeredAt))) }
receiver?.stop()
client.disconnect()
events.cancel()
let samples = pcm.lock.withLock { pcm.samples }
let peak = samples.map { abs($0) }.max() ?? 0
say(String(format: "decoded %.2f s of PCM, peak %.4f", Double(samples.count) / 2 / 48000, peak))
if let outPath {
    var w = Data()
    func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { w.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { w.append(contentsOf: $0) } }
    w.append(contentsOf: Array("RIFF".utf8)); le32(36 + UInt32(samples.count * 2)); w.append(contentsOf: Array("WAVEfmt ".utf8))
    le32(16); le16(1); le16(2); le32(48000); le32(48000 * 4); le16(4); le16(16)
    w.append(contentsOf: Array("data".utf8)); le32(UInt32(samples.count * 2))
    for s in samples { le16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
    try w.write(to: URL(fileURLWithPath: outPath))
    say("wrote \(outPath)")
}
