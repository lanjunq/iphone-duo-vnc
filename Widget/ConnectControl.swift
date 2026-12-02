import AppIntents
import SwiftUI
import WidgetKit
import DuoVNCKit

// The "Connect to Mac" control for Control Center, the Lock Screen and the Action button
// (spec/shortcuts-and-controls.md). Tapping it runs `ConnectMacIntent`, which the system performs in the app.

struct ConnectControl: ControlWidget {
    static let kind: String = "ConnectMacControl"

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: Self.kind, provider: ConnectControlProvider()) { (value: ConnectControlValue) in
            ControlWidgetButton(action: ConnectMacIntent(mac: value.mac)) {
                Label(value.name ?? "Unfold", systemImage: "desktopcomputer")
            }
        }
        .displayName("Connect to Mac")
        .description("Connect to a Mac from Control Center or the Lock Screen.")
    }
}

/// What the control shows and does: the name of the Mac it connects to (nil with no saved Mac), and the Mac
/// as configured (nil = the most recent).
struct ConnectControlValue {
    let name: String?
    let mac: MacEntity?
}

struct ConnectControlProvider: AppIntentControlValueProvider {
    /// The controls gallery shows an example, never this phone's Macs.
    func previewValue(configuration: SelectMacControlIntent) -> ConnectControlValue {
        ConnectControlValue(name: String(localized: "My Mac"), mac: configuration.mac)
    }

    func currentValue(configuration: SelectMacControlIntent) async throws -> ConnectControlValue {
        ConnectControlValue(name: SharedData.snapshot().host(chosen: configuration.mac?.hostID)?.name, mac: configuration.mac)
    }
}

struct SelectMacControlIntent: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Mac"
    static let description: IntentDescription = IntentDescription("Which Mac the control connects to.")
    /// Only configures the control; not an action for Shortcuts or Siri.
    static let isDiscoverable: Bool = false

    @Parameter(title: "Mac")
    var mac: MacEntity?
}

/// The extension never routes a link: `ConnectMacIntent` opens the app, and the system performs it there
/// (App/AppLinkInbox.swift). This keeps the shared intent compiling here.
enum MacIntentRouting {
    @MainActor
    static func route(_ link: AppLink) {}
}
