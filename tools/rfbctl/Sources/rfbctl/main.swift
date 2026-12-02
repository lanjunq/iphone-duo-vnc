import Foundation
import ImageIO
import RFBCore
import DuoVNCKit

// usage: rfbctl <host> <env-file> op [op ...]
// ops: wait:SEC  png:PATH  move:X,Y  click:X,Y  dclick:X,Y  rclick:X,Y  scroll:X,Y,DY
//      type:TEXT (keysym only)  typeshift:TEXT (explicit shift)  key:NAME  down:NAME  up:NAME
//      cut:TEXT (ClientCutText as the app sends it)  cututf8:TEXT (raw UTF-8 bytes, for probing)
// Coordinates are remote pixels. Key names: return tab escape backspace space left right up down
// shift control option command, a single character, or a keysym as 0x hex.
// RFBCTL_EXT_CLIPBOARD=1 also advertises the Extended Clipboard pseudo-encoding (0xC0A1E5CE) and
// prints any extended clipboard message the server sends. ServerCutText is printed as received.
// Mac clipboard (macOS Screen Sharing only): macclip: asks for the Mac's clipboard (printed as an
// "event: clipboard" line), setmacclip:TEXT puts TEXT on it, watch:1 / watch:0 turns "mac clipboard
// changed" events on or off. mark:NAME prints a timestamp, for timing those events.

func loadEnv(_ path: String) -> [String: String] {
    var out = [String: String]()
    guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { return out }
    for line in s.split(separator: "\n") {
        guard let i = line.firstIndex(of: "=") else { continue }
        out[String(line[..<i])] = String(line[line.index(after: i)...])
    }
    return out
}

func keysym(_ name: String) -> UInt32? {
    switch name {
    case "return": return 0xff0d
    case "tab": return 0xff09
    case "escape": return 0xff1b
    case "backspace": return 0xff08
    case "space": return 0x20
    case "left": return 0xff51
    case "up": return 0xff52
    case "right": return 0xff53
    case "down": return 0xff54
    case "shift": return 0xffe1
    case "control": return 0xffe3
    case "option", "alt": return 0xffe9
    case "meta": return 0xffe7
    case "command", "super": return 0xffeb
    default:
        if name.count == 1, let c = name.first { return KeyMapper.keysyms(for: c).first }
        if name.hasPrefix("0x"), let v = UInt32(name.dropFirst(2), radix: 16) { return v }
        return nil
    }
}

func writePNG(_ fb: Framebuffer, _ path: String) {
    guard let image = fb.makeCGImage(),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
    else { print("png failed"); return }
    CGImageDestinationAddImage(dest, image, nil)
    print(CGImageDestinationFinalize(dest) ? "wrote \(path)" : "png failed")
}

let keyDelay = (Double(ProcessInfo.processInfo.environment["RFBCTL_KEY_DELAY_MS"] ?? "12") ?? 12) / 1000
func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 3 else { print("usage: rfbctl <host> <env-file> op..."); exit(64) }
let env = loadEnv(args[1])
guard let user = env["DUOVNC_USER"], let pass = env["DUOVNC_PASS"] else { print("env file needs DUOVNC_USER/DUOVNC_PASS"); exit(64) }
let cfg = RFBClientConfiguration.standard(host: args[0], credential: .macAccount(username: user, password: pass))
let advertiseExtendedClipboard = ProcessInfo.processInfo.environment["RFBCTL_EXT_CLIPBOARD"] == "1"

/// Wraps the TCP stream so the tool can write raw messages the client library does not build, add a
/// pseudo-encoding to SetEncodings, and spot extended clipboard messages (ServerCutText with a
/// negative length) in what the server sends.
final class TapStream: ByteStream, @unchecked Sendable {
    let inner: ByteStream
    private let lock = NSLock()
    private var tail = [UInt8]()
    init(_ inner: ByteStream) { self.inner = inner }

    func read(maxLength: Int) async throws -> Data {
        let d = try await inner.read(maxLength: maxLength)
        if advertiseExtendedClipboard { scan(d) }
        return d
    }

    func write(_ data: Data) async throws {
        var out = data
        // SetEncodings: type 2, padding, u16 count, s32 list. Append the pseudo-encoding.
        if advertiseExtendedClipboard, out.count >= 4, out[out.startIndex] == 2 {
            let bytes = [UInt8](out)
            let count = Int(bytes[2]) << 8 | Int(bytes[3])
            if bytes.count == 4 + count * 4 {
                var b = ByteBuilder()
                b.u8(2); b.u8(0); b.u16(UInt16(count + 1)); b.bytes(Array(bytes[4...]))
                b.i32(Int32(bitPattern: 0xC0A1_E5CE))
                out = b.data
                print("tap: advertised Extended Clipboard in SetEncodings")
            }
        }
        try await inner.write(out)
    }

    func close() { inner.close() }

    private func scan(_ d: Data) {
        lock.withLock {
            tail.append(contentsOf: d)
            var i = 0
            while i + 8 <= tail.count {
                if tail[i] == 3, tail[i + 1] == 0, tail[i + 2] == 0, tail[i + 3] == 0, tail[i + 4] == 0xff {
                    let raw = UInt32(tail[i + 4]) << 24 | UInt32(tail[i + 5]) << 16 | UInt32(tail[i + 6]) << 8 | UInt32(tail[i + 7])
                    let n = Int(Int32(bitPattern: raw).magnitude)
                    let body = tail[(i + 8)..<min(tail.count, i + 8 + min(n, 64))]
                    print("tap: extended clipboard message, length \(n): \(body.map { String(format: "%02x", $0) }.joined(separator: " "))")
                }
                i += 1
            }
            if tail.count > 64 { tail.removeFirst(tail.count - 64) }
        }
    }
}

let tap: TapStream
do {
    tap = TapStream(try await NWByteStream.connect(host: args[0], port: cfg.port, timeout: cfg.connectTimeout))
} catch { print("connect failed: \(error)"); exit(2) }
let client = RFBClient(configuration: cfg, stream: tap)

/// ClientCutText with the text's UTF-8 bytes, which RFC 6143 does not allow (it says Latin-1).
func clientCutTextUTF8(_ text: String) -> Data {
    let utf8 = [UInt8](text.utf8)
    var b = ByteBuilder()
    b.u8(6); b.zeros(3); b.u32(UInt32(utf8.count)); b.bytes(utf8)
    return b.data
}
final class UpdateLog: @unchecked Sendable {
    let lock = NSLock()
    var updates: [(at: Date, pixels: Int)] = []
}
let updateLog = UpdateLog()
let events = Task {
    for await e in client.events {
        switch e {
        case .framebufferUpdated(let rects):
            let px = rects.reduce(0) { $0 + $1.width * $1.height }
            updateLog.lock.withLock { updateLog.updates.append((Date(), px)) }
        case .cursorChanged(let c): print("event: cursor \(c.width)x\(c.height)")
        case .desktopResized(let w, let h): print("event: resized \(w)x\(h)")
        case .closed(let err): print("event: closed \(String(describing: err))")
        case .clipboard(let t):
            let scalars = t.unicodeScalars.map { String(format: "%02x", $0.value) }.joined(separator: " ")
            print("event: clipboard \(t.count) chars: \(scalars)")
        case .macClipboardChanged:
            print(String(format: "event: mac clipboard changed at %.3f", Date().timeIntervalSince1970))
        default: break
        }
    }
}
do {
    let info = try await client.connect()
    print("connected \(info.width)x\(info.height) sec \(info.securityType)")
} catch { print("connect failed: \(error)"); exit(2) }
await pause(1.5)

func xy(_ s: Substring) -> (Int, Int, Int) {
    let p = s.split(separator: ",").map { Int($0) ?? 0 }
    return (p.count > 0 ? p[0] : 0, p.count > 1 ? p[1] : 0, p.count > 2 ? p[2] : 0)
}

for op in args.dropFirst(2) {
    guard let i = op.firstIndex(of: ":") else { print("bad op \(op)"); continue }
    let name = op[..<i], arg = op[op.index(after: i)...]
    switch name {
    case "wait": await pause(Double(arg) ?? 1)
    case "png": writePNG(client.framebuffer, String(arg))
    case "move":
        let (x, y, _) = xy(arg); client.sendPointer(x: x, y: y, buttons: [])
    case "click", "dclick", "rclick":
        let (x, y, _) = xy(arg)
        let b: RFBButtonMask = name == "rclick" ? .right : .left
        client.sendPointer(x: x, y: y, buttons: [])
        await pause(0.08)
        for _ in 0..<(name == "dclick" ? 2 : 1) {
            client.sendPointer(x: x, y: y, buttons: b)
            await pause(0.06)
            client.sendPointer(x: x, y: y, buttons: [])
            await pause(0.08)
        }
    case "measure":
        // Click, then report when framebuffer updates arrive (latency from the button press).
        let (x, y, _) = xy(arg)
        client.sendPointer(x: x, y: y, buttons: [])
        await pause(0.3)
        updateLog.lock.withLock { updateLog.updates.removeAll() }
        let t0 = Date()
        client.sendPointer(x: x, y: y, buttons: .left)
        await pause(0.08)
        client.sendPointer(x: x, y: y, buttons: [])
        await pause(2.0)
        let ups = updateLog.lock.withLock { updateLog.updates }
        let parts = ups.map { String(format: "%.0fms(%dpx)", $0.at.timeIntervalSince(t0) * 1000, $0.pixels) }
        print("measure \(x),\(y): \(ups.count) updates in 2s: \(parts.prefix(8).joined(separator: " "))")
    case "scroll":
        let (x, y, dy) = xy(arg); client.sendScroll(x: x, y: y, deltaX: 0, deltaY: dy, buttons: [])
    case "type", "typeshift":
        let strategy: ShiftStrategy = name == "typeshift" ? .explicitShift : .keysymOnly
        for ev in KeyMapper.keystrokes(for: String(arg), shiftStrategy: strategy) {
            client.sendKey(keysym: ev.keysym, down: ev.down)
            if keyDelay > 0 { await pause(keyDelay) }
        }
    case "key":
        if let k = keysym(String(arg)) { client.sendKey(keysym: k, down: true); await pause(0.03); client.sendKey(keysym: k, down: false) } else { print("unknown key \(arg)") }
    case "cut": client.sendClipboard(String(arg))
    case "cututf8": try? await tap.write(clientCutTextUTF8(String(arg)))
    case "mark": print(String(format: "mark %@ at %.3f", String(arg), Date().timeIntervalSince1970))
    case "macclip": if !client.requestMacClipboard() { print("not macOS Screen Sharing") }
    case "setmacclip": if !client.sendMacClipboard(String(arg)) { print("not macOS Screen Sharing") }
    case "watch": client.setMacClipboardWatching(arg != "0")
    case "down": if let k = keysym(String(arg)) { client.sendKey(keysym: k, down: true) }
    case "up": if let k = keysym(String(arg)) { client.sendKey(keysym: k, down: false) }
    default: print("unknown op \(name)")
    }
    await pause(0.05)
}
await pause(0.3)
client.disconnect()
_ = await events.value
