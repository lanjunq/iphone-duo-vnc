import Foundation

/// Links handed to the app from inside its own process rather than through the system opening a URL: the
/// "Connect to Mac" App Intent (Shortcuts, Siri, Spotlight, the Control Center control) runs in the app and
/// posts its link here. The home screen takes it and routes it exactly like an opened `unfold://` link, so the
/// inbox is a second source of links, not a second router.
public struct LinkInbox: Equatable, Sendable {
    /// The link not yet routed. A newer one replaces it: the latest request is what the user wants now.
    public private(set) var pending: AppLink?
    /// Whether anything was ever posted in this process.
    public private(set) var receivedAny: Bool = false

    public init() {}

    public mutating func post(_ link: AppLink) {
        pending = link
        receivedAny = true
    }

    /// The pending link, once.
    public mutating func take() -> AppLink? {
        defer { pending = nil }
        return pending
    }

    /// A launch that an intent asked for shows what the intent asked for, not the automatic connection to the
    /// last Mac (`AutoConnect`), whichever of the two reaches the home screen first.
    public var suppressesAutoConnect: Bool { receivedAny }
}

extension WidgetSnapshot {
    /// What connecting to the Mac `chosen` (nil = the most recent) asks the app to do: connect to that Mac, or
    /// to the most recent one when it has been deleted; nil with no saved Mac (only the app opens).
    public func connectLink(chosen id: UUID?) -> AppLink? {
        host(chosen: id).map { (h: WidgetHost) -> AppLink in .connectHost(h.id) }
    }
}
