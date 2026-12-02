import AppIntents
import SwiftUI
import WidgetKit
import DuoVNCKit

// Home-screen widgets (spec/widgets.md). They only read what the app put in the shared App Group
// container: the `WidgetSnapshot` and the desktop previews. They never connect to a Mac.

@main
struct UnfoldWidgets: WidgetBundle {
    var body: some Widget {
        ConnectWidget()
        DesktopWidget()
    }
}

/// systemSmall: tap to connect.
struct ConnectWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "ConnectMac", intent: SelectMacIntent.self, provider: MacTimelineProvider(readsPreview: false)) { entry in
            ConnectWidgetView(content: entry.content)
                .widgetURL(entry.content.url)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Connect to Mac")
        .description("Tap to connect to this Mac.")
        .supportedFamilies([.systemSmall])
    }
}

/// systemMedium: the desktop the app saw last, tap to connect.
struct DesktopWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "DesktopPreview", intent: SelectMacIntent.self, provider: MacTimelineProvider(readsPreview: true)) { entry in
            DesktopWidgetView(content: entry.content)
                .widgetURL(entry.content.url)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Desktop Preview")
        .description("The desktop from your last connection. Tap to connect to this Mac.")
        .supportedFamilies([.systemMedium])
    }
}

// MARK: - Configuration

/// Which Mac a widget is for: "最近连接" (the first on the home screen) or one saved Mac.
struct MacEntity: AppEntity {
    static let mostRecentID: String = "recent"
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery: MacQuery = MacQuery()

    /// `mostRecentID` or a saved host's id.
    let id: String
    let name: String

    static var mostRecent: MacEntity { MacEntity(id: mostRecentID, name: String(localized: "Most Recent")) }

    var hostID: UUID? { UUID(uuidString: id) }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct MacQuery: EntityQuery {
    func entities(for identifiers: [MacEntity.ID]) async throws -> [MacEntity] {
        all().filter { (e: MacEntity) -> Bool in identifiers.contains(e.id) }
    }

    func suggestedEntities() async throws -> [MacEntity] {
        all()
    }

    func defaultResult() async -> MacEntity? {
        .mostRecent
    }

    private func all() -> [MacEntity] {
        [MacEntity.mostRecent] + SharedData.snapshot().hosts.map { (h: WidgetHost) -> MacEntity in
            MacEntity(id: h.id.uuidString, name: h.name)
        }
    }
}

struct SelectMacIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Mac"
    static let description: IntentDescription = IntentDescription("Which Mac the widget shows and connects to.")
    /// Only configures widgets; not an action for Shortcuts or Siri.
    static let isDiscoverable: Bool = false

    @Parameter(title: "Mac")
    var mac: MacEntity?
}

// MARK: - Timeline

struct MacEntry: TimelineEntry {
    let date: Date
    let content: MacWidgetContent
}

/// One entry now and one at the next midnight, so "今天" turns into "昨天" on time. Nothing else changes
/// unless the app writes new data, and then the app reloads the timelines itself.
struct MacTimelineProvider: AppIntentTimelineProvider {
    /// The small widget shows no picture and does not read one.
    let readsPreview: Bool

    /// A preview that exists but cannot be read (complete file protection while the device is locked) is
    /// tried again after this long.
    static let lockedRetry: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> MacEntry {
        Self.example(now: Date())
    }

    func snapshot(for configuration: SelectMacIntent, in context: Context) async -> MacEntry {
        // The widget gallery shows an example, never this phone's Macs or their desktops.
        if context.isPreview { return Self.example(now: Date()) }
        return entries(for: configuration, now: Date()).entries[0]
    }

    /// Example content for the placeholder and the widget gallery: a made-up Mac, no picture.
    static func example(now: Date) -> MacEntry {
        MacEntry(date: now, content: MacWidgetContent(host: WidgetHost(id: UUID(), name: String(localized: "My Mac"), lastConnectedAt: now),
                                                      preview: nil, date: now))
    }

    func timeline(for configuration: SelectMacIntent, in context: Context) async -> Timeline<MacEntry> {
        let now = Date()
        let (entries, locked) = entries(for: configuration, now: now)
        return Timeline(entries: entries, policy: locked ? .after(now.addingTimeInterval(Self.lockedRetry)) : .atEnd)
    }

    private func entries(for configuration: SelectMacIntent, now: Date) -> (entries: [MacEntry], previewLocked: Bool) {
        let snapshot: WidgetSnapshot = SharedData.snapshot()
        let host: WidgetHost? = snapshot.host(chosen: configuration.mac?.hostID)
        var preview: UIImage? = nil
        var locked = false
        if readsPreview, snapshot.previewsEnabled, let host = host, let store = SharedData.previewStore() {
            preview = store.data(for: host.id).flatMap { (d: Data) -> UIImage? in UIImage(data: d) }
            locked = preview == nil && store.storedIDs().contains(host.id)
        }
        var result: [MacEntry] = [MacEntry(date: now, content: MacWidgetContent(host: host, preview: preview, date: now))]
        if let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) {
            result.append(MacEntry(date: midnight, content: MacWidgetContent(host: host, preview: preview, date: midnight)))
        }
        return (result, locked)
    }
}

/// The App Group data the app writes (`SharedContainer`).
enum SharedData {
    static func snapshot() -> WidgetSnapshot {
        guard let container = SharedContainer.url() else { return .empty }
        return WidgetSnapshotStore(fileURL: SharedContainer.widgetSnapshotFile(in: container)).load()
    }

    static func previewStore() -> PreviewStore? {
        SharedContainer.url().map { (c: URL) -> PreviewStore in PreviewStore(directory: SharedContainer.previewsDirectory(in: c)) }
    }
}
