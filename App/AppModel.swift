import Foundation
import SwiftUI
import Combine
import DuoVNCKit
import RFBCore

/// User settings that affect a session (UserDefaults keys shared with `@AppStorage`).
struct SessionSettings {
    var naturalScrolling: Bool
    /// 显示性能数据: the stats overlay (off unless turned on).
    var showsStats: Bool

    static let naturalScrollingKey: String = "naturalScrolling"
    static let showsStatsKey: String = "showsPerformanceStats"

    static func current() -> SessionSettings {
        let d: UserDefaults = UserDefaults.standard
        let natural: Bool = d.object(forKey: naturalScrollingKey) == nil ? true : d.bool(forKey: naturalScrollingKey)
        return SessionSettings(naturalScrolling: natural, showsStats: d.bool(forKey: showsStatsKey))
    }
}

/// App-level settings outside a session.
enum AppSettings {
    /// "打开时连接上次的 Mac"; on unless the user turned it off.
    static let autoConnectKey: String = "autoConnectLastHost"
    /// Keys of settings that no longer exist; removed at launch so nothing stale is left behind.
    static let retiredKeys: [String] = ["explicitShift", "zoomButtonLevel"]

    static var autoConnectEnabled: Bool {
        let d: UserDefaults = UserDefaults.standard
        return d.object(forKey: autoConnectKey) == nil ? true : d.bool(forKey: autoConnectKey)
    }
}

/// Saved hosts (JSON in Application Support) and their passwords (Keychain, this device only).
@MainActor
final class AppModel: ObservableObject {
    /// Most recently connected first (see `HostOrdering`).
    @Published private(set) var hosts: [SavedHost] = []
    @Published var errorMessage: String?

    /// The launch-time automatic connection is decided once per process.
    var autoConnectOnce: AutoConnect.Once = AutoConnect.Once()

    private let store: HostStore
    private let secrets: SecretStore

    init() {
        for key in AppSettings.retiredKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        let fm: FileManager = FileManager.default
        let base: URL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let file: URL = base.appendingPathComponent("DuoVNC", isDirectory: true).appendingPathComponent("hosts.json")
        #if DEBUG || TESTHOOKS
        if let sample = DebugLaunch.sampleHostCount {
            // Screenshots: example hosts in a scratch file and an in-memory keychain; real data is untouched.
            let scratch: URL = fm.temporaryDirectory.appendingPathComponent("DuoVNC-sample", isDirectory: true)
                .appendingPathComponent("hosts.json")
            store = HostStore(fileURL: scratch)
            let memory: InMemorySecretStore = InMemorySecretStore()
            secrets = memory
            let hosts: [SavedHost] = DebugLaunch.sampleHosts(count: sample)
            try? store.save(hosts)
            for h in hosts {
                try? memory.setSecret("example-password", for: h.secretAccount)
            }
            reload()
            return
        }
        #endif
        store = HostStore(fileURL: file)
        secrets = KeychainStore()
        #if DEBUG || TESTHOOKS
        DebugLaunch.seedTestHost(store: store, secrets: secrets)
        #endif
        reload()
    }

    func reload() {
        do {
            hosts = HostOrdering.byRecentConnection(try store.load())
        } catch {
            errorMessage = "读取已保存的主机失败：\(String(describing: error))"
        }
    }

    func host(id: UUID) -> SavedHost? {
        hosts.first(where: { (h: SavedHost) -> Bool in h.id == id })
    }

    /// Saves a host. `password` nil or empty = keep the stored one.
    func save(_ host: SavedHost, password: String?) {
        do {
            try store.upsert(host)
            if let password = password, !password.isEmpty {
                try secrets.setSecret(password, for: host.secretAccount)
            }
            reload()
        } catch {
            // The error text never contains the password (HostStoreError / SecretStoreError only).
            errorMessage = "保存失败：\(String(describing: error))"
        }
    }

    func delete(_ host: SavedHost) {
        do {
            try store.remove(id: host.id)
            reload()
            try secrets.deleteSecret(for: host.secretAccount)
        } catch {
            reload()
            errorMessage = "删除失败：\(String(describing: error))"
        }
    }

    /// Persists a newly pinned host key (called by the session after the user trusted it).
    func pin(_ host: SavedHost) {
        guard var stored = self.host(id: host.id) else { return }
        stored.knownHostKeySHA256 = host.knownHostKeySHA256
        save(stored, password: nil)
    }

    /// Records that a session to this host reached the connected state.
    func markConnected(_ hostID: UUID, at date: Date = Date()) {
        guard var stored = host(id: hostID) else { return }
        stored.lastConnectedAt = date
        save(stored, password: nil)
    }

    func hasPassword(_ host: SavedHost) -> Bool {
        let secret: String? = (try? secrets.secret(for: host.secretAccount)) ?? nil
        return !(secret ?? "").isEmpty
    }

    /// The credential to connect with, or nil if something required is missing.
    func credential(for host: SavedHost) -> RFBCredential? {
        let stored: String? = (try? secrets.secret(for: host.secretAccount)) ?? nil
        guard let password = stored, !password.isEmpty else { return nil }
        switch host.authKind {
        case .macAccount:
            let user: String = (host.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty else { return nil }
            return RFBCredential.macAccount(username: user, password: password)
        case .vncPassword:
            return RFBCredential.vncPassword(password)
        }
    }
}
