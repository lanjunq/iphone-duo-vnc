#if DEBUG || TESTHOOKS
import Foundation
import DuoVNCKit
import DuoVNCSession
import RFBCore
import RFBMockServer

/// Launch hooks of Debug and Profile (TESTHOOKS) builds for screenshots and simulator checks (see App/README.md):
///
/// - `-DuoVNCSampleHosts 0|1|3`: example hosts in a scratch file and an in-memory keychain;
///   `-DuoVNCSamplePreviews N` gives the first N of them a desktop preview of the demo desktop.
/// - `-DuoVNCPage home|settings|add|edit|help|about|licenses|widgets|widgets-dark`: open that page on launch;
///   `-DuoVNCPageAddress <address>` prefills the address on `add`.
/// - Environment `DUOVNC_SEED_HOST`, `DUOVNC_SEED_VNC_PASS`, optional `DUOVNC_SEED_PORT`: replace the
///   real saved hosts with one VNC-password host (for example the local `rfbmock`) and store its password
///   in the keychain, so the normal launch-time automatic connection can be exercised.
/// - Environment `DUOVNC_AUTO_HOST` with `DUOVNC_AUTO_VNC_PASS` (or `DUOVNC_AUTO_USER` +
///   `DUOVNC_AUTO_PASS`, optional `DUOVNC_AUTO_KEY`), optional `DUOVNC_AUTO_PORT`: connect straight
///   to that server on launch, nothing stored (`autoConnectEndpoint`).
/// - Environment `DUOVNC_OPEN_URL`: hand that link or file path to the handler of links the system opens
///   the app with, without the system's "Open in" confirmation (`openURL`).
/// - Environment `DUOVNC_NEARBY_DENIED=1`: 附近的 Mac behaves as without local network access (the
///   simulator does not implement local network privacy).
/// - `-DuoVNCOrientation portrait|landscape`: request that interface orientation (`DebugOrientation`).
/// - `-DuoVNCLayoutLog`: print one line per distinct session layout to stdout.
/// - `-DuoVNCSelfTest` (demo mode): drive the input path once connected (`runDemoSelfTest`).
/// - `-DuoVNCPerfTaps N`, optional `-DuoVNCPerfTapDelay S` and `-DuoVNCPerfTapInterval S`: tap N
///   times once input flows (`scripts/perf.sh`).
/// - Environment `DUOVNC_PIP_SIMULATE=1`: with 设置 > 试验：切到后台时画中画 on, stand in for Picture in
///   Picture where the device has none (the simulator): the PiP source layer shows in a corner of the
///   session and going to the background acts as if PiP started (`SessionPictureInPicture`).
/// - Environment `DUOVNC_GESTURE_SCRIPT` (Debug only reads it): play a gesture script
///   (`GestureScriptPlayer`).
///
/// Every hook is read here; the rest of the app asks this type. The one exception is `-DuoVNCDemo`, which
/// every build has (HostListView reads it). Values, addresses and passwords come from environment
/// variables, which stay out of the process's argument list; most switches are launch arguments, but a
/// few (`DUOVNC_PIP_SIMULATE`, `DUOVNC_NEARBY_DENIED`) are environment variables too. Existing names are
/// kept: scripts and notes use them.
enum DebugLaunch {
    static var sampleHostCount: Int? {
        guard let text = UserDefaults.standard.string(forKey: "DuoVNCSampleHosts"), let n = Int(text) else { return nil }
        return max(0, n)
    }

    static var page: String? {
        UserDefaults.standard.string(forKey: "DuoVNCPage")
    }

    static var pageAddress: String? {
        UserDefaults.standard.string(forKey: "DuoVNCPageAddress")
    }

    /// `DUOVNC_OPEN_URL`: an `unfold://` link, or the path of a file such as a `.vncloc`.
    static var openURL: URL? {
        ProcessInfo.processInfo.environment["DUOVNC_OPEN_URL"].flatMap { (s: String) -> URL? in
            s.hasPrefix("/") ? URL(fileURLWithPath: s) : URL(string: s)
        }
    }

    static var pipSimulate: Bool {
        ProcessInfo.processInfo.environment["DUOVNC_PIP_SIMULATE"] == "1"
    }

    static var nearbyDenied: Bool {
        ProcessInfo.processInfo.environment["DUOVNC_NEARBY_DENIED"] == "1"
    }

    static var orientation: String? {
        UserDefaults.standard.string(forKey: "DuoVNCOrientation")
    }

    static var layoutLog: Bool {
        ProcessInfo.processInfo.arguments.contains("-DuoVNCLayoutLog")
    }

    static var selfTest: Bool {
        ProcessInfo.processInfo.arguments.contains("-DuoVNCSelfTest")
    }

    /// `-DuoVNCPerfTaps` given at all (even 0).
    private static var perfTapsGiven: Bool {
        UserDefaults.standard.object(forKey: "DuoVNCPerfTaps") != nil
    }

    /// `-DuoVNCPerfTaps N` with N > 0: N taps, `delay` seconds after input flows (default 3),
    /// `interval` seconds apart (default 1).
    static var perfTaps: (count: Int, delay: Double, interval: Double)? {
        let defaults: UserDefaults = UserDefaults.standard
        let count: Int = defaults.integer(forKey: "DuoVNCPerfTaps")
        guard count > 0 else { return nil }
        let delay: Double = defaults.object(forKey: "DuoVNCPerfTapDelay") == nil ? 3 : defaults.double(forKey: "DuoVNCPerfTapDelay")
        let interval: Double = defaults.object(forKey: "DuoVNCPerfTapInterval") == nil ? 1 : defaults.double(forKey: "DuoVNCPerfTapInterval")
        return (count, delay, interval)
    }

    /// The gesture script to play (`DUOVNC_GESTURE_SCRIPT`).
    static var gestureScriptPath: String? {
        ProcessInfo.processInfo.environment["DUOVNC_GESTURE_SCRIPT"]
    }

    private static var autoHost: String? {
        ProcessInfo.processInfo.environment["DUOVNC_AUTO_HOST"]
    }

    /// The server to connect straight to on launch (`DUOVNC_AUTO_*`), with its title; the pinned key
    /// (`DUOVNC_AUTO_KEY`) skips the trust prompt. Nil without a complete set of variables.
    static var autoConnectEndpoint: (endpoint: SessionEndpoint, title: String)? {
        let env: [String: String] = ProcessInfo.processInfo.environment
        guard let autoHost else { return nil }
        let autoPort: UInt16 = env["DUOVNC_AUTO_PORT"].flatMap { UInt16($0) } ?? 5900
        if let autoVNCPass = env["DUOVNC_AUTO_VNC_PASS"] {
            let saved = SavedHost(displayName: autoHost, host: autoHost, port: autoPort, authKind: .vncPassword)
            return (SessionEndpoint.remote(host: saved, credential: RFBCredential.vncPassword(autoVNCPass)), autoHost)
        }
        if let autoUser = env["DUOVNC_AUTO_USER"], let autoPass = env["DUOVNC_AUTO_PASS"] {
            let saved = SavedHost(displayName: autoHost, host: autoHost, port: autoPort, username: autoUser,
                                  authKind: .macAccount, knownHostKeySHA256: env["DUOVNC_AUTO_KEY"])
            return (SessionEndpoint.remote(host: saved, credential: RFBCredential.macAccount(username: autoUser, password: autoPass)),
                    autoHost)
        }
        return nil
    }

    /// Launch hooks that decide on their own what the launch shows; the automatic connection stays out.
    static var suppressesAutoConnect: Bool {
        sampleHostCount != nil || page != nil || openURL != nil || autoHost != nil || gestureScriptPath != nil || perfTapsGiven || selfTest
    }

    static func sampleHosts(count: Int) -> [SavedHost] {
        let now: Date = Date()
        let key: String = String(repeating: "3f2a9c41", count: 8)
        let all: [SavedHost] = [
            SavedHost(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, displayName: String(localized: "My Mac mini"),
                      host: "100.64.0.10", username: "example", authKind: .macAccount, knownHostKeySHA256: key,
                      lastConnectedAt: now.addingTimeInterval(-5 * 60)),
            SavedHost(id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!, displayName: String(localized: "Studio iMac"),
                      host: "100.64.0.11", username: "example", authKind: .macAccount, knownHostKeySHA256: key,
                      lastConnectedAt: now.addingTimeInterval(-26 * 3600)),
            SavedHost(id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!, displayName: "MacBook Air",
                      host: "100.64.0.12", authKind: .vncPassword),
        ]
        return Array(all.prefix(count))
    }

    /// `-DuoVNCSamplePreviews N`: the first N sample hosts get a preview of the demo desktop (rendered
    /// at a MacBook's 1440 x 900 points); the others have none.
    static func seedSamplePreviews(store: PreviewStore, hosts: [SavedHost]) {
        try? store.removeAll()
        let count: Int = UserDefaults.standard.integer(forKey: "DuoVNCSamplePreviews")
        guard count > 0 else { return }
        let framebuffer: Framebuffer = Framebuffer(width: 2880, height: 1800)
        DemoDesktopScene(width: 2880, height: 1800, pointScale: 2).render(into: framebuffer)
        guard let preview = DesktopPreview(framebuffer: framebuffer) else { return }
        for host in hosts.prefix(count) {
            try? store.save(preview, for: host.id)
        }
    }

    static func seedTestHost(store: HostStore, secrets: SecretStore) {
        let env: [String: String] = ProcessInfo.processInfo.environment
        guard let address = env["DUOVNC_SEED_HOST"], let password = env["DUOVNC_SEED_VNC_PASS"] else { return }
        let port: UInt16 = env["DUOVNC_SEED_PORT"].flatMap { (s: String) -> UInt16? in UInt16(s) } ?? 5900
        let host: SavedHost = SavedHost(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000a")!,
                                        displayName: String(localized: "Test Server"), host: address, port: port, authKind: .vncPassword)
        do {
            try store.save([host])
            try secrets.setSecret(password, for: host.secretAccount)
            print("DuoVNC seed: one test host stored")
        } catch {
            print("DuoVNC seed failed: \(error)")
        }
    }
}
#endif
