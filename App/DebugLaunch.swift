#if DEBUG || TESTHOOKS
import Foundation
import DuoVNCKit

/// Launch hooks of Debug and Profile (TESTHOOKS) builds for screenshots and simulator checks (see App/README.md):
///
/// - `-DuoVNCSampleHosts 0|1|3`: example hosts in a scratch file and an in-memory keychain.
/// - `-DuoVNCPage home|settings|add|edit|help|about|licenses`: open that page on launch;
///   `-DuoVNCPageAddress <address>` prefills the address on `add`.
/// - Environment `DUOVNC_SEED_HOST`, `DUOVNC_SEED_VNC_PASS`, optional `DUOVNC_SEED_PORT`: replace the
///   real saved hosts with one VNC-password host (for example the local `rfbmock`) and store its password
///   in the keychain, so the normal launch-time automatic connection can be exercised.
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

    /// Launch hooks that decide on their own what the launch shows; the automatic connection stays out.
    static var suppressesAutoConnect: Bool {
        let env: [String: String] = ProcessInfo.processInfo.environment
        return sampleHostCount != nil || page != nil || env["DUOVNC_AUTO_HOST"] != nil
            || env["DUOVNC_GESTURE_SCRIPT"] != nil || UserDefaults.standard.object(forKey: "DuoVNCPerfTaps") != nil
            || ProcessInfo.processInfo.arguments.contains("-DuoVNCSelfTest")
    }

    static func sampleHosts(count: Int) -> [SavedHost] {
        let now: Date = Date()
        let key: String = String(repeating: "3f2a9c41", count: 8)
        let all: [SavedHost] = [
            SavedHost(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, displayName: "我的 Mac mini",
                      host: "100.64.0.10", username: "example", authKind: .macAccount, knownHostKeySHA256: key,
                      lastConnectedAt: now.addingTimeInterval(-5 * 60)),
            SavedHost(id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!, displayName: "工作室的 iMac",
                      host: "100.64.0.11", username: "example", authKind: .macAccount, knownHostKeySHA256: key,
                      lastConnectedAt: now.addingTimeInterval(-26 * 3600)),
            SavedHost(id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!, displayName: "MacBook Air",
                      host: "100.64.0.12", authKind: .vncPassword),
        ]
        return Array(all.prefix(count))
    }

    static func seedTestHost(store: HostStore, secrets: SecretStore) {
        let env: [String: String] = ProcessInfo.processInfo.environment
        guard let address = env["DUOVNC_SEED_HOST"], let password = env["DUOVNC_SEED_VNC_PASS"] else { return }
        let port: UInt16 = env["DUOVNC_SEED_PORT"].flatMap { (s: String) -> UInt16? in UInt16(s) } ?? 5900
        let host: SavedHost = SavedHost(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000a")!,
                                        displayName: "测试服务端", host: address, port: port, authKind: .vncPassword)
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
