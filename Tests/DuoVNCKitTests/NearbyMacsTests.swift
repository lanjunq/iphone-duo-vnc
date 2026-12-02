import Foundation
import Testing
@testable import DuoVNCKit

@Suite struct NearbyMacsTests {
    @Test func listDedupesAndSorts() {
        let l = NearbyMacs.list(["Studio iMac", "Mac mini 10", "", "Studio iMac", "Mac mini 9", "MacBook Air"])
        #expect(l.map(\.name) == ["Mac mini 9", "Mac mini 10", "MacBook Air", "Studio iMac"])
        #expect(NearbyMacs.list([]).isEmpty)
    }

    @Test func tailscaleCandidate() {
        #expect(NearbyMacs.tailscaleCandidate(forTarget: "Example-Mac-Mini.local.") == "example-mac-mini")
        #expect(NearbyMacs.tailscaleCandidate(forTarget: "my-mac.local") == "my-mac")
        for t in ["my-mac", "my-mac.example.com.", ".local.", "a.b.local.", "-bad.local.", "名字.local."] {
            #expect(NearbyMacs.tailscaleCandidate(forTarget: t) == nil, "\(t)")
        }
    }

    @Test func preferredHost() {
        let target = "Example-Mac.local."
        #expect(NearbyMacs.preferredHost(target: target, candidateAddresses: ["100.64.0.10"]) == "example-mac")
        #expect(NearbyMacs.preferredHost(target: target, candidateAddresses: ["100.64.0.10", "fd7a:115c:a1e0::a"]) == "example-mac")
        // Not resolvable, resolved elsewhere, or only partly Tailscale: keep the advertised .local name.
        for addrs in [[], ["192.168.1.20"], ["100.64.0.10", "192.168.1.20"], ["8.8.8.8"]] {
            #expect(NearbyMacs.preferredHost(target: target, candidateAddresses: addrs) == "example-mac.local", "\(addrs)")
        }
        #expect(NearbyMacs.preferredHost(target: "weird", candidateAddresses: ["100.64.0.10"]) == "weird")
    }

    @Test func allTailscale() {
        #expect(HostPolicy.allTailscale(["100.100.1.2"]))
        #expect(HostPolicy.allTailscale(["fd7a:115c:a1e0::1", "100.64.0.1"]))
        #expect(!HostPolicy.allTailscale([]))
        #expect(!HostPolicy.allTailscale(["100.64.0.1", "10.0.0.1"]))
        #expect(!HostPolicy.allTailscale(["my-mac.example.ts.net"]))   // names are not addresses
        #expect(!HostPolicy.allTailscale(["127.0.0.1"]))
    }

    @Test func resolverFindsLoopback() async {
        let addrs = await NameResolver.addresses(of: "localhost")
        #expect(addrs.contains("127.0.0.1") || addrs.contains("::1"))
        #expect(await NameResolver.addresses(of: "").isEmpty)
    }
}
