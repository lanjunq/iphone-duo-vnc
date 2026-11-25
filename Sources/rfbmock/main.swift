// rfbmock: the demo-desktop mock RFB server as a standalone process, logging client input as JSONL,
// plus the checks that turn such a log into pass / fail.
//
//   rfbmock serve [--port N] [--events PATH] [--bind ADDR]
//   rfbmock summary EVENTS [--from N]
//   rfbmock check EVENTS [--from N] CHECK [ARGS...]
//
// serve: listens on ADDR:N (default 127.0.0.1:5999) and serves the app's demo desktop. Every
// received event is appended to PATH as one JSON object per line (see `OracleEvent`). Security is
// None, or classic VNC password (type 2) when RFBMOCK_VNC_PASSWORD is set; the password is never
// taken from argv. Runs until killed.
// summary / check: read a log, skip its first N lines, reduce the rest (see `OracleTimeline`).
// check exits 0 and prints PASS, or exits 1 and prints FAIL with the reduced steps.

import Foundation
import RFBMockServer
import RFBMockOracle

let usage = """
usage: rfbmock serve [--port N] [--events PATH] [--bind ADDR]
       rfbmock summary EVENTS [--from N]
       rfbmock check EVENTS [--from N] CHECK [ARGS...]
serve listens on 127.0.0.1:5999 by default; set RFBMOCK_VNC_PASSWORD to require that VNC password.
checks: moves-only, no-buttons, no-keys, clicks [N] [left|middle|right], right-click, drag
"""

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("rfbmock: \(message)\n".utf8))
    exit(code)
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
    guard !args.isEmpty else { fail(usage) }
    let path: String = args.removeFirst()
    guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    do {
        return OracleTimeline(events: try OracleEvent.parseLog(String(decoding: data, as: UTF8.self)), from: from)
    } catch {
        fail("\(error)")
    }
}

switch command {
case "serve":
    let portText: String = takeOption("--port") ?? "5999"
    guard let port = UInt16(portText), port > 0 else { fail("--port needs a port number") }
    let bind: String = takeOption("--bind") ?? "127.0.0.1"
    let eventsPath: String? = takeOption("--events")
    guard args.isEmpty else { fail("unexpected arguments: \(args.joined(separator: " "))\n\(usage)") }

    var writer: EventLogWriter? = nil
    if let eventsPath {
        do { writer = try EventLogWriter(path: eventsPath) } catch { fail("\(error)") }
    }
    var configuration: MockServerConfiguration = .demo()
    if let password = ProcessInfo.processInfo.environment["RFBMOCK_VNC_PASSWORD"], !password.isEmpty {
        configuration.security = .vncPassword(password)
    }
    let sink: EventLogWriter? = writer
    configuration.eventObserver = { event in sink?.record(event) }
    let listener = MockRFBListener(server: MockRFBServer(configuration: configuration))
    let auth: String = configuration.security == .none ? "no authentication" : "VNC password"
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

default:
    fail(usage)
}
