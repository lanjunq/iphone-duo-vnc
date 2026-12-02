import Foundation

/// Order of the saved hosts on the home screen.
public enum HostOrdering {
    /// Most recently connected first; hosts never connected follow in their stored order.
    public static func byRecentConnection(_ hosts: [SavedHost]) -> [SavedHost] {
        let indexed: [(offset: Int, element: SavedHost)] = Array(hosts.enumerated())
        let sorted: [(offset: Int, element: SavedHost)] = indexed.sorted { (a: (offset: Int, element: SavedHost),
                                                                            b: (offset: Int, element: SavedHost)) -> Bool in
            switch (a.element.lastConnectedAt, b.element.lastConnectedAt) {
            case let (x?, y?):
                return x != y ? x > y : a.offset < b.offset
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return a.offset < b.offset
            }
        }
        return sorted.map { (pair: (offset: Int, element: SavedHost)) -> SavedHost in pair.element }
    }
}

/// "Connect to the last Mac when the app opens": which host, and whether it can start without asking
/// the user for anything.
public enum AutoConnect {
    public enum Reason: Equatable, Sendable {
        /// The setting is off.
        case disabled
        /// Something else already decides what the launch shows (a link or file the app was opened with, or a
        /// development launch argument).
        case suppressed
        /// No hosts, or several hosts and none of them ever connected.
        case noCandidate
        /// No stored password (or no user name for a Mac account).
        case missingCredential
        /// A Mac-account host whose server key has not been trusted yet (the first connection asks).
        case hostKeyNotTrusted
        /// The address is not one `HostPolicy` allows silently (LAN warning, public block, invalid).
        case addressNotAllowed
    }

    public enum Decision: Equatable, Sendable {
        case connect(SavedHost)
        case stay(Reason)
    }

    /// The host an automatic connection would go to: the most recently connected one; with exactly one
    /// saved host, that host even if it never connected.
    public static func candidate(in hosts: [SavedHost]) -> SavedHost? {
        if hosts.count == 1 { return hosts[0] }
        let connected: [SavedHost] = hosts.filter { (h: SavedHost) -> Bool in h.lastConnectedAt != nil }
        return HostOrdering.byRecentConnection(connected).first
    }

    /// Decides once, at launch. `hasCredential` reports whether the host's login can be filled from
    /// storage (password and, for a Mac account, user name).
    public static func decide(enabled: Bool, suppressed: Bool, hosts: [SavedHost],
                              hasCredential: (SavedHost) -> Bool) -> Decision {
        guard enabled else { return .stay(.disabled) }
        guard !suppressed else { return .stay(.suppressed) }
        guard let host = candidate(in: hosts) else { return .stay(.noCandidate) }
        guard hasCredential(host) else { return .stay(.missingCredential) }
        // VNC-password logins (type 2) have no server key to trust; Mac-account logins prompt on first use.
        if host.authKind == .macAccount && (host.knownHostKeySHA256 ?? "").isEmpty {
            return .stay(.hostKeyNotTrusted)
        }
        guard HostPolicy.classify(host.host).decision == .allow else { return .stay(.addressNotAllowed) }
        return .connect(host)
    }

    /// Lets the launch decision run once per process: later appearances of the home screen (after a
    /// session ends, or after returning from the background) never connect again by themselves.
    public struct Once: Sendable {
        private var used: Bool = false

        public init() {}

        /// true the first time only.
        public mutating func take() -> Bool {
            if used { return false }
            used = true
            return true
        }
    }
}

/// The home-screen subtitle for a host's last connection.
public enum LastConnectedText {
    /// "Last connected today 09:12", "… yesterday 21:40", "… 11/20", "… 3/4/2025" (in Chinese "上次连接 今天 09:12",
    /// "上次连接 11月20日", "上次连接 2025年3月4日"); nil when never.
    public static func describe(_ date: Date?, now: Date, calendar: Calendar) -> String? {
        guard let date = date else { return nil }
        let time: DateComponents = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let hm: String = String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
        let month: Int = time.month ?? 0, day: Int = time.day ?? 0
        let year: String = String(time.year ?? 0)  // a String, so it is not formatted as "2,025"
        if calendar.isDate(date, inSameDayAs: now) {
            return String(localized: "Last connected today \(hm)", bundle: .module)
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "Last connected yesterday \(hm)", bundle: .module)
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return String(localized: "Last connected \(month)/\(day)", bundle: .module)
        } else {
            return String(localized: "Last connected \(month)/\(day)/\(year)", bundle: .module)
        }
    }
}
