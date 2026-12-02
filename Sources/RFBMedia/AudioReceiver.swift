import Foundation

/// Receives the server's media over UDP: SRTP audio on the audio port, decoded to PCM, and receiver
/// reports back to the server once a second. The video port is bound only so the server's video (if it
/// ever sends any) is counted and dropped instead of bouncing as ICMP errors.
///
/// macOS Screen Sharing sends from `<Mac>:5900` (audio) and `<Mac>:5901` (video) to the same ports on
/// the client's address; the ports are not negotiated. Packets are accepted from any address because
/// only the server holds the session's SRTP key; the reports go to wherever authentic audio came from.
public final class AudioReceiver: @unchecked Sendable {
    public struct Stats: Equatable, Sendable {
        public var audioPackets = 0
        public var audioBytes = 0
        public var rtcpPackets = 0
        /// RTP packets dropped: forged, replayed or malformed.
        public var rejectedPackets = 0
        public var videoBytes = 0
        public var decodeErrors = 0
        public var reportsSent = 0
        /// Packets declared lost (silence played instead), put back in order, or arriving too late.
        public var lost = 0
        public var reordered = 0
        public var late = 0
        /// RFC 3550 interarrival jitter, seconds.
        public var jitter: TimeInterval = 0
        public var firstAudioAt: Date?
        public init() {}
    }

    public let audioPort: UInt16
    public let videoPort: UInt16
    private let rx: SRTPReceiver
    private let tx: SRTPSender
    private let decoder: AACELDDecoder
    private let onPCM: @Sendable ([Float]) -> Void
    private let queue = DispatchQueue(label: "RFBMedia.AudioReceiver")
    private var sockets: [Int32] = []
    private var sources: [DispatchSourceRead] = []
    private var reportTimer: DispatchSourceTimer?
    private let lock = NSLock()
    private var _stats = Stats()
    private var peer: sockaddr_storage?
    private var peerLength: socklen_t = 0
    private var serverSSRC: UInt32?
    private var highestSequence: UInt32 = 0
    private let localSSRC = UInt32.random(in: 1...UInt32.max)
    private var order = PacketOrder()
    private var jitter = JitterEstimate()
    /// 10 ms of stereo silence, played for a lost packet.
    private static let silence = [Float](repeating: 0, count: 960)

    /// - Parameters:
    ///   - toViewerKey: the audio key blob the server encrypts with (the second audio key of the offer).
    ///   - toServerKey: the audio key blob for what the client sends (the first one).
    ///   - onPCM: interleaved stereo Float32 at 48 kHz, 480 frames per packet, on the receiver's queue.
    public init(toViewerKey: [UInt8], toServerKey: [UInt8], audioPort: UInt16 = 5900, videoPort: UInt16 = 5901,
                onPCM: @escaping @Sendable ([Float]) -> Void) throws {
        self.audioPort = audioPort
        self.videoPort = videoPort
        rx = SRTPReceiver(keys: SRTPKeys(blob: toViewerKey))
        tx = SRTPSender(keys: SRTPKeys(blob: toServerKey))
        decoder = try AACELDDecoder()
        self.onPCM = onPCM
    }

    deinit { stop() }

    public var stats: Stats { lock.withLock { _stats } }

    /// Binds both ports (IPv4 and IPv6 wildcard, one dual-stack socket each) and starts receiving.
    public func start() throws {
        let audio = try Self.bindUDP(port: audioPort)
        let video: Int32
        do { video = try Self.bindUDP(port: videoPort) } catch { close(audio); throw error }
        sockets = [audio, video]
        sources = [makeSource(audio, isAudio: true), makeSource(video, isAudio: false)]
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.play(self.order.expire(at: ProcessInfo.processInfo.systemUptime))
            self.sendReport()
        }
        timer.resume()
        reportTimer = timer
    }

    /// Stops receiving and closes the sockets. Idempotent.
    public func stop() {
        reportTimer?.cancel(); reportTimer = nil
        for s in sources { s.cancel() }
        sources = []
        sockets = []
    }

    static func bindUDP(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET6, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var off: Int32 = 0, on: Int32 = 1
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, 4)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        var size: Int32 = 1 << 20
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, 4)
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = port.bigEndian
        addr.sin6_addr = in6addr_any
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        guard rc == 0 else {
            let e = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EADDRINUSE)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    private func makeSource(_ fd: Int32, isAudio: Bool) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drain(fd, isAudio: isAudio) }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func drain(_ fd: Int32, isAudio: Bool) {
        var buf = [UInt8](repeating: 0, count: 2048)
        while true {
            var from = sockaddr_storage()
            var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &fromLen) }
            }
            if n <= 0 { return }
            let packet = Array(buf.prefix(n))
            if isAudio {
                handleAudioPort(packet, from: from, fromLength: fromLen)
            } else {
                lock.withLock { _stats.videoBytes += n }
            }
        }
    }

    private func handleAudioPort(_ packet: [UInt8], from: sockaddr_storage, fromLength: socklen_t) {
        if RTPHeader.isRTCP(packet) {
            // The server's reports are not used; counted only.
            lock.withLock { _stats.rtcpPackets += 1 }
            return
        }
        guard let (header, payload) = try? rx.unprotectRTP(packet) else {
            lock.withLock { _stats.rejectedPackets += 1 }
            return
        }
        lock.withLock {
            _stats.audioPackets += 1
            _stats.audioBytes += packet.count
            if _stats.firstAudioAt == nil { _stats.firstAudioAt = Date() }
        }
        peer = from
        peerLength = fromLength
        serverSSRC = header.ssrc
        highestSequence = UInt32(header.sequence)
        let now = ProcessInfo.processInfo.systemUptime
        jitter.add(arrival: now, timestamp: header.timestamp)
        play(order.push(sequence: header.sequence, payload: payload, at: now))
        let (lost, reordered, late, j) = (order.lost, order.reordered, order.late, jitter.jitter)
        lock.withLock {
            _stats.lost = lost; _stats.reordered = reordered; _stats.late = late; _stats.jitter = j
        }
    }

    /// Decodes and hands on packets in order; silence for lost ones (the decoder carries on after a gap).
    private func play(_ items: [PacketOrder.Item]) {
        for item in items {
            switch item {
            case .missing:
                onPCM(Self.silence)
            case .audio(let payload):
                do {
                    let pcm = try decoder.decode(payload)
                    if !pcm.isEmpty { onPCM(pcm) }
                } catch {
                    lock.withLock { _stats.decodeErrors += 1 }
                }
            }
        }
    }

    /// RTCP receiver report with one report block for the server's audio stream.
    private func sendReport() {
        guard var peer, let ssrc = serverSSRC, let fd = sockets.first else { return }
        var rr: [UInt8] = [0x81, 201, 0, 7]
        rr += be32(localSSRC) + be32(ssrc)
        rr += [0, 0, 0, 0]                       // fraction lost, cumulative lost
        rr += be32(highestSequence)              // extended highest sequence (cycles not tracked)
        rr += [0, 0, 0, 0] + [0, 0, 0, 0] + [0, 0, 0, 0]  // jitter, LSR, DLSR
        let packet = tx.protectRTCP(rr)
        let sent = withUnsafePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, packet, packet.count, 0, $0, peerLength) }
        }
        if sent > 0 { lock.withLock { _stats.reportsSent += 1 } }
    }
}
