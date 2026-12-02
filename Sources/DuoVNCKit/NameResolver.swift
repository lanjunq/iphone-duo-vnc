import Foundation

/// Looks a host name up with the system resolver (getaddrinfo: DNS, Tailscale MagicDNS, mDNS for
/// `.local`). Only used to label or choose an address, never to decide whether a Mac is online.
public enum NameResolver {
    /// The numeric addresses `name` resolves to, or empty on failure or after `timeout` seconds.
    public static func addresses(of name: String, timeout: TimeInterval = 3) async -> [String] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[String], Never>) in
            let once: ResumeOnce = ResumeOnce(continuation)
            DispatchQueue.global(qos: .userInitiated).async { once.resume(lookup(name)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume([]) }
        }
    }

    /// Blocking getaddrinfo; addresses in the resolver's order, without duplicates.
    static func lookup(_ name: String) -> [String] {
        var hints: addrinfo = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var out: [String] = []
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let ai = node {
            var buffer: [CChar] = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let text: String = String(cString: buffer)
                if !out.contains(text) { out.append(text) }
            }
            node = ai.pointee.ai_next
        }
        return out
    }

    /// Resumes a continuation once: the lookup and the timeout race.
    private final class ResumeOnce: @unchecked Sendable {
        private let lock: NSLock = NSLock()
        private var continuation: CheckedContinuation<[String], Never>?

        init(_ continuation: CheckedContinuation<[String], Never>) {
            self.continuation = continuation
        }

        func resume(_ value: [String]) {
            lock.lock()
            let c: CheckedContinuation<[String], Never>? = continuation
            continuation = nil
            lock.unlock()
            c?.resume(returning: value)
        }
    }
}
