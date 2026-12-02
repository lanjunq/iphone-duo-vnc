import Foundation
import Testing
@testable import DuoVNCKit

@Suite struct HostImportTests {
    let fp: String = String(repeating: "ab12", count: 16)

    func link(_ s: String) -> HostDraft? {
        guard let url = URL(string: s), case .addHost(let d)? = AppLink(url: url) else { return nil }
        return d
    }

    // MARK: unfold://add

    @Test func addLinkAllFields() {
        let d = link("unfold://add?v=1&host=my-mac.example.ts.net&port=5901&user=alex&name=My%20Mac&fp=\(fp.uppercased())")
        #expect(d == HostDraft(host: "my-mac.example.ts.net", port: 5901, username: "alex", name: "My Mac", hostKeySHA256: fp))
    }

    @Test func addLinkOnlyHost() {
        #expect(link("unfold://add?host=my-mac") == HostDraft(host: "my-mac"))
        #expect(link("UNFOLD://ADD?host=My-Mac.") == HostDraft(host: "my-mac"))
    }

    @Test func addLinkRejects() {
        for s in ["unfold://add", "unfold://add?host=", "unfold://add?host=a%20b", "unfold://add?host=8.8.8.8x..",
                  "unfold://add?host=my-mac&port=0", "unfold://add?host=my-mac&port=65536", "unfold://add?host=my-mac&port=+5",
                  "unfold://add?host=my-mac&port=59a0", "unfold://add?v=2&host=my-mac", "unfold://connect?host=my-mac",
                  "unfold://?host=my-mac", "vnc://my-mac", "https://example.com/add?host=my-mac",
                  "unfold://add?host=alex:secret@my-mac", "unfold://add?host=" + String(repeating: "a", count: 3000)] {
            #expect(link(s) == nil, "\(s)")
        }
    }

    @Test func addLinkDropsPassword() {
        let d = link("unfold://add?host=my-mac&user=alex&password=secret")
        #expect(d?.droppedPassword == true && d?.username == "alex" && d?.host == "my-mac")
        #expect(link("unfold://add?host=my-mac&PW=x")?.droppedPassword == true)
        #expect(link("unfold://add?host=my-mac")?.droppedPassword == false)
    }

    @Test func addLinkFingerprint() {
        #expect(link("unfold://add?host=my-mac&fp=\(fp)")?.hostKeySHA256 == fp)
        // Separators are tolerated; anything that is not exactly 32 bytes of hex is dropped, not trusted.
        let grouped = stride(from: 0, to: 64, by: 2).map { (i: Int) -> String in
            String(Array(fp)[i..<i + 2])
        }.joined(separator: ":")
        #expect(link("unfold://add?host=my-mac&fp=\(grouped)")?.hostKeySHA256 == fp)
        for bad in [String(fp.dropLast()), fp + "0", String(repeating: "g", count: 64), ""] {
            let d = link("unfold://add?host=my-mac&fp=\(bad)")
            #expect(d != nil && d?.hostKeySHA256 == nil, "\(bad)")
        }
    }

    @Test func addLinkFirstParameterWins() {
        #expect(link("unfold://add?host=my-mac&host=other&port=5901&port=5902")?.port == 5901)
        #expect(link("unfold://add?host=my-mac&host=other")?.host == "my-mac")
    }

    @Test func addLinkIPv6() {
        #expect(link("unfold://add?host=fd7a:115c:a1e0::1")?.host == "fd7a:115c:a1e0::1")
        #expect(link("unfold://add?host=%5Bfd7a:115c:a1e0::1%5D")?.host == "fd7a:115c:a1e0::1")
    }

    @Test func addLinkCleansText() {
        let long = String(repeating: "名", count: 200)
        let d = link("unfold://add?host=my-mac&name=\(long.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)&user=%0A%20")
        #expect(d?.name?.count == HostImport.maxNameLength)
        #expect(d?.username == nil)
        #expect(link("unfold://add?host=my-mac&name=a%00b%0Ac")?.name == "abc")
    }

    @Test func publicAddressesAreStillParsed() {
        // The add page applies HostPolicy (and refuses to save a public address); the parser only rejects non-addresses.
        #expect(link("unfold://add?host=8.8.8.8")?.host == "8.8.8.8")
    }

    // MARK: Pasted text

    @Test func pastedBareAddresses() {
        #expect(HostImport.draft(fromText: "  100.64.0.10 \n") == HostDraft(host: "100.64.0.10"))
        #expect(HostImport.draft(fromText: "my-mac:5901") == HostDraft(host: "my-mac", port: 5901))
        #expect(HostImport.draft(fromText: "fd7a:115c:a1e0::1") == HostDraft(host: "fd7a:115c:a1e0::1"))
        #expect(HostImport.draft(fromText: "[fd7a:115c:a1e0::1]:5902") == HostDraft(host: "fd7a:115c:a1e0::1", port: 5902))
        #expect(HostImport.draft(fromText: "[fd7a:115c:a1e0::1]") == HostDraft(host: "fd7a:115c:a1e0::1"))
        #expect(HostImport.draft(fromText: "My-Mac.local") == HostDraft(host: "my-mac.local"))
    }

    @Test func pastedRejects() {
        for s in ["", "   ", "hello world", "my-mac:", "my-mac:99999", "[fd7a::1", "[fd7a::1]x", "a..b", "alex@my-mac",
                  "https://example.com", String(repeating: "a", count: 5000), "vnc://", "vnc://:5900", "unfold://add?host="] {
            #expect(HostImport.draft(fromText: s) == nil, "\(s)")
        }
    }

    @Test func pastedLinks() {
        #expect(HostImport.draft(fromText: "unfold://add?host=my-mac&user=alex")
                == HostDraft(host: "my-mac", username: "alex"))
        #expect(HostImport.draft(fromText: "连接这个：vnc://alex@my-mac.example.ts.net:5901 谢谢")
                == HostDraft(host: "my-mac.example.ts.net", port: 5901, username: "alex"))
        #expect(HostImport.draft(fromText: "VNC://my-mac") == HostDraft(host: "my-mac"))
    }

    // MARK: vnc://

    @Test func vncLinks() {
        #expect(HostImport.draft(fromVNCURL: "vnc://my-mac") == HostDraft(host: "my-mac"))
        #expect(HostImport.draft(fromVNCURL: "vnc://alex:secret@my-mac:5901/path?x=1")
                == HostDraft(host: "my-mac", port: 5901, username: "alex", droppedPassword: true))
        #expect(HostImport.draft(fromVNCURL: "vnc://[fd7a:115c:a1e0::1]:5903")
                == HostDraft(host: "fd7a:115c:a1e0::1", port: 5903))
        #expect(HostImport.draft(fromVNCURL: "vnc://my%20user@my-mac")?.username == "my user")
        for s in ["vnc://my-mac:", "vnc://my-mac:0", "vnc://my-mac:70000", "vnc://", "vnc:my-mac", "ssh://my-mac", "vnc://a b"] {
            #expect(HostImport.draft(fromVNCURL: s) == nil, "\(s)")
        }
    }

    // MARK: .vncloc

    @Test func vncLocPropertyList() throws {
        let xml: String = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>URL</key><string>vnc://alex@my-mac.example.ts.net</string></dict></plist>
        """
        #expect(HostImport.draft(fromVNCLoc: Data(xml.utf8)) == HostDraft(host: "my-mac.example.ts.net", username: "alex"))
        let binary: Data = try PropertyListSerialization.data(fromPropertyList: ["URL": "vnc://my-mac:5901"], format: .binary, options: 0)
        #expect(HostImport.draft(fromVNCLoc: binary) == HostDraft(host: "my-mac", port: 5901))
    }

    @Test func vncLocRejects() throws {
        let noURL: Data = try PropertyListSerialization.data(fromPropertyList: ["Other": "vnc://my-mac"], format: .xml, options: 0)
        let array: Data = try PropertyListSerialization.data(fromPropertyList: ["vnc://my-mac"], format: .xml, options: 0)
        let web: Data = try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.com"], format: .xml, options: 0)
        for d in [Data(), noURL, array, web, Data(repeating: 0x41, count: HostImport.maxFileSize + 1), Data([0xff, 0xfe, 0x00])] {
            #expect(HostImport.draft(fromVNCLoc: d) == nil)
        }
        // Plain text holding a link is accepted.
        #expect(HostImport.draft(fromVNCLoc: Data("vnc://my-mac\n".utf8)) == HostDraft(host: "my-mac"))
    }

    @Test func savedHostNeverCarriesAPassword() {
        let h = HostDraft(host: "my-mac", port: 5901, username: "alex", name: "Office", droppedPassword: true).savedHost
        #expect(h.host == "my-mac" && h.port == 5901 && h.username == "alex" && h.displayName == "Office" && h.authKind == .macAccount)
        #expect(HostDraft(host: "my-mac").savedHost.displayName == "")
    }

    @Test func linkFingerprintIsPinned() {
        let h = link("unfold://add?host=my-mac&fp=\(fp)")?.savedHost
        #expect(h?.knownHostKeySHA256 == fp)
        #expect(HostKeyTrust.evaluate(pinned: h?.knownHostKeySHA256, presented: fp.uppercased()) == .trusted)
        #expect(HostKeyTrust.evaluate(pinned: h?.knownHostKeySHA256, presented: String(repeating: "0", count: 64)) == .mismatch(pinned: fp))
        #expect(link("unfold://add?host=my-mac")?.savedHost.knownHostKeySHA256 == nil)
    }

    // MARK: Filling the add page

    @Test func eachSourceReplacesEveryField() {
        // A link with everything, then a paste that carries only an address: nothing of the link stays.
        var fill = HostFormFill(HostDraft(host: "my-mac", port: 5901, username: "alex", name: "My Mac",
                                          hostKeySHA256: fp, droppedPassword: true))
        #expect(fill.address == "my-mac" && fill.portText == "5901" && fill.username == "alex" && fill.name == "My Mac")
        #expect(fill.pinnedKey == fp && fill.droppedPassword)
        fill = HostFormFill(HostImport.draft(fromText: "vnc://other-mac.local:5944")!)
        #expect(fill == HostFormFill(HostDraft(host: "other-mac.local", port: 5944)))
        #expect(fill.name == "" && fill.username == "" && fill.pinnedKey == nil && !fill.droppedPassword)
        #expect(fill.portText == "5944")
    }

    @Test func nearbyPickIsACompleteSourceToo() {
        let fill = HostFormFill(HostDraft(host: "studio-mac", port: 5900, name: "Studio Mac"))
        #expect(fill == HostFormFill(HostDraft(host: "studio-mac", name: "Studio Mac")))
        #expect(fill.username == "" && fill.pinnedKey == nil && !fill.droppedPassword)
    }
}
