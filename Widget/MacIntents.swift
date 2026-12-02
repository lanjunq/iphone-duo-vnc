import AppIntents
import Foundation
import DuoVNCKit

// The Mac entity and the "Connect to Mac" action (spec/shortcuts-and-controls.md). Compiled into both the app
// and the widget extension: the widgets and the control configure with `MacEntity`, and an intent that opens
// the app must be in the app too, where the system runs it.

/// Which Mac: "最近连接" (the first on the home screen) or one saved Mac.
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

/// Opens Unfold and connects to a saved Mac, exactly as tapping its row on the home screen. Carries no
/// credential or address and returns nothing: the only effect is the app opening and starting that connection.
struct ConnectMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to Mac"
    static let description: IntentDescription = IntentDescription("Opens Unfold and connects to a saved Mac.")
    /// Runs in the app, in the foreground.
    static let supportedModes: IntentModes = .foreground
    /// From the Lock Screen the system asks to unlock first.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Mac")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Connect to \(\.$mac)")
    }

    init() {}

    init(mac: MacEntity?) {
        self.mac = mac
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        // No saved Mac: opening the app is all there is to do.
        if let link = SharedData.snapshot().connectLink(chosen: mac?.hostID) {
            MacIntentRouting.route(link)
        }
        return .result()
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
