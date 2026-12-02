import Foundation

/// A Mac to add, prefilled from outside the add page: an `unfold://add` link, the clipboard, a `.vncloc`
/// file. It never carries a password; a source that had one only sets `droppedPassword`.
public struct HostDraft: Hashable, Sendable {
    /// Normalized as `HostPolicy` does (no brackets or zone id, names lowercased); never `.invalid`.
    public var host: String
    public var port: UInt16
    public var username: String?
    public var name: String?
    /// The server key the Mac itself reported (lowercase hex SHA-256, as `SavedHost.knownHostKeySHA256`).
    public var hostKeySHA256: String?
    /// The source carried a password, which was ignored.
    public var droppedPassword: Bool

    public init(host: String, port: UInt16 = 5900, username: String? = nil, name: String? = nil,
                hostKeySHA256: String? = nil, droppedPassword: Bool = false) {
        self.host = host
        self.port = port
        self.username = username
        self.name = name
        self.hostKeySHA256 = hostKeySHA256
        self.droppedPassword = droppedPassword
    }

    /// The new host the add page starts from. A fingerprint from the source counts as pinned: the first
    /// connection goes through without asking when the Mac presents that key, and is blocked when not.
    public var savedHost: SavedHost {
        SavedHost(displayName: name ?? "", host: host, port: port, username: username, authKind: .macAccount,
                  knownHostKeySHA256: hostKeySHA256)
    }
}

/// The add page's fields a source fills. Every source (a link, a `.vncloc` file, a paste, a nearby Mac)
/// yields a complete set that replaces the previous one as a whole, so nothing from an earlier source is
/// left behind under a new address. The password the user typed is not among them and stays.
public struct HostFormFill: Equatable, Sendable {
    public var address: String
    public var portText: String
    public var name: String
    public var username: String
    public var pinnedKey: String?
    /// Show "the link's password was ignored" under the password.
    public var droppedPassword: Bool

    public init(_ draft: HostDraft) {
        address = draft.host
        portText = String(draft.port)
        name = draft.name ?? ""
        username = draft.username ?? ""
        pinnedKey = draft.hostKeySHA256
        droppedPassword = draft.droppedPassword
    }
}

/// Every link the app is opened with. Each case is one thing the app can be asked to do from outside;
/// a new kind of link is a new case here and a new branch where the app routes them.
public enum AppLink: Hashable, Sendable {
    /// `unfold://add?v=1&host=…&port=…&user=…&name=…&fp=…`: open the add page prefilled. Only `host` is
    /// required. A password parameter is dropped.
    case addHost(HostDraft)
    /// `unfold://connect?v=1&id=<UUID>`: connect to the saved Mac with that id, exactly as tapping its row
    /// on the home screen (the home-screen widgets use it). Only the id travels: nothing that identifies the
    /// Mac outside this app.
    case connectHost(UUID)

    public static let scheme: String = "unfold"

    /// The link a widget opens to connect to the saved Mac `id`.
    public static func connectURL(hostID id: UUID) -> URL {
        URL(string: "\(scheme)://connect?v=1&id=\(id.uuidString)")!
    }

    /// nil for another scheme, an unknown action, a newer format version or a malformed link.
    public init?(url: URL) {
        guard url.absoluteString.count <= HostImport.maxTextLength,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == Self.scheme else { return nil }
        let items: [URLQueryItem] = parts.queryItems ?? []
        // The first occurrence of a parameter wins.
        func value(_ key: String) -> String? {
            items.first(where: { (item: URLQueryItem) -> Bool in item.name == key })?.value
        }
        if let version = value("v"), version != "1" { return nil }
        switch parts.host?.lowercased() {
        case "add":
            guard let host = value("host") else { return nil }
            let port: UInt16
            if let text = value("port") {
                guard let p = HostImport.port(text) else { return nil }
                port = p
            } else {
                port = 5900
            }
            let passwordKeys: Set<String> = ["password", "pass", "pw", "pwd"]
            let dropped: Bool = items.contains { (item: URLQueryItem) -> Bool in passwordKeys.contains(item.name.lowercased()) }
            guard let draft = HostImport.draft(host: host, port: port, username: value("user"), name: value("name"),
                                               fingerprint: value("fp"), droppedPassword: dropped) else { return nil }
            self = .addHost(draft)
        case "connect":
            guard let text = value("id"), let id = UUID(uuidString: text) else { return nil }
            self = .connectHost(id)
        default:
            return nil
        }
    }
}

/// Turns what the user brings from outside (pasted text, a `.vncloc` file) into a `HostDraft`. Pure
/// parsing: nothing is resolved or contacted.
public enum HostImport {
    /// Longer text or links are not addresses.
    public static let maxTextLength: Int = 2048
    /// A `.vncloc` is a small property list; anything bigger is not one.
    public static let maxFileSize: Int = 64 * 1024
    public static let maxNameLength: Int = 64
    static let maxUserLength: Int = 255

    /// Pasted text: an `unfold://add` link, a `vnc://` link (also inside a sentence), or a bare
    /// `host`, `host:port`, `[ipv6]:port` or IPv6 address.
    public static func draft(fromText text: String) -> HostDraft? {
        let trimmed: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxTextLength else { return nil }
        if let token = linkToken(in: trimmed) {
            if let url = URL(string: token), case .addHost(let draft)? = AppLink(url: url) { return draft }
            return draft(fromVNCURL: token)
        }
        guard !trimmed.contains(where: { (c: Character) -> Bool in c.isWhitespace }) else { return nil }
        return bareAddress(trimmed)
    }

    /// The contents of a macOS Screen Sharing `.vncloc` file: a property list whose `URL` is a `vnc://`
    /// link. Plain text holding such a link is accepted too.
    public static func draft(fromVNCLoc data: Data) -> HostDraft? {
        guard !data.isEmpty, data.count <= maxFileSize else { return nil }
        // Bare text also parses as an old-style property list (a string); only a dictionary is a .vncloc.
        if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil), !(plist is String) {
            guard let dict = plist as? [String: Any], let link = dict["URL"] as? String else { return nil }
            return draft(fromVNCURL: link.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return draft(fromText: text)
    }

    /// `vnc://[user[:password]@]host[:port]`; the password is dropped, path and query are ignored.
    public static func draft(fromVNCURL link: String) -> HostDraft? {
        guard link.count <= maxTextLength, let parts = URLComponents(string: link),
              parts.scheme?.lowercased() == "vnc", let host = parts.host, !host.isEmpty else { return nil }
        // URLComponents.port is nil for an empty or out-of-range port; tell those apart from "no port".
        var port: UInt16 = 5900
        if hasPortSuffix(link) {
            guard let p = parts.port, let valid = UInt16(exactly: p), valid > 0 else { return nil }
            port = valid
        }
        return draft(host: host, port: port, username: parts.user, name: nil, fingerprint: nil,
                     droppedPassword: !(parts.password ?? "").isEmpty)
    }

    // MARK: Pieces

    /// Validates and normalizes the fields every source shares. nil when the host is not an address.
    static func draft(host: String, port: UInt16, username: String?, name: String?, fingerprint: String?,
                      droppedPassword: Bool) -> HostDraft? {
        let rawHost: String = host.trimmingCharacters(in: .whitespacesAndNewlines)
        // A user or password smuggled into the host field is not an address.
        guard !rawHost.contains("@") else { return nil }
        let c: HostPolicy.Classification = HostPolicy.classify(rawHost)
        guard c.kind != .invalid else { return nil }
        return HostDraft(host: c.normalizedHost, port: port, username: text(username, max: maxUserLength),
                         name: text(name, max: maxNameLength), hostKeySHA256: self.fingerprint(fingerprint),
                         droppedPassword: droppedPassword)
    }

    /// 1–65535 in plain decimal.
    static func port(_ text: String) -> UInt16? {
        guard !text.isEmpty, text.count <= 5, text.allSatisfy({ (c: Character) -> Bool in c.isASCII && c.isNumber }),
              let v = Int(text), v >= 1, v <= 65535 else { return nil }
        return UInt16(v)
    }

    /// A SHA-256 in hex (separators allowed), lowercased; nil when absent or not exactly 32 bytes of hex.
    static func fingerprint(_ text: String?) -> String? {
        guard let text = text else { return nil }
        let hex: String = HostKeyTrust.normalize(text)
        guard hex.count == 64, hex.allSatisfy({ (c: Character) -> Bool in c.isHexDigit }) else { return nil }
        return hex
    }

    /// Trimmed, without control characters, capped; nil when empty. Over-long text is cut, not refused:
    /// it is only a label or a hint.
    public static func text(_ value: String?, max: Int) -> String? {
        guard let value = value else { return nil }
        let clean: String = String(value.unicodeScalars.filter { (s: Unicode.Scalar) -> Bool in
            !CharacterSet.controlCharacters.contains(s)
        }.map(Character.init)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return String(clean.prefix(max))
    }

    /// The first `unfold://` or `vnc://` link in the text, up to the next whitespace.
    static func linkToken(in text: String) -> String? {
        let lower: String = text.lowercased()
        let starts: [Range<String.Index>] = ["unfold://", "vnc://"].compactMap { (prefix: String) -> Range<String.Index>? in
            lower.range(of: prefix)
        }
        guard let first = starts.min(by: { (a: Range<String.Index>, b: Range<String.Index>) -> Bool in a.lowerBound < b.lowerBound })
        else { return nil }
        // Lowercasing never changes the offsets of the ASCII prefixes looked for here.
        let offset: Int = lower.distance(from: lower.startIndex, to: first.lowerBound)
        let start: String.Index = text.index(text.startIndex, offsetBy: offset)
        let end: String.Index = text[start...].firstIndex(where: { (c: Character) -> Bool in c.isWhitespace }) ?? text.endIndex
        return String(text[start..<end])
    }

    /// Whether the authority of a `scheme://authority/...` link ends in `:<something>` (a port, maybe empty).
    static func hasPortSuffix(_ link: String) -> Bool {
        guard let schemeEnd = link.range(of: "://") else { return false }
        var authority: Substring = link[schemeEnd.upperBound...]
        if let end = authority.firstIndex(where: { (c: Character) -> Bool in c == "/" || c == "?" || c == "#" }) {
            authority = authority[..<end]
        }
        if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }
        if authority.hasPrefix("[") { return authority.contains("]:") }
        return authority.contains(":")
    }

    /// `host`, `host:port`, `[ipv6]` or `[ipv6]:port`, or a bare IPv6 address (no port then).
    static func bareAddress(_ text: String) -> HostDraft? {
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            let host: String = String(text[text.index(after: text.startIndex)..<close])
            let rest: Substring = text[text.index(after: close)...]
            if rest.isEmpty { return draft(host: host, port: 5900, username: nil, name: nil, fingerprint: nil, droppedPassword: false) }
            guard rest.hasPrefix(":"), let port = port(String(rest.dropFirst())) else { return nil }
            return draft(host: host, port: port, username: nil, name: nil, fingerprint: nil, droppedPassword: false)
        }
        let colons: Int = text.filter { (c: Character) -> Bool in c == ":" }.count
        if colons == 1, let colon = text.firstIndex(of: ":") {
            guard let port = port(String(text[text.index(after: colon)...])) else { return nil }
            return draft(host: String(text[..<colon]), port: port, username: nil, name: nil, fingerprint: nil,
                         droppedPassword: false)
        }
        return draft(host: text, port: 5900, username: nil, name: nil, fingerprint: nil, droppedPassword: false)
    }
}
