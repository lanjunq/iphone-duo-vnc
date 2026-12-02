import Foundation
import Testing
@testable import DuoVNCKit

@Suite struct WidgetSnapshotTests {
    let a = UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!
    let b = UUID(uuidString: "00000000-0000-4000-8000-00000000000B")!

    func connect(_ s: String) -> UUID? {
        guard let url = URL(string: s), case .connectHost(let id)? = AppLink(url: url) else { return nil }
        return id
    }

    // MARK: unfold://connect

    @Test func connectLinkRoundTrips() {
        let url = AppLink.connectURL(hostID: a)
        #expect(url.absoluteString == "unfold://connect?v=1&id=00000000-0000-4000-8000-00000000000A")
        #expect(connect(url.absoluteString) == a)
        #expect(connect("UNFOLD://CONNECT?id=00000000-0000-4000-8000-00000000000a") == a)
    }

    @Test func connectLinkRejects() {
        for s in ["unfold://connect", "unfold://connect?id=", "unfold://connect?id=my-mac", "unfold://connect?host=my-mac",
                  "unfold://connect?v=2&id=00000000-0000-4000-8000-00000000000A",
                  "https://example.com/connect?id=00000000-0000-4000-8000-00000000000A"] {
            #expect(connect(s) == nil, "\(s)")
        }
    }

    @Test func connectLinkIsNotAnAddLink() {
        guard case .connectHost? = AppLink(url: AppLink.connectURL(hostID: a)) else {
            Issue.record("not a connect link")
            return
        }
        #expect(HostImport.draft(fromText: AppLink.connectURL(hostID: a).absoluteString) == nil)
    }

    // MARK: snapshot

    @Test func snapshotKeepsOnlyIdNameAndTime() throws {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let hosts = [SavedHost(id: a, displayName: "Studio", host: "studio.example.ts.net", username: "alex",
                               knownHostKeySHA256: String(repeating: "ab", count: 32), lastConnectedAt: when),
                     SavedHost(id: b, displayName: "", host: "mini.example.ts.net")]
        let snapshot = WidgetSnapshot(savedHosts: hosts, previewsEnabled: true)
        #expect(snapshot.hosts == [WidgetHost(id: a, name: "Studio", lastConnectedAt: when),
                                   WidgetHost(id: b, name: "mini.example.ts.net")])
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        for secret in ["alex", "studio.example.ts.net", "abab"] { #expect(!json.contains(secret), "\(secret)") }
    }

    @Test func chosenHostFallsBackToTheFirst() {
        let snapshot = WidgetSnapshot(hosts: [WidgetHost(id: a, name: "A"), WidgetHost(id: b, name: "B")], previewsEnabled: true)
        #expect(snapshot.host(chosen: nil)?.id == a)
        #expect(snapshot.host(chosen: b)?.id == b)
        #expect(snapshot.host(chosen: UUID())?.id == a)          // deleted since: the most recent one
        #expect(WidgetSnapshot.empty.host(chosen: a) == nil)
    }

    @Test func storeWritesOnlyChanges() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WidgetSnapshotStore(fileURL: SharedContainer.widgetSnapshotFile(in: dir))
        #expect(store.load() == .empty)                                    // no file yet
        let one = WidgetSnapshot(hosts: [WidgetHost(id: a, name: "A")], previewsEnabled: true)
        #expect(try store.save(one))
        #expect(store.load() == one)
        #expect(try store.save(one) == false)
        var off = one
        off.previewsEnabled = false
        #expect(try store.save(off))
        #expect(store.load() == off)
    }

    @Test func storeIgnoresUnreadableFiles() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("widget-hosts.json")
        let store = WidgetSnapshotStore(fileURL: file)
        try Data("not json".utf8).write(to: file)
        #expect(store.load() == .empty)
        try Data(#"{"version":2,"snapshot":{"hosts":[],"previewsEnabled":true}}"#.utf8).write(to: file)
        #expect(store.load() == .empty)
    }

    @Test func sharedContainerLayout() {
        let container = URL(fileURLWithPath: "/container")
        #expect(SharedContainer.previewsDirectory(in: container).path == "/container/Library/Caches/DuoVNC/previews")
        #expect(SharedContainer.widgetSnapshotFile(in: container).path == "/container/Library/Application Support/DuoVNC/widget-hosts.json")
        #expect(SharedContainer.url(bundle: Bundle(for: WidgetSnapshotStore.self)) == nil)   // no App Group in tests
    }
}

@Suite struct LinkInboxTests {
    let a = UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!
    let b = UUID(uuidString: "00000000-0000-4000-8000-00000000000B")!

    @Test func emptyInboxDoesNotSuppress() {
        var inbox = LinkInbox()
        #expect(inbox.take() == nil)
        #expect(!inbox.suppressesAutoConnect)
    }

    @Test func latestLinkWinsAndIsTakenOnce() {
        var inbox = LinkInbox()
        inbox.post(.connectHost(a))
        inbox.post(.connectHost(b))
        #expect(inbox.take() == .connectHost(b))
        #expect(inbox.take() == nil)
    }

    /// The home screen may take the link before or after it decides the launch-time connection; either way the
    /// automatic connection stays off.
    @Test func suppressesAutoConnectEvenAfterTheLinkWasTaken() {
        var inbox = LinkInbox()
        inbox.post(.connectHost(a))
        #expect(inbox.suppressesAutoConnect)
        _ = inbox.take()
        #expect(inbox.suppressesAutoConnect)
        let host = SavedHost(displayName: "Example", host: "100.64.0.1")
        let decision = AutoConnect.decide(enabled: true, suppressed: inbox.suppressesAutoConnect, hosts: [host],
                                          hasCredential: { _ in true })
        #expect(decision == .stay(.suppressed))
    }

    @Test func connectLinkFollowsTheWidgetRules() {
        let s = WidgetSnapshot(hosts: [WidgetHost(id: a, name: "A"), WidgetHost(id: b, name: "B")], previewsEnabled: false)
        #expect(s.connectLink(chosen: nil) == .connectHost(a))
        #expect(s.connectLink(chosen: b) == .connectHost(b))
        // A deleted Mac falls back to the most recent one.
        #expect(s.connectLink(chosen: UUID(uuidString: "00000000-0000-4000-8000-00000000000C")!) == .connectHost(a))
        // No saved Mac: nothing to connect to, the app only opens.
        #expect(WidgetSnapshot.empty.connectLink(chosen: a) == nil)
    }
}
