import AppIntents
import Combine
import DuoVNCKit

/// The app's `LinkInbox`: where `ConnectMacIntent` (Shortcuts, Siri, Spotlight, the control), performed in this
/// process, leaves its link for the home screen to route like an opened URL.
@MainActor
final class AppLinkInbox: ObservableObject {
    static let shared: AppLinkInbox = AppLinkInbox()

    @Published private(set) var inbox: LinkInbox = LinkInbox()

    func post(_ link: AppLink) {
        inbox.post(link)
    }

    func take() -> AppLink? {
        inbox.take()
    }
}

/// The app side of `ConnectMacIntent` (Widget/MacIntents.swift).
enum MacIntentRouting {
    @MainActor
    static func route(_ link: AppLink) {
        AppLinkInbox.shared.post(link)
    }
}

/// The App Shortcuts that appear in Shortcuts and Spotlight without any setup, and their Siri phrases.
struct UnfoldShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConnectMacIntent(),
                    phrases: ["Connect to my Mac with \(.applicationName)", "Open my Mac in \(.applicationName)"],
                    shortTitle: "Connect to Mac", systemImageName: "desktopcomputer")
    }
}
