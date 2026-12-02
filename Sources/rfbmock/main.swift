// rfbmock: the demo-desktop mock RFB server as a standalone process, logging client input as JSONL,
// plus the checks that turn such a log into pass / fail.
//
//   rfbmock serve [--port N] [--events PATH] [--bind ADDR] [--stall-greeting MS] [--stall-login MS]
//                 [--stall-picture MS] [--cursor-before-picture] [--black-after-idle MS]
//                 [--mac-copy-every S] [--image PNG]... [--mac-auth 30|33]
//   rfbmock summary EVENTS [--from N]
//   rfbmock check EVENTS [--from N] [--to N] CHECK [ARGS...]
//   rfbmock gestures expand SCENARIOS
//   rfbmock gestures check SCENARIOS EVENTS [--verbose]
//
// serve: listens on ADDR:N (default 127.0.0.1:5999) and serves the app's demo desktop. Every
// received event is appended to PATH as one JSON object per line (see `OracleEvent`). Security is
// None, classic VNC password (type 2) when RFBMOCK_VNC_PASSWORD is set, or a Mac account login (type 30,
// a toy Diffie-Hellman group) when RFBMOCK_MAC_USER and RFBMOCK_MAC_PASSWORD are set; passwords are never
// taken from argv. --mac-auth 33 makes that Mac account login type 33 (RSA, as macOS) instead, with a
// key made for this process whose fingerprint the "serving" line prints, for a link's `fp=`. The --stall options pause every connection before the version line, before the
// SecurityResult and before the first FramebufferUpdate, to make a client's loading stages visible.
// --cursor-before-picture answers the first update request with only the cursor shape (see
// `MockServerConfiguration.cursorBeforePicture`). --black-after-idle MS serves a black desktop that
// never changes to a connection opened MS or more after the last one ended, and to the first, unless
// the client sent its setup together with ClientInit (see
// `MockServerConfiguration.blackAfterIdle`). --mac-copy-every S simulates a copy on the Mac every S
// seconds ("rfbmock copy 1", "rfbmock copy 2", ...): clients watching the Mac clipboard are notified
// and can fetch it (Apple clipboard messages; the demo desktop greets as macOS). --image serves that
// picture (PNG or JPEG) as the desktop, at its own size, instead of the drawn demo desktop; repeated,
// each left click or Return shows the next one (see `ImageSlidesScene`). For screen recordings that need
// a realistic desktop.
// Runs until killed.
// summary / check: read a log, skip its first N lines, reduce the rest (see `OracleTimeline`).
// check exits 0 and prints PASS, or exits 1 and prints FAIL with the reduced steps.
// gestures (see `GestureRegression`): expand prints the playback timeline JSON the Debug app plays;
// check cuts EVENTS into one window per scenario, prints PASS / FAIL per scenario and exits 0 only if
// all passed (1 if any failed, 2 if the files are unusable).

import Foundation
import ImageIO
import RFBMockServer
import RFBMockOracle

let usage = """
usage: rfbmock serve [--port N] [--events PATH] [--bind ADDR]
                     [--stall-greeting MS] [--stall-login MS] [--stall-picture MS]
                     [--cursor-before-picture] [--black-after-idle MS] [--mac-copy-every S] [--image PNG]...
                     [--mac-auth 30|33]
       rfbmock summary EVENTS [--from N]
       rfbmock check EVENTS [--from N] [--to N] CHECK [ARGS...]
       rfbmock gestures expand SCENARIOS
       rfbmock gestures check SCENARIOS EVENTS [--verbose]
serve listens on 127.0.0.1:5999 by default (--port 0: a free port, printed in the "serving" line);
set RFBMOCK_VNC_PASSWORD to require that VNC password, or RFBMOCK_MAC_USER and
RFBMOCK_MAC_PASSWORD to require that Mac account login (type 30, or 33 with --mac-auth 33).
checks: moves-only, no-buttons, no-keys, clicks [N] [left|middle|right], right-click, drag,
        continuous [PX], press-interval MS, scroll-only DIR, nothing, released, no-drag,
        presses N [BUTTON], moved, key-tap KEYSYM, key-sequence KEYSYM+|KEYSYM- ...
"""

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("rfbmock: \(message)\n".utf8))
    exit(code)
}

/// A timestamped progress line on stderr (serve's start-up steps), for telling a slow launch from a
/// slow listener when a script waits for the "serving" line.
func logToStderr(_ message: String) {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    FileHandle.standardError.write(Data("rfbmock: \(message) at \(f.string(from: Date()))\n".utf8))
}

var args: [String] = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail(usage) }
args.removeFirst()

/// Removes `--name VALUE` from `args` and returns VALUE.
func takeOption(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { fail("\(name) needs a value") }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

func loadTimeline() -> OracleTimeline {
    let fromText: String = takeOption("--from") ?? "0"
    guard let from = Int(fromText), from >= 0 else { fail("--from needs a line count") }
    var to: Int? = nil
    if let toText = takeOption("--to") {
        guard let n = Int(toText), n > from else { fail("--to needs a line number after --from") }
        to = n
    }
    guard !args.isEmpty else { fail(usage) }
    let path: String = args.removeFirst()
    return OracleTimeline(events: loadEvents(path), from: from, to: to)
}

func loadEvents(_ path: String) -> [OracleEvent] {
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    do {
        return try OracleEvent.parseLog(String(decoding: data, as: UTF8.self))
    } catch {
        fail("\(error)")
    }
}

/// Decodes a PNG or JPEG into BGRX pixels.
func loadImage(_ path: String) -> MockImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("cannot read the picture \(path)") }
    let w = image.width, h = image.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
        guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    guard drawn else { fail("cannot decode the picture \(path)") }
    return MockImage(width: w, height: h, bgrx: pixels)
}

func loadScenarios(_ path: String) -> GestureScenarioFile {
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    do { return try GestureScenarioFile.load(data) } catch { fail("\(error)") }
}

switch command {
case "serve":
    logToStderr("starting")
    let portText: String = takeOption("--port") ?? "5999"
    guard let port = UInt16(portText) else { fail("--port needs a port number (0 = any free port)") }
    let bind: String = takeOption("--bind") ?? "127.0.0.1"
    let eventsPath: String? = takeOption("--events")
    func stall(_ name: String) -> TimeInterval {
        guard let text = takeOption(name) else { return 0 }
        guard let ms = Int(text), ms >= 0 else { fail("\(name) needs milliseconds") }
        return TimeInterval(ms) / 1000
    }
    let stalls = MockStalls(beforeVersion: stall("--stall-greeting"), beforeSecurityResult: stall("--stall-login"),
                            beforeFirstUpdate: stall("--stall-picture"))
    let cursorBeforePicture: Bool = args.contains("--cursor-before-picture")
    args.removeAll { $0 == "--cursor-before-picture" }
    let blackAfterIdle: TimeInterval? = takeOption("--black-after-idle").map { text in
        guard let ms = Int(text), ms >= 0 else { fail("--black-after-idle needs milliseconds") }
        return TimeInterval(ms) / 1000
    }
    let macCopyEvery: Double? = takeOption("--mac-copy-every").map { text in
        guard let s = Double(text), s > 0 else { fail("--mac-copy-every needs seconds") }
        return s
    }
    var macAuth: Int = 30
    if let text = takeOption("--mac-auth") {
        guard let v = Int(text), v == 30 || v == 33 else { fail("--mac-auth takes 30 or 33") }
        macAuth = v
    }
    var imagePaths: [String] = []
    while let path = takeOption("--image") { imagePaths.append(path) }
    guard args.isEmpty else { fail("unexpected arguments: \(args.joined(separator: " "))\n\(usage)") }

    var writer: EventLogWriter? = nil
    if let eventsPath {
        do { writer = try EventLogWriter(path: eventsPath) } catch { fail("\(error)") }
    }
    var configuration: MockServerConfiguration = .demo()
    let environment: [String: String] = ProcessInfo.processInfo.environment
    if let user = environment["RFBMOCK_MAC_USER"], let password = environment["RFBMOCK_MAC_PASSWORD"],
       !user.isEmpty, !password.isEmpty {
        configuration.security = macAuth == 33 ? .macAccountRSA(username: user, password: password)
                                               : .macAccount(username: user, password: password)
    } else if let password = environment["RFBMOCK_VNC_PASSWORD"], !password.isEmpty {
        configuration.security = .vncPassword(password)
    }
    if !imagePaths.isEmpty {
        let slides: [MockImage] = imagePaths.map(loadImage)
        guard slides.allSatisfy({ $0.width == slides[0].width && $0.height == slides[0].height }) else {
            fail("--image pictures must all have the same size")
        }
        configuration.width = slides[0].width
        configuration.height = slides[0].height
        // A 2x desktop (wider than 2000 px) gets a cursor of the matching size.
        let cursorScale: Int = slides[0].width > 2000 ? 2 : 1
        configuration.sceneFactory = { _, _ in ImageSlidesScene(slides: slides, cursorScale: cursorScale) }
    }
    configuration.stalls = stalls
    configuration.cursorBeforePicture = cursorBeforePicture
    configuration.blackAfterIdle = blackAfterIdle
    let sink: EventLogWriter? = writer
    configuration.eventObserver = { event in sink?.record(event) }
    let mockServer = MockRFBServer(configuration: configuration)
    let listener = MockRFBListener(server: mockServer)
    if let macCopyEvery {
        Task {
            var n = 0
            while true {
                try? await Task.sleep(nanoseconds: UInt64(macCopyEvery * 1_000_000_000))
                n += 1
                let notified = mockServer.copyOnMac("rfbmock copy \(n)")
                logToStderr("mac copy \(n), \(notified) client(s) notified")
            }
        }
    }
    listener.stateObserver = { state in logToStderr("listener \(state)") }
    let auth: String
    switch configuration.security {
    case .none: auth = "no authentication"
    case .vncPassword: auth = "VNC password"
    case .macAccount: auth = "Mac account"
    case .macAccountRSA: auth = "Mac account (type 33), key fingerprint \(MockAppleRSAAuth.hostKeySHA256 ?? "unavailable")"
    }
    Task {
        do {
            let bound: UInt16 = try await listener.start(port: port, host: bind)
            print("rfbmock: serving the demo desktop on \(bind):\(bound) (\(auth))"
                  + (eventsPath.map { ", events -> \($0)" } ?? ""))
            fflush(stdout)
        } catch {
            fail("\(error)", code: 1)
        }
    }
    dispatchMain()

case "summary":
    let timeline: OracleTimeline = loadTimeline()
    if let c = timeline.cursorBefore { print("cursor before: \(c)") }
    print(timeline.summary)

case "check":
    let timeline: OracleTimeline = loadTimeline()
    guard !args.isEmpty else { fail(usage) }
    let name: String = args.removeFirst()
    do {
        let message: String = try timeline.check(name, arguments: args)
        print("PASS \(([name] + args).joined(separator: " ")): \(message)")
    } catch {
        print("FAIL \(([name] + args).joined(separator: " ")): \(error)")
        if let c = timeline.cursorBefore { print("  cursor before: \(c)") }
        for s in timeline.steps { print("  \(s)") }
        exit(1)
    }

case "gestures":
    guard !args.isEmpty else { fail(usage) }
    let sub: String = args.removeFirst()
    let verbose: Bool = args.contains("--verbose")
    args.removeAll { $0 == "--verbose" }
    switch (sub, args.count) {
    case ("expand", 1):
        do {
            let playback: GesturePlayback = try GestureExpansion.playback(loadScenarios(args[0]))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(playback), as: UTF8.self))
        } catch {
            fail("\(error)")
        }
    case ("check", 2):
        let results: [GestureResult] = GestureRegression.evaluate(loadScenarios(args[0]), events: loadEvents(args[1]))
        print(GestureRegression.report(results, verbose: verbose))
        exit(results.allSatisfy(\.passed) ? 0 : 1)
    default:
        fail(usage)
    }

default:
    fail(usage)
}
