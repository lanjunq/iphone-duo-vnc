import Foundation

/// A saved Mac as the home-screen widgets see it: its id, the name the home screen shows and when it
/// last connected. No address, user name, key fingerprint or password.
public struct WidgetHost: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var lastConnectedAt: Date?

    public init(id: UUID, name: String, lastConnectedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.lastConnectedAt = lastConnectedAt
    }
}

/// What the app tells the widgets: the saved Macs in home-screen order and whether desktop previews are
/// on. The app writes it into the shared container whenever it changes; the widget extension only reads it.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public var hosts: [WidgetHost]
    public var previewsEnabled: Bool

    public static let empty: WidgetSnapshot = WidgetSnapshot(hosts: [], previewsEnabled: false)

    public init(hosts: [WidgetHost], previewsEnabled: Bool) {
        self.hosts = hosts
        self.previewsEnabled = previewsEnabled
    }

    /// From the home screen's hosts (already in home order). A host without a name shows its address,
    /// as on the home screen.
    public init(savedHosts: [SavedHost], previewsEnabled: Bool) {
        self.hosts = savedHosts.map { (h: SavedHost) -> WidgetHost in
            WidgetHost(id: h.id, name: h.displayName.isEmpty ? h.host : h.displayName, lastConnectedAt: h.lastConnectedAt)
        }
        self.previewsEnabled = previewsEnabled
    }

    /// The Mac a widget shows: the one it was set to, or the first on the home screen (the most recently
    /// connected) when it was set to none or to a Mac that has since been deleted. nil with no saved Mac.
    public func host(chosen id: UUID?) -> WidgetHost? {
        if let id = id, let chosen = hosts.first(where: { (h: WidgetHost) -> Bool in h.id == id }) { return chosen }
        return hosts.first
    }
}

/// Reads and writes the `WidgetSnapshot` file. Thread-safe (internally locked).
/// File format: `{"version":1,"snapshot":{...}}`.
public final class WidgetSnapshotStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    private struct FileFormat: Codable {
        var version: Int
        var snapshot: WidgetSnapshot
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The stored snapshot; `.empty` when there is none or it cannot be read (a newer version included).
    public func load() -> WidgetSnapshot {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL),
                  let file = try? JSONDecoder().decode(FileFormat.self, from: data), file.version == 1 else { return .empty }
            return file.snapshot
        }
    }

    /// Writes `snapshot` unless the file already holds it. Returns whether it wrote. Names are not secret
    /// and the widgets read them while the device is locked, so the file keeps the default protection.
    @discardableResult
    public func save(_ snapshot: WidgetSnapshot) throws -> Bool {
        guard load() != snapshot else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(FileFormat(version: 1, snapshot: snapshot))
        try lock.withLock {
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
            } catch {
                throw HostStoreError.ioFailed(error.localizedDescription)
            }
        }
        return true
    }
}

/// The App Group container the app and its widget extension share. Its identifier comes from the
/// `DuoVNCAppGroup` key both Info.plists carry (derived from the bundle id at build time).
public enum SharedContainer {
    public static let infoKey: String = "DuoVNCAppGroup"

    /// The container of `bundle`'s App Group; nil when the bundle names none or the process is not
    /// entitled to it.
    public static func url(bundle: Bundle = .main) -> URL? {
        guard let group = bundle.object(forInfoDictionaryKey: infoKey) as? String, !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    /// Desktop previews (`PreviewStore`): under Library/Caches, not backed up.
    public static func previewsDirectory(in container: URL) -> URL {
        container.appendingPathComponent("Library/Caches/DuoVNC/previews", isDirectory: true)
    }

    /// The `WidgetSnapshot` file.
    public static func widgetSnapshotFile(in container: URL) -> URL {
        container.appendingPathComponent("Library/Application Support/DuoVNC/widget-hosts.json")
    }
}
