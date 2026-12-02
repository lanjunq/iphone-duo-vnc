import Foundation
import ObjectiveC
import HPCore

/// AVConference is a private framework: it is loaded only here, in this macOS probe, to compare the app's
/// offers with the ones the Mac makes and to read answers. The app never uses it.
///
/// Probe-only helper: asks the Mac's own AVConference framework (private, loaded with dlopen) to
/// make media offers and to interpret the server's answers. Never part of the app; it tells the spike
/// what a well-formed offer looks like and lets it read answers without guessing their format.
enum AVC {
    static let loaded: Bool = dlopen("/System/Library/PrivateFrameworks/AVConference.framework/AVConference", RTLD_NOW) != nil

    typealias InitMode = @convention(c) (AnyObject, Selector, Int64, NSDictionary?, UnsafeMutablePointer<NSError?>?) -> AnyObject?
    typealias GetObj = @convention(c) (AnyObject, Selector) -> AnyObject?
    typealias SetAnswer = @convention(c) (AnyObject, Selector, NSData, UnsafeMutablePointer<NSError?>?) -> Bool
    typealias GenConfig = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> AnyObject?

    final class Negotiator {
        let obj: AnyObject
        init?(mode: Int64, options: [String: Any] = [:]) {
            guard loaded, let cls = NSClassFromString("AVCMediaStreamNegotiator") as? NSObject.Type else { return nil }
            let allocated = cls.perform(NSSelectorFromString("alloc"))!.takeUnretainedValue()
            let sel = NSSelectorFromString("initWithMode:options:error:")
            guard let m = class_getInstanceMethod(cls, sel) else { return nil }
            let f = unsafeBitCast(method_getImplementation(m), to: InitMode.self)
            var err: NSError?
            guard let o = f(allocated, sel, mode, options as NSDictionary, &err) else {
                log("AVC negotiator mode \(mode) failed: \(String(describing: err))"); return nil
            }
            obj = o
        }
        func get(_ name: String) -> AnyObject? {
            let sel = NSSelectorFromString(name)
            guard let m = class_getInstanceMethod(object_getClass(obj), sel) else { return nil }
            return unsafeBitCast(method_getImplementation(m), to: GetObj.self)(obj, sel)
        }
        var offer: [UInt8] { (get("offer") as? Data).map { Array($0) } ?? [] }
        func setAnswer(_ answer: [UInt8]) -> String {
            let sel = NSSelectorFromString("setAnswer:withError:")
            guard let m = class_getInstanceMethod(object_getClass(obj), sel) else { return "no setAnswer:withError:" }
            var err: NSError?
            let ok = unsafeBitCast(method_getImplementation(m), to: SetAnswer.self)(obj, sel, Data(answer) as NSData, &err)
            guard ok else { return "setAnswer failed: \(String(describing: err))" }
            let gsel = NSSelectorFromString("generateMediaStreamConfigurationWithError:")
            guard let gm = class_getInstanceMethod(object_getClass(obj), gsel) else { return "answer accepted" }
            var gerr: NSError?
            let cfg = unsafeBitCast(method_getImplementation(gm), to: GenConfig.self)(obj, gsel, &gerr)
            return "answer accepted; configuration: \(cfg.map { String(describing: $0) } ?? "nil \(String(describing: gerr))")"
        }
    }
}

/// Minimal protobuf dump for diagnostics (wire types 0, 1, 2, 5; nested messages guessed).
func protobufDump(_ b: [UInt8], indent: String = "", depth: Int = 0) -> String {
    var out = ""
    var i = 0
    func varint() -> UInt64? {
        var r: UInt64 = 0, s: UInt64 = 0
        while i < b.count { let c = b[i]; i += 1; r |= UInt64(c & 0x7f) << s; s += 7; if c < 0x80 { return r } }
        return nil
    }
    while i < b.count {
        guard let key = varint() else { return out + indent + "<truncated>\n" }
        let field = key >> 3, type = key & 7
        switch type {
        case 0: out += "\(indent)f\(field) = \(varint() ?? 0)\n"
        case 1: guard i + 8 <= b.count else { return out }; out += "\(indent)f\(field) fixed64 \(hexString(b[i..<(i + 8)]))\n"; i += 8
        case 5: guard i + 4 <= b.count else { return out }; out += "\(indent)f\(field) fixed32 \(hexString(b[i..<(i + 4)]))\n"; i += 4
        case 2:
            let n = Int(varint() ?? 0)
            guard i + n <= b.count else { return out + indent + "<bad length>\n" }
            let sub = Array(b[i..<(i + n)]); i += n
            if depth < 5, n > 0, looksLikeProtobuf(sub) {
                out += "\(indent)f\(field) {\n" + protobufDump(sub, indent: indent + "  ", depth: depth + 1) + "\(indent)}\n"
            } else if !sub.isEmpty, sub.allSatisfy({ $0 >= 0x20 && $0 < 0x7f }) {
                out += "\(indent)f\(field) \"\(String(decoding: sub, as: UTF8.self))\"\n"
            } else {
                out += "\(indent)f\(field) bytes[\(n)] \(hexString(sub.prefix(48)))\n"
            }
        default: return out + "\(indent)<wire type \(type)>\n"
        }
    }
    return out
}

func looksLikeProtobuf(_ b: [UInt8]) -> Bool {
    var i = 0
    func varint() -> UInt64? {
        var r: UInt64 = 0, s: UInt64 = 0
        while i < b.count { let c = b[i]; i += 1; r |= UInt64(c & 0x7f) << s; s += 7; if c < 0x80 { return r }; if s > 63 { return nil } }
        return nil
    }
    while i < b.count {
        guard let key = varint(), key >> 3 > 0 else { return false }
        switch key & 7 {
        case 0: guard varint() != nil else { return false }
        case 1: i += 8
        case 5: i += 4
        case 2: guard let n = varint() else { return false }; i += Int(n)
        default: return false
        }
    }
    return i == b.count
}

/// Describes an AVConference offer/answer blob: a binary plist whose media blob is zlib-compressed protobuf.
func describeAVCBlob(_ blob: [UInt8]) -> String {
    guard let plist = try? PropertyListSerialization.propertyList(from: Data(blob), format: nil) as? [String: Any] else {
        return "not a plist: \(hexString(blob.prefix(64)))"
    }
    var out = ""
    for (k, v) in plist.sorted(by: { $0.key < $1.key }) {
        if let d = v as? Data {
            out += "  \(k): data[\(d.count)]\n"
            if let inflated = zlibInflate(Array(d)) {
                out += protobufDump(inflated, indent: "    ")
            } else if looksLikeProtobuf(Array(d)) {
                out += protobufDump(Array(d), indent: "    ")
            }
        } else {
            out += "  \(k): \(v)\n"
        }
    }
    return out
}

import zlib
func zlibInflate(_ input: [UInt8]) -> [UInt8]? {
    var stream = z_stream()
    guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
    defer { inflateEnd(&stream) }
    var out = [UInt8](repeating: 0, count: max(1024, input.count * 20))
    var inp = input
    let rc: Int32 = inp.withUnsafeMutableBufferPointer { ip in
        out.withUnsafeMutableBufferPointer { op in
            stream.next_in = ip.baseAddress; stream.avail_in = uInt(ip.count)
            stream.next_out = op.baseAddress; stream.avail_out = uInt(op.count)
            return inflate(&stream, Z_FINISH)
        }
    }
    guard rc == Z_STREAM_END else { return nil }
    return Array(out.prefix(Int(stream.total_out)))
}

/// Protobuf fields of `b` (field number to varint or byte-string values), for comparisons.
struct ProtoValue { var int: UInt64?; var bytes: [UInt8]? }
func protoFields(_ b: [UInt8]) -> [Int: [ProtoValue]] {
    var out: [Int: [ProtoValue]] = [:]
    var i = 0
    func varint() -> UInt64? {
        var r: UInt64 = 0, s: UInt64 = 0
        while i < b.count { let c = b[i]; i += 1; r |= UInt64(c & 0x7f) << s; s += 7; if c < 0x80 { return r }; if s > 63 { return nil } }
        return nil
    }
    while i < b.count {
        guard let key = varint() else { break }
        switch key & 7 {
        case 0: guard let v = varint() else { return out }; out[Int(key >> 3), default: []].append(ProtoValue(int: v))
        case 2:
            guard let n = varint(), Int(n) <= b.count - i else { return out }
            out[Int(key >> 3), default: []].append(ProtoValue(bytes: Array(b[i..<(i + Int(n))]))); i += Int(n)
        case 1: i += 8
        case 5: i += 4
        default: return out
        }
    }
    return out
}
