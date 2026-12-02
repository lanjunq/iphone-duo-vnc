import Foundation
import Network
import dnssd
import DuoVNCKit

/// "附近的 Mac" on the add page: browses Bonjour for Macs advertising Screen Sharing (`_rfb._tcp`) while
/// the page is open, and turns a pick into the address to save (`NearbyMacs`).
///
/// Local network privacy (TN3179): the first browse makes iOS ask for local network access. Until the
/// user answers, and after a refusal, the browser sits in `.waiting` with `PolicyDenied`; it keeps
/// running, so allowing access later in Settings brings results without reopening the page. There is no
/// API to read the permission; the waiting error is the only signal.
@MainActor
final class NearbyMacBrowser: ObservableObject {
    enum Status: Equatable {
        case browsing
        /// Local network access is refused or not decided yet.
        case denied
        /// Bonjour is not available; the section stays hidden.
        case failed
    }

    @Published private(set) var macs: [NearbyMac] = []
    @Published private(set) var status: Status = .browsing

    static let serviceType: String = "_rfb._tcp"
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        #if DEBUG || TESTHOOKS
        if DebugLaunch.nearbyDenied {
            status = .denied
            return
        }
        #endif
        let b: NWBrowser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: "local."), using: NWParameters())
        b.stateUpdateHandler = { [weak self] (state: NWBrowser.State) in
            MainActor.assumeIsolated { self?.apply(state) }
        }
        b.browseResultsChangedHandler = { [weak self] (results: Set<NWBrowser.Result>, _: Set<NWBrowser.Result.Change>) in
            let names: [String] = results.compactMap { (r: NWBrowser.Result) -> String? in
                if case .service(let name, _, _, _) = r.endpoint { return name }
                return nil
            }
            MainActor.assumeIsolated { self?.macs = NearbyMacs.list(names) }
        }
        browser = b
        b.start(queue: .main)
    }

    func stop() {
        browser?.cancel()
        browser = nil
        macs = []
        status = .browsing
    }

    private func apply(_ state: NWBrowser.State) {
        switch state {
        case .waiting(let error) where Self.isPolicyDenied(error):
            status = .denied
            macs = []
        case .failed(let error):
            status = Self.isPolicyDenied(error) ? .denied : .failed
            macs = []
        case .ready, .setup, .waiting, .cancelled:
            status = .browsing
        @unknown default:
            break
        }
    }

    private static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }

    /// The address and port to save for a picked Mac: its Bonjour target and port, then the Tailscale
    /// short name if that resolves only to Tailscale addresses. nil when the service cannot be resolved.
    func address(of mac: NearbyMac) async -> (host: String, port: UInt16)? {
        guard let target = await ServiceResolver.resolve(name: mac.name, type: Self.serviceType, domain: "local.") else {
            return nil
        }
        var candidateAddresses: [String] = []
        if let candidate = NearbyMacs.tailscaleCandidate(forTarget: target.host) {
            candidateAddresses = await NameResolver.addresses(of: candidate)
        }
        return (NearbyMacs.preferredHost(target: target.host, candidateAddresses: candidateAddresses), target.port)
    }
}

/// One DNS-SD resolve of a service instance to its SRV target (`Example-Mac.local.`) and port. Network
/// framework browses but does not hand out the target name, so this uses the dns_sd API directly.
private final class ServiceResolver {
    private var ref: DNSServiceRef?
    private var continuation: CheckedContinuation<(host: String, port: UInt16)?, Never>?

    @MainActor
    static func resolve(name: String, type: String, domain: String,
                        timeout: TimeInterval = 3) async -> (host: String, port: UInt16)? {
        let resolver: ServiceResolver = ServiceResolver()
        return await withCheckedContinuation { (c: CheckedContinuation<(host: String, port: UInt16)?, Never>) in
            resolver.continuation = c
            let context: UnsafeMutableRawPointer = Unmanaged.passRetained(resolver).toOpaque()
            let error: DNSServiceErrorType = DNSServiceResolve(&resolver.ref, 0, 0, name, type, domain, { (_, _, _, code, _, target, port, _, _, context) in
                guard let context = context else { return }
                let resolver: ServiceResolver = Unmanaged<ServiceResolver>.fromOpaque(context).takeUnretainedValue()
                if code == kDNSServiceErr_NoError, let target = target {
                    resolver.finish((String(cString: target), UInt16(bigEndian: port)))
                } else {
                    resolver.finish(nil)
                }
            }, context)
            guard error == kDNSServiceErr_NoError, let ref = resolver.ref else {
                resolver.ref = nil
                resolver.finish(nil)
                return
            }
            DNSServiceSetDispatchQueue(ref, .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { resolver.finish(nil) }
        }
    }

    /// Answers once, stops the query and releases the reference the C callback held. Main queue only.
    private func finish(_ result: (host: String, port: UInt16)?) {
        guard let c = continuation else { return }
        continuation = nil
        if let ref = ref { DNSServiceRefDeallocate(ref) }
        ref = nil
        c.resume(returning: result)
        Unmanaged.passUnretained(self).release()
    }
}
