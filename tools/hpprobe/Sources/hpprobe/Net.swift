import Foundation
import HPCore
import RFBCore

func now() -> Double { Date().timeIntervalSince1970 }
let t0 = now()
var logLines: [String] = []
let logLock = NSLock()
func log(_ s: String) {
    let line = String(format: "[%8.3f] ", now() - t0) + s
    logLock.lock(); logLines.append(line)
    if let p = logPath {
        if logHandle == nil { FileManager.default.createFile(atPath: p, contents: nil); logHandle = FileHandle(forWritingAtPath: p) }
        logHandle?.write((line + "\n").data(using: .utf8)!)
    }
    logLock.unlock()
    print(line)
    fflush(stdout)
}
func fail(_ s: String) -> Never { log("FATAL: " + s); flushLog(); exit(1) }
var logPath: String?
var logHandle: FileHandle?
func flushLog() { logLock.lock(); try? logHandle?.synchronize(); logLock.unlock() }

struct ConnectionClosed: Error {}

/// Blocking TCP connection with an optional record layer on each direction.
final class Conn {
    let fd: Int32
    var raw: [UInt8] = []
    var rawOff = 0
    // Decrypted body bytes of the current and earlier records; `recordEnd` marks where the current record ends.
    var plain: [UInt8] = []
    var plainOff = 0
    var rx: AppleRecordCipher?
    var tx: AppleRecordCipher?
    let sendLock = NSLock()
    var bytesIn = 0, recordsIn = 0
    var localPort: UInt16 = 0

    init(host: String, port: UInt16, source: String? = nil) {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else { fail("resolve \(host)") }
        fd = socket(ai.pointee.ai_family, SOCK_STREAM, 0)
        if let source {
            var sa = sockaddr_in()
            sa.sin_family = sa_family_t(AF_INET); sa.sin_addr.s_addr = inet_addr(source)
            let ok = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if ok != 0 { fail("bind source \(source): \(String(cString: strerror(errno)))") }
        }
        guard connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 else { fail("connect: \(String(cString: strerror(errno)))") }
        freeaddrinfo(res)
        var one: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, 4)
        var sa = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &len) } }
        localPort = UInt16(bigEndian: sa.sin_port)
    }

    func close() { Darwin.close(fd) }

    private func fill() throws {
        if rawOff > 0 && rawOff == raw.count { raw.removeAll(keepingCapacity: true); rawOff = 0 }
        var buf = [UInt8](repeating: 0, count: 256 * 1024)
        let n = Darwin.read(fd, &buf, buf.count)
        if n <= 0 { throw ConnectionClosed() }
        bytesIn += n
        raw += buf.prefix(n)
    }

    private func rawExact(_ n: Int) throws -> [UInt8] {
        while raw.count - rawOff < n { try fill() }
        defer { rawOff += n }
        return Array(raw[rawOff..<(rawOff + n)])
    }

    /// Reads the next record and appends its body.
    private func nextRecord() throws {
        let lb = try rawExact(2)
        let len = Int(lb[0]) << 8 | Int(lb[1])
        let ct = try rawExact(len)
        let body = try rx!.open(ct)
        recordsIn += 1
        if plainOff > 0 && plainOff == plain.count { plain.removeAll(keepingCapacity: true); plainOff = 0 }
        plain += body
    }

    func read(_ n: Int) throws -> [UInt8] {
        guard rx != nil else { return try rawExact(n) }
        while plain.count - plainOff < n { try nextRecord() }
        defer { plainOff += n }
        return Array(plain[plainOff..<(plainOff + n)])
    }

    /// Drops what is left of the current record (records carry one message each).
    func discardRestOfRecord() -> [UInt8] {
        let rest = Array(plain[plainOff...])
        plainOff = plain.count
        return rest
    }

    func peekBuffered() throws -> [UInt8] { Array(raw[rawOff...]) }

    func u8() throws -> UInt8 { try read(1)[0] }
    func u16() throws -> Int { let b = try read(2); return Int(b[0]) << 8 | Int(b[1]) }
    func u32() throws -> UInt32 { try read(4).reduce(0) { $0 << 8 | UInt32($1) } }
    func i32() throws -> Int32 { Int32(bitPattern: try u32()) }

    /// Sends one message (one record when the record layer is on).
    func send(_ msg: [UInt8]) {
        sendLock.lock(); defer { sendLock.unlock() }
        let wire = (try? tx.map { try $0.seal(msg) }) ?? msg
        var off = 0
        while off < wire.count {
            let n = wire[off...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
            if n <= 0 { log("write failed: \(String(cString: strerror(errno)))"); return }
            off += n
        }
    }

    /// Sends several cleartext messages in one write (used before the record layer starts).
    func sendRaw(_ bytes: [UInt8]) {
        sendLock.lock(); defer { sendLock.unlock() }
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
    }
}

/// A UDP socket bound to 127.0.0.1:port (or any address), with a receive loop on a thread.
final class UDPPort {
    let fd: Int32
    let port: UInt16
    var peer: sockaddr_in?
    init?(port: UInt16, address: String = "127.0.0.1") {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        self.fd = fd
        self.port = port
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, 4)
        var sa = sockaddr_in()
        sa.sin_family = sa_family_t(AF_INET)
        sa.sin_port = port.bigEndian
        sa.sin_addr.s_addr = inet_addr(address)
        let ok = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if ok != 0 { Darwin.close(fd); return nil }
        var rcv: Int32 = 4 << 20
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcv, 4)
    }

    func start(_ handler: @escaping ([UInt8], sockaddr_in) -> Void) {
        Thread.detachNewThread { [self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                var from = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
                }
                if n <= 0 { return }
                peer = from
                handler(Array(buf.prefix(n)), from)
            }
        }
    }

    func send(_ bytes: [UInt8], to addr: sockaddr_in) {
        var a = addr
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }
}

func describe(_ a: sockaddr_in) -> String {
    var addr = a.sin_addr
    var buf = [CChar](repeating: 0, count: 32)
    inet_ntop(AF_INET, &addr, &buf, 32)
    return "\(String(cString: buf)):\(UInt16(bigEndian: a.sin_port))"
}

func randomBytes(_ n: Int) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: n)
    _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
    return b
}
