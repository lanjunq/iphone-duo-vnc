import Foundation
import RFBBase
import RFBMedia

/// The mock's side of macOS Screen Sharing's media session: the announcement after SetEncodings, the
/// answer to MediaStreamOptions, and SRTP audio (an AAC-ELD tone) over UDP, as macOS sends them.
enum MockMedia {
    /// A FramebufferUpdate with one encoding 1010 rectangle carrying `payload` after its u16 length.
    static func mediaUpdate(_ payload: [UInt8]) -> Data {
        var b = ByteBuilder()
        b.u8(0); b.u8(0); b.u16(1)
        b.u16(0); b.u16(0); b.u16(0); b.u16(0); b.i32(AppleMessages.mediaEncoding)
        b.u16(UInt16(payload.count)); b.bytes(payload)
        return b.data
    }

    /// Version 1: media available, base UDP port 5900 (as macOS 27 sent it).
    static let announcement: [UInt8] = [0, 1, 0, 1, 0, 0, 0, 0, 0x17, 0x0c, 0, 0, 0, 1, 0x17, 0x0d, 0, 0, 0, 1] + [UInt8](repeating: 0, count: 16)
    /// Version 3: error type 2 (as macOS 27 sent it for an offer without video).
    static let refusal: [UInt8] = [0, 3, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0]

    /// Version 2: an answer with small stand-in answers (the client only checks they are there).
    static func answer() -> [UInt8] {
        let audio = Array("mock audio answer".utf8), video = Array("mock video answer".utf8)
        var b: [UInt8] = [0, 2, 0, 2, 0, 0, 0, 0]
        b += [UInt8(audio.count >> 8), UInt8(audio.count & 0xff), UInt8(video.count >> 8), UInt8(video.count & 0xff), 0, 0]
        b += [0, 0, 0, 0]
        return b + audio + video
    }

    /// The audio key the server encrypts with (the offer's second audio key, at offset 82), and the
    /// offer sizes. Nil when the message is too short.
    static func parseOffer(_ m: [UInt8]) -> (key: [UInt8], audio: Int, video: Int)? {
        guard m.count >= 128 else { return nil }
        let audio = Int(m[10]) << 8 | Int(m[11]), video = Int(m[12]) << 8 | Int(m[13])
        return (Array(m[82..<128]), audio, video)
    }
}

/// Sends SRTP AAC-ELD packets of a tone to 127.0.0.1 every 10 ms, like macOS's media daemon, until stopped.
final class MockAudioSender: @unchecked Sendable {
    private let fd: Int32
    private let port: UInt16
    private let sender: SRTPSender
    private let units: [[UInt8]]
    private let lock = NSLock()
    private var running = true

    init?(key: [UInt8], port: UInt16, frequency: Double) {
        guard key.count == SRTPKeys.blobLength, let encoder = try? AACELDEncoder() else { return nil }
        var pcm = [Float]()
        for i in 0..<48000 {
            let s = Float(sin(2 * Double.pi * frequency * Double(i) / 48000)) * 0.5
            pcm += [s, s]
        }
        guard let units = try? encoder.encode(pcm), !units.isEmpty else { return nil }
        self.units = units
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        self.port = port
        sender = SRTPSender(keys: SRTPKeys(blob: key))
    }

    func start() {
        Thread.detachNewThread { [self] in
            let ssrc = UInt32.random(in: 1...UInt32.max)
            var seq = UInt16.random(in: 0...UInt16.max)
            var timestamp = UInt32.random(in: 0...UInt32.max)
            var i = 0
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            addr.sin_port = port.bigEndian
            while lock.withLock({ running }) {
                var rtp: [UInt8] = [0x80, 101, UInt8(seq >> 8), UInt8(seq & 0xff)]
                rtp += [UInt8(timestamp >> 24), UInt8(timestamp >> 16 & 0xff), UInt8(timestamp >> 8 & 0xff), UInt8(timestamp & 0xff)]
                rtp += [UInt8(ssrc >> 24), UInt8(ssrc >> 16 & 0xff), UInt8(ssrc >> 8 & 0xff), UInt8(ssrc & 0xff)]
                rtp += units[i % units.count]
                if let packet = try? sender.protectRTP(rtp) {
                    _ = withUnsafePointer(to: &addr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                seq &+= 1; timestamp &+= 480; i += 1
                if seq == 0 { sender.rolloverCounter &+= 1 }
                Thread.sleep(forTimeInterval: 0.01)
            }
            close(fd)
        }
    }

    func stop() { lock.withLock { running = false } }
}
