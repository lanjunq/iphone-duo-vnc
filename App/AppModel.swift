import Foundation
import SwiftUI
import UIKit
import Combine
import WidgetKit
import DuoVNCKit
import DuoVNCSession
import RFBCore

/// User settings that affect a session, read when it starts (`AppSettings` has the keys and defaults).
struct SessionSettings {
    var naturalScrolling: Bool
    /// 显示性能数据: the stats overlay.
    var showsStats: Bool
    /// Text copied on the Mac goes to the phone's clipboard.
    var copiesMacClipboard: Bool
    /// Experiment: Picture in Picture while in the background; always off in a build without EXPERIMENTS,
    /// whatever an experimental build stored.
    var pictureInPicture: Bool
    /// 画质: 完整 (`bgrx8888`) or 省流量 (`rgb565`); applies from the next connection.
    var pixelFormat: WirePixelFormat

    static func current() -> SessionSettings {
        let d: UserDefaults = UserDefaults.standard
        #if EXPERIMENTS
        let pictureInPicture: Bool = d.bool(forKey: AppSettings.pictureInPictureKey)
        #else
        let pictureInPicture: Bool = false
        #endif
        return SessionSettings(naturalScrolling: d.bool(forKey: AppSettings.naturalScrollingKey),
                               showsStats: d.bool(forKey: AppSettings.showsStatsKey),
                               copiesMacClipboard: d.bool(forKey: AppSettings.copiesMacClipboardKey),
                               pictureInPicture: pictureInPicture,
                               pixelFormat: d.string(forKey: AppSettings.pixelFormatKey).flatMap(WirePixelFormat.init(rawValue:)) ?? .bgrx8888)
    }
}

/// Every user setting's UserDefaults key and default. The defaults are registered at launch
/// (`register()`), so plain reads and `@AppStorage` both see them until the user changes a setting;
/// the default values written in `@AppStorage` declarations are never used.
enum AppSettings {
    /// "打开时连接上次的 Mac".
    static let autoConnectKey: String = "autoConnectLastHost"
    /// "在首页显示桌面预览". Changed only through `AppModel.setPreviewsEnabled`, which also deletes the
    /// stored previews.
    static let previewsKey: String = "showsDesktopPreviews"
    static let naturalScrollingKey: String = "naturalScrolling"
    static let showsStatsKey: String = "showsPerformanceStats"
    static let copiesMacClipboardKey: String = "copiesMacClipboardToPhone"
    #if EXPERIMENTS
    /// "试验：切到后台时画中画" (only in builds with EXPERIMENTS).
    static let pictureInPictureKey: String = "experimentPictureInPicture"
    #endif
    static let pixelFormatKey: String = "pictureQuality"
    /// Keys of settings that no longer exist; removed at launch so nothing stale is left behind.
    static let retiredKeys: [String] = ["explicitShift", "zoomButtonLevel"]

    #if EXPERIMENTS
    static let defaults: [String: Any] = [
        autoConnectKey: true,
        previewsKey: true,
        naturalScrollingKey: true,
        showsStatsKey: false,
        copiesMacClipboardKey: true,
        pictureInPictureKey: false,
        pixelFormatKey: WirePixelFormat.bgrx8888.rawValue,
    ]
    #else
    // The same without the experiments' keys.
    static let defaults: [String: Any] = [
        autoConnectKey: true,
        previewsKey: true,
        naturalScrollingKey: true,
        showsStatsKey: false,
        copiesMacClipboardKey: true,
        pixelFormatKey: WirePixelFormat.bgrx8888.rawValue,
    ]
    #endif

    /// Registers `defaults` and removes `retiredKeys`. Called once, before anything reads a setting.
    static func register() {
        let d: UserDefaults = UserDefaults.standard
        d.register(defaults: defaults)
        for key in retiredKeys {
            d.removeObject(forKey: key)
        }
    }

    static var autoConnectEnabled: Bool { UserDefaults.standard.bool(forKey: autoConnectKey) }

    static var previewsEnabled: Bool { UserDefaults.standard.bool(forKey: previewsKey) }
}

/// Saved hosts (JSON in Application Support), their passwords (Keychain, this device only) and their
/// desktop previews (`PreviewStore` in the Caches of the App Group container shared with the widgets: not
/// backed up, unreadable while the device is locked). Keeps the widgets' `WidgetSnapshot` up to date.
@MainActor
final class AppModel: ObservableObject {
    /// Most recently connected first (see `HostOrdering`).
    @Published private(set) var hosts: [SavedHost] = []
    @Published var errorMessage: String?
    /// The stored desktop preview of each host that has one (empty while previews are off).
    @Published private(set) var previews: [UUID: UIImage] = [:]
    @Published private(set) var previewsEnabled: Bool = AppSettings.previewsEnabled

    /// The launch-time automatic connection is decided once per process.
    var autoConnectOnce: AutoConnect.Once = AutoConnect.Once()

    private let store: HostStore
    private let secrets: SecretStore
    private let previewStore: PreviewStore
    /// nil while showing sample hosts, so development launches never reach the real widgets.
    private let widgetStore: WidgetSnapshotStore?

    init() {
        let fm: FileManager = FileManager.default
        let base: URL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let file: URL = base.appendingPathComponent("DuoVNC", isDirectory: true).appendingPathComponent("hosts.json")
        let caches: URL = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        // Previews used to live in the app's own Caches; they are regenerated at the next disconnect.
        try? fm.removeItem(at: caches.appendingPathComponent("DuoVNC/previews", isDirectory: true))
        let shared: URL = SharedContainer.url() ?? caches
        #if DEBUG || TESTHOOKS
        if let sample = DebugLaunch.sampleHostCount {
            // Screenshots: example hosts in a scratch file and an in-memory keychain; real data is untouched.
            let scratch: URL = fm.temporaryDirectory.appendingPathComponent("DuoVNC-sample", isDirectory: true)
            store = HostStore(fileURL: scratch.appendingPathComponent("hosts.json"))
            previewStore = PreviewStore(directory: scratch.appendingPathComponent("previews", isDirectory: true))
            let memory: InMemorySecretStore = InMemorySecretStore()
            secrets = memory
            let hosts: [SavedHost] = DebugLaunch.sampleHosts(count: sample)
            try? store.save(hosts)
            for h in hosts {
                try? memory.setSecret("example-password", for: h.secretAccount)
            }
            DebugLaunch.seedSamplePreviews(store: previewStore, hosts: hosts)
            widgetStore = nil
            reload()
            return
        }
        #endif
        store = HostStore(fileURL: file)
        secrets = KeychainStore()
        previewStore = PreviewStore(directory: SharedContainer.previewsDirectory(in: shared))
        widgetStore = WidgetSnapshotStore(fileURL: SharedContainer.widgetSnapshotFile(in: shared))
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
            return
        }
        reloadPreviews()
        updateWidgets()
    }

    /// Writes what the widgets show; reloads them when it changed, or when `previewChanged`.
    private func updateWidgets(previewChanged: Bool = false) {
        guard let widgetStore = widgetStore else { return }
        let changed: Bool = (try? widgetStore.save(WidgetSnapshot(savedHosts: hosts, previewsEnabled: previewsEnabled))) ?? false
        if changed || previewChanged {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Reads the previews of the saved hosts and deletes any other preview file (a host removed
    /// without its preview, or previews left while the setting is off).
    private func reloadPreviews() {
        let ids: Set<UUID> = previewsEnabled ? Set(hosts.map { (h: SavedHost) -> UUID in h.id }) : []
        try? previewStore.removeAll(except: ids)
        var loaded: [UUID: UIImage] = [:]
        for id in ids {
            if let data = previewStore.data(for: id), let image = UIImage(data: data) {
                loaded[id] = image
            }
        }
        previews = loaded
    }

    /// Stores the last picture of a session to `hostID` (called by the session as a connection ends).
    func savePreview(_ preview: DesktopPreview, for hostID: UUID) {
        guard previewsEnabled, host(id: hostID) != nil else { return }
        // Fails while the device is locked (complete file protection); the old preview then stays.
        guard (try? previewStore.save(preview, for: hostID)) != nil else { return }
        reloadPreviews()
        updateWidgets(previewChanged: true)
    }

    /// 设置 > 在首页显示桌面预览. Turning it off deletes every stored preview.
    func setPreviewsEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: AppSettings.previewsKey)
        previewsEnabled = enabled
        reloadPreviews()
        updateWidgets()
    }

    func host(id: UUID) -> SavedHost? {
        hosts.first(where: { (h: SavedHost) -> Bool in h.id == id })
    }

    /// Saves a host. `password` nil or empty = keep the stored one.
    func save(_ host: SavedHost, password: String?) {
        do {
            var previewRemoved: Bool = false
            if let old = self.host(id: host.id), !PreviewStore.keepsPreview(from: old, to: host) {
                previewRemoved = (try? previewStore.remove(id: host.id)) != nil
            }
            try store.upsert(host)
            if let password = password, !password.isEmpty {
                try secrets.setSecret(password, for: host.secretAccount)
            }
            reload()
            if previewRemoved { updateWidgets(previewChanged: true) }
        } catch {
            // The error text never contains the password (HostStoreError / SecretStoreError only).
            errorMessage = "保存失败：\(String(describing: error))"
        }
    }

    func delete(_ host: SavedHost) {
        do {
            // `reload` also deletes the host's preview.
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

    /// What a URL the app was opened with asks for: an `unfold://` link, or a `.vncloc` file shared from
    /// AirDrop or the Files app (read once; the copy iOS put in the app's Inbox is deleted). nil when it
    /// is not something the app understands.
    func link(for url: URL) -> AppLink? {
        guard url.isFileURL else { return AppLink(url: url) }
        let scoped: Bool = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let size: Int = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let data: Data? = size <= HostImport.maxFileSize ? try? Data(contentsOf: url) : nil
        let fm: FileManager = FileManager.default
        if let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first,
           url.standardizedFileURL.path.hasPrefix(documents.appendingPathComponent("Inbox").standardizedFileURL.path) {
            try? fm.removeItem(at: url)
        }
        guard var draft = data.flatMap({ (d: Data) -> HostDraft? in HostImport.draft(fromVNCLoc: d) }) else { return nil }
        // Screen Sharing names the file after the connection.
        if draft.name == nil { draft.name = HostImport.text(url.deletingPathExtension().lastPathComponent, max: HostImport.maxNameLength) }
        return AppLink.addHost(draft)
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

extension SoundStartStore {
    /// When sound last started and ended with each Mac (Library/Application Support/DuoVNC/sound-starts.json),
    /// so the start limit holds across launches (spec/sound.md).
    static let app: SoundStartStore = {
        let fm: FileManager = FileManager.default
        let base: URL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return SoundStartStore(fileURL: base.appendingPathComponent("DuoVNC", isDirectory: true)
            .appendingPathComponent("sound-starts.json"))
    }()
}

extension DiagnosticsLog {
    /// The app's picture diagnostics (spec/session-and-input-pacing.md): Library/Application Support/
    /// DuoVNC/picture-diagnostics.log in the app's container, in every build; `scripts/pull-diagnostics.sh`
    /// copies it off a connected phone.
    static let app: DiagnosticsLog = {
        let fm: FileManager = FileManager.default
        let base: URL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return DiagnosticsLog(url: base.appendingPathComponent("DuoVNC", isDirectory: true)
            .appendingPathComponent("picture-diagnostics.log"))
    }()
}
