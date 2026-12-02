import Foundation
import Testing
@testable import RFBBase

private func hex(_ s: String) -> Data {
    var out = Data()
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

/// A payload as a Mac sent it (macOS 27.0.1) for the copied text "clipprobe-D4": three flavors with
/// attributes, zlib with a sync flush and no final block.
private let macPayload = hex("""
78da74503d0bc230143c3f4687e2e0c7ee9a8a2022889bae22b4836b1aa306d2e69146d07f6f522b1d6af386f0ee1d77ef1e80018009\
3d33ad44fc74b72d23cd55c19c7c397c5f6044c2e43127d23236a57b93f4d830d0fd3f6d66454999e1f6ca6acaf89424ceaae27eaee0f4\
8b46b55dae72f963ce82e1b2f2de8907b7a5747bafcf82c1486845644d26d961edfb4563e82cbf2aa74cc135cbb9682fdfeb5a3e3d5ed2\
3fdad3e614ab4d5baedf7d8b8af32fdabc23da6a1372434043817c59186490603860fd010000ffff
""")

private func pack(_ flavors: [(String, [UInt8])]) -> Data {
    var b = ByteBuilder()
    b.u32(UInt32(flavors.count))
    for (name, data) in flavors {
        let n = Array(name.utf8)
        b.u32(UInt32(n.count)); b.bytes(n); b.u32(0); b.u32(0)
        b.u32(UInt32(data.count)); b.bytes(data)
    }
    return b.data
}

@Suite struct AppleClipboardTests {
    @Test func decodesWhatAMacSent() {
        let plain = AppleClipboard.inflateSyncFlush(macPayload, maxOutput: 1 << 20)
        #expect(plain?.count == 411)
        let types = AppleClipboard.flavors(plain ?? Data())?.map(\.type)
        #expect(types == ["public.utf8-plain-text", "com.apple.traditional-mac-plain-text", "public.utf16-plain-text"])
        #expect(AppleClipboard.text(fromCompressed: macPayload) == "clipprobe-D4")
    }

    @Test func roundTripsTextAsAnUnfinishedStream() {
        let text = "agent output 你好 😀\nline 2"
        let z = AppleClipboard.deflateSyncFlush(AppleClipboard.packText(text))
        #expect(z.suffix(4) == Data([0, 0, 0xff, 0xff]))     // sync flush marker, no final block
        #expect(AppleClipboard.text(fromCompressed: z) == text)
    }

    @Test func messageHeaderCarriesBothLengths() {
        let m = [UInt8](AppleClipboard.clipboardMessage(text: "abc", requestID: 9))
        #expect(Array(m[0..<8]) == [31, 0, 0, 0, 0, 0, 0, 9])
        let plain = Int(m[8]) << 24 | Int(m[9]) << 16 | Int(m[10]) << 8 | Int(m[11])
        let z = Int(m[12]) << 24 | Int(m[13]) << 16 | Int(m[14]) << 8 | Int(m[15])
        #expect(plain == AppleClipboard.packText("abc").count)
        #expect(z == m.count - 16)
    }

    @Test func fallsBackToUTF16AndIgnoresOtherFlavors() {
        let utf16 = Array("文字".data(using: .utf16BigEndian)!)
        #expect(AppleClipboard.text(fromPayload: pack([("public.png", [1, 2, 3]), ("public.utf16-plain-text", utf16)])) == "文字")
        #expect(AppleClipboard.text(fromPayload: pack([("public.png", [1, 2, 3])])) == nil)
        #expect(AppleClipboard.text(fromPayload: pack([])) == nil)
    }

    @Test func malformedPayloadsGiveNil() {
        let good = [UInt8](pack([("public.utf8-plain-text", Array("hello".utf8))]))
        for cut in 0..<good.count {
            #expect(AppleClipboard.text(fromPayload: Data(good[0..<cut])) == nil)
        }
        var huge = good
        huge[3] = 0xff     // flavor count far beyond the payload
        #expect(AppleClipboard.flavors(Data(huge)) == nil)
        #expect(AppleClipboard.text(fromCompressed: Data([0x78, 0x9c, 0xff, 0xff])) == nil)
    }

    @Test func inflateStopsAtTheOutputLimit() {
        let z = AppleClipboard.deflateSyncFlush(Data(count: 100_000))
        #expect(AppleClipboard.inflateSyncFlush(z, maxOutput: 100_000)?.count == 100_000)
        #expect(AppleClipboard.inflateSyncFlush(z, maxOutput: 99_999) == nil)
    }

    @Test func controlMessages() {
        #expect([UInt8](AppleClipboard.clipboardRequest(id: 0x0102_0304)) == [11, 0, 0, 0, 1, 2, 3, 4])
        #expect([UInt8](AppleClipboard.autoPasteboard(watch: true)) == [21, 0, 0, 1, 0, 0, 0, 0])
        #expect([UInt8](AppleClipboard.statusMessage(command: 2)) == [20, 0, 0, 4, 0, 1, 0, 2])
        let info = [UInt8](AppleClipboard.viewerInfo(understoodServerTypes: [0, 20, 31]))
        #expect(info.count == 66 && info[0] == 33 && info[5] == 1)
        #expect(info[34] == 0x80 && info[36] == 0x08 && info[37] == 0x01)
        #expect(ServerInfo.isAppleScreenSharing(serverVersion: "003.889"))
        #expect(!ServerInfo.isAppleScreenSharing(serverVersion: "003.008"))
    }
}
