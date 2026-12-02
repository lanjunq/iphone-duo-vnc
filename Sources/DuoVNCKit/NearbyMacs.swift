import Foundation

/// A Mac that advertises Screen Sharing (`_rfb._tcp`) over Bonjour on the local network.
public struct NearbyMac: Hashable, Sendable, Identifiable {
    /// The Bonjour instance name: the Mac's computer name.
    public var name: String
    public var id: String { name }

    public init(name: String) {
        self.name = name
    }
}

/// The parts of "附近的 Mac" that need no network: the list shown, and which address to save for a pick.
public enum NearbyMacs {
    /// One row per Mac, by name: a Mac is seen once per interface it advertises on. Sorted as Finder sorts.
    public static func list(_ names: [String]) -> [NearbyMac] {
        var seen: Set<String> = []
        var unique: [String] = []
        for name in names where !name.isEmpty && seen.insert(name).inserted {
            unique.append(name)
        }
        return unique.sorted { (a: String, b: String) -> Bool in a.localizedStandardCompare(b) == .orderedAscending }
            .map { (n: String) -> NearbyMac in NearbyMac(name: n) }
    }

    /// The Tailscale machine name the Mac most likely has: Tailscale derives it from the host name, so the
    /// first label of the Bonjour target `Example-Mac.local.` lowercased (`example-mac`). nil when the
    /// target is not a `.local` name or the label is not a valid short host name.
    public static func tailscaleCandidate(forTarget target: String) -> String? {
        var name: String = target.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        guard name.hasSuffix(".local") else { return nil }
        let label: String = String(name.dropLast(".local".count))
        guard !label.isEmpty, !label.contains("."), HostPolicy.classify(label).kind == .unresolvedName else { return nil }
        return label
    }

    /// The address to save for a picked Mac: its Tailscale short name when that name resolves only to
    /// Tailscale addresses (the session then runs inside the tunnel), else the `.local` name the Mac
    /// advertised (the add page then shows the usual LAN warning).
    public static func preferredHost(target: String, candidateAddresses: [String]) -> String {
        if let candidate = tailscaleCandidate(forTarget: target), HostPolicy.allTailscale(candidateAddresses) {
            return candidate
        }
        return HostPolicy.normalize(target)
    }
}
