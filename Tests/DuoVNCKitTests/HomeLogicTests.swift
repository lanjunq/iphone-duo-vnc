import Foundation
import Testing
@testable import DuoVNCKit

private let pinnedKey: String = String(repeating: "ab", count: 32)

private func host(_ name: String, _ address: String = "100.64.0.10", auth: HostAuthKind = .macAccount,
                  pinned: Bool = true, at seconds: TimeInterval? = nil) -> SavedHost {
    SavedHost(displayName: name, host: address, username: auth == .macAccount ? "example" : nil, authKind: auth,
              knownHostKeySHA256: pinned && auth == .macAccount ? pinnedKey : nil,
              lastConnectedAt: seconds.map { (s: TimeInterval) -> Date in Date(timeIntervalSince1970: s) })
}

@Suite struct HostOrderingTests {
    @Test func mostRecentFirstNeverConnectedLastInStoredOrder() {
        let a = host("A", at: 100)
        let b = host("B")
        let c = host("C", at: 300)
        let d = host("D")
        let e = host("E", at: 200)
        let names = HostOrdering.byRecentConnection([a, b, c, d, e]).map(\.displayName)
        #expect(names == ["C", "E", "A", "B", "D"])
    }

    @Test func equalTimesKeepStoredOrder() {
        let a = host("A", at: 100)
        let b = host("B", at: 100)
        #expect(HostOrdering.byRecentConnection([a, b]).map(\.displayName) == ["A", "B"])
        #expect(HostOrdering.byRecentConnection([b, a]).map(\.displayName) == ["B", "A"])
        #expect(HostOrdering.byRecentConnection([]).isEmpty)
    }
}

@Suite struct AutoConnectTests {
    let yes: (SavedHost) -> Bool = { (_: SavedHost) -> Bool in true }

    @Test func singleReadyHostConnectsEvenIfNeverConnected() {
        let only = host("我的 Mac mini")
        #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [only], hasCredential: yes) == .connect(only))
    }

    @Test func picksMostRecentlyConnected() {
        let old = host("old", at: 100)
        let recent = host("recent", "100.64.0.11", at: 500)
        let never = host("never", "100.64.0.12")
        #expect(AutoConnect.candidate(in: [old, never, recent]) == recent)
        #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [old, never, recent], hasCredential: yes)
                == .connect(recent))
    }

    @Test func severalHostsNoneConnectedStays() {
        let hosts = [host("a"), host("b")]
        #expect(AutoConnect.candidate(in: hosts) == nil)
        #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: hosts, hasCredential: yes) == .stay(.noCandidate))
        #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [], hasCredential: yes) == .stay(.noCandidate))
    }

    @Test func disabledAndSuppressedStay() {
        let only = host("a")
        #expect(AutoConnect.decide(enabled: false, suppressed: false, hosts: [only], hasCredential: yes) == .stay(.disabled))
        #expect(AutoConnect.decide(enabled: true, suppressed: true, hosts: [only], hasCredential: yes) == .stay(.suppressed))
    }

    @Test func missingCredentialStays() {
        let only = host("a")
        #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [only],
                                   hasCredential: { (_: SavedHost) -> Bool in false }) == .stay(.missingCredential))
    }

    @Test func untrustedMacAccountKeyStaysButVNCPasswordNeedsNoKey() {
        let unpinned = host("a", pinned: false)
        #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [unpinned], hasCredential: yes)
                == .stay(.hostKeyNotTrusted))
        let vnc = host("v", "127.0.0.1", auth: .vncPassword)
        #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [vnc], hasCredential: yes) == .connect(vnc))
    }

    @Test func onlyAllowedAddressesConnect() {
        for address in ["192.168.1.20", "example-mac.local", "8.8.8.8", "mac.example.com", ""] {
            let h = host("a", address)
            #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [h], hasCredential: yes)
                    == .stay(.addressNotAllowed), "address \(address)")
        }
        for address in ["100.64.0.10", "example-mac", "example-mac.tailnet-example.ts.net", "localhost"] {
            let h = host("a", address)
            #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [h], hasCredential: yes) == .connect(h),
                    "address \(address)")
        }
    }

    @Test func recentHostNotReadyDoesNotFallBackToAnother() {
        // The last Mac is the one the user expects; never silently connect a different one.
        let recent = host("recent", "192.168.1.20", at: 500)
        let older = host("older", at: 100)
        #expect(AutoConnect.decide(enabled: true, suppressed: false, hosts: [older, recent], hasCredential: yes)
                == .stay(.addressNotAllowed))
    }

    @Test func onceFiresOnlyTheFirstTime() {
        var once = AutoConnect.Once()
        let first = once.take()
        let second = once.take()
        let third = once.take()
        #expect(first)
        #expect(!second)
        #expect(!third)
    }
}

@Suite struct LastConnectedTextTests {
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }

    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    @Test func formats() {
        let now = date(2026, 11, 25, 10, 30)
        #expect(LastConnectedText.describe(nil, now: now, calendar: calendar) == nil)
        #expect(LastConnectedText.describe(date(2026, 11, 25, 9, 5), now: now, calendar: calendar) == "Last connected today 09:05")
        #expect(LastConnectedText.describe(date(2026, 11, 24, 21, 40), now: now, calendar: calendar) == "Last connected yesterday 21:40")
        #expect(LastConnectedText.describe(date(2026, 11, 20, 8), now: now, calendar: calendar) == "Last connected 11/20")
        #expect(LastConnectedText.describe(date(2025, 3, 4), now: now, calendar: calendar) == "Last connected 3/4/2025")
    }
}

@Suite struct LastConnectedStorageTests {
    @Test func oldFilesWithoutTheFieldStillLoad() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("hosts.json")
        let json = """
        {"version":1,"hosts":[{"id":"6F1C2C1E-0000-4000-8000-000000000001","displayName":"我的 Mac mini",
         "host":"100.64.0.10","port":5900,"username":"example","authKind":"macAccount"}]}
        """
        try Data(json.utf8).write(to: url)
        let hosts = try HostStore(fileURL: url).load()
        #expect(hosts.count == 1)
        #expect(hosts[0].lastConnectedAt == nil)
    }

    @Test func malformedTimestampDropsOnlyTheTimestamp() throws {
        let json = """
        {"id":"6F1C2C1E-0000-4000-8000-000000000001","host":"100.64.0.10","lastConnectedAt":"yesterday"}
        """
        let h = try JSONDecoder().decode(SavedHost.self, from: Data(json.utf8))
        #expect(h.host == "100.64.0.10")
        #expect(h.lastConnectedAt == nil)
    }

    @Test func roundTripsThroughTheStore() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HostStore(fileURL: dir.appendingPathComponent("hosts.json"))
        var h = host("a")
        try store.upsert(h)
        #expect(try store.load().first?.lastConnectedAt == nil)
        h.lastConnectedAt = Date(timeIntervalSinceReferenceDate: 786_000_000.123)
        try store.upsert(h)
        #expect(try store.load() == [h])
        #expect(try String(contentsOf: store.fileURL, encoding: .utf8).contains("lastConnectedAt"))
    }
}
