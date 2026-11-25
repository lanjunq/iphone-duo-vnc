import Foundation
import RFBBase

/// Everything `RFBClient` needs to connect. Value type; safe to pass across tasks.
public struct RFBClientConfiguration: Sendable {
    public var host: String
    public var port: UInt16
    public var credential: RFBCredential
    /// ClientInit shared flag. true = leave other viewers connected. Default true.
    public var shared: Bool
    /// Security handlers in preference order; the first one whose type the server offers and which
    /// `canHandle` the credential is used.
    public var securityHandlers: [any SecurityHandler]
    /// Creates the per-connection decoders; their order is the SetEncodings preference order.
    public var decoderFactory: RectDecoderFactory
    /// Called with the server's public key for key-based schemes (type 33). nil = accept any key.
    public var hostKeyVerifier: (@Sendable (Data) async -> Bool)?
    /// Tight JPEG quality 0...9 (advertised only when a Tight decoder is present). nil = do not advertise.
    public var jpegQuality: Int?
    /// Compression level 0...9 (advertised only when a Tight decoder is present). nil = do not advertise.
    public var compressionLevel: Int?
    /// Advertise the Cursor pseudo-encoding (-239) so the server sends its cursor image. Default true.
    public var requestRemoteCursor: Bool
    /// TCP connect timeout in seconds. Default 10. (Not applied to injected streams.)
    public var connectTimeout: TimeInterval
    /// Called once per `connect()` when the server's version line has arrived, i.e. the server is
    /// reachable and the security handshake (login) starts. Runs on the connecting task. Default nil.
    public var greetingObserver: (@Sendable () -> Void)? = nil

    public init(host: String,
                port: UInt16 = 5900,
                credential: RFBCredential,
                shared: Bool = true,
                securityHandlers: [any SecurityHandler],
                decoderFactory: @escaping RectDecoderFactory,
                hostKeyVerifier: (@Sendable (Data) async -> Bool)? = nil,
                jpegQuality: Int? = 6,
                compressionLevel: Int? = 6,
                requestRemoteCursor: Bool = true,
                connectTimeout: TimeInterval = 10) {
        self.host = host
        self.port = port
        self.credential = credential
        self.shared = shared
        self.securityHandlers = securityHandlers
        self.decoderFactory = decoderFactory
        self.hostKeyVerifier = hostKeyVerifier
        self.jpegQuality = jpegQuality
        self.compressionLevel = compressionLevel
        self.requestRemoteCursor = requestRemoteCursor
        self.connectTimeout = connectTimeout
    }
}

/// Things that happen on a connected session, delivered on `RFBClient.events`.
/// `.closed` is always the last event, delivered exactly once.
public enum RFBEvent: Sendable, Equatable {
    /// One event per FramebufferUpdate message, after all its rectangles were decoded into the
    /// framebuffer. Contains the real (non-pseudo) rectangles; may be empty (e.g. cursor-only update).
    case framebufferUpdated([RFBRect])
    /// DesktopSize pseudo-encoding: the framebuffer was reallocated (contents black until redrawn).
    case desktopResized(width: Int, height: Int)
    /// Cursor pseudo-encoding: new remote cursor image (width 0 / height 0 = invisible cursor).
    case cursorChanged(RFBCursor)
    case bell
    /// ServerCutText (Latin-1 decoded).
    case clipboard(String)
    /// The session ended. nil = closed by us (`disconnect()` or task cancellation).
    case closed(RFBError?)
}

/// How one FramebufferUpdate arrived, for the stats overlay (see `RFBClient.setUpdateObserver`).
/// Times are `PerfClock` seconds.
public struct RFBUpdateTiming: Sendable, Equatable {
    /// When the update's first byte (its message type) had been read.
    public var firstByteAt: TimeInterval
    /// When every rect of the update was decoded into the framebuffer.
    public var decodedAt: TimeInterval
    /// Time between `firstByteAt` and `decodedAt` spent waiting for the transport to deliver the rest
    /// of the message; the remainder is decoding.
    public var transferTime: TimeInterval
    /// Bytes read from the transport from the end of the previous message until `decodedAt`: the
    /// message, give or take what the read buffer took in ahead. Summed over updates, every byte the
    /// server sent after the handshake is counted once (other message types are rare and small).
    public var bytes: Int
    /// Pixels in real (non-pseudo) rects; 0 for a cursor-only update.
    public var pixels: Int
    /// The encoding that covered the most pixels; nil when there were none.
    public var encoding: Int32?
    /// This update's place among the connection's FramebufferUpdates, from 1: the n-th
    /// `.framebufferUpdated` event of the client is the update with sequence n.
    public var sequence: Int
    /// Whether the request the client sends after this update asks for the whole picture (no pixels
    /// since connecting or since a size change) rather than only the changes.
    public var followedByFullRequest: Bool

    public init(firstByteAt: TimeInterval, decodedAt: TimeInterval,
                transferTime: TimeInterval, bytes: Int, pixels: Int, encoding: Int32?, sequence: Int = 0,
                followedByFullRequest: Bool = false) {
        self.sequence = sequence
        self.followedByFullRequest = followedByFullRequest
        self.firstByteAt = firstByteAt
        self.decodedAt = decodedAt
        self.transferTime = transferTime
        self.bytes = bytes
        self.pixels = pixels
        self.encoding = encoding
    }

    /// From the first byte to decoded, minus the transport waits.
    public var decodeTime: TimeInterval { max(0, decodedAt - firstByteAt - transferTime) }
}

/// Counters for diagnostics (`rfbprobe`, HUD).
public struct RFBStatistics: Sendable, Equatable {
    /// Bytes read from the transport, including the handshake.
    public var bytesReceived: Int = 0
    /// Bytes written to the transport, including the handshake.
    public var bytesSent: Int = 0
    /// FramebufferUpdate messages fully processed.
    public var updates: Int = 0
    /// Rectangles processed (real and pseudo).
    public var rects: Int = 0
    /// Rectangles per encoding number (pseudo-encodings included, with their negative numbers).
    public var rectsByEncoding: [Int32: Int] = [:]
    /// When `connect()` was called.
    public var connectStartedAt: Date?
    /// When ServerInit was received.
    public var serverInitAt: Date?
    /// When the first FramebufferUpdate (the answer to the initial full request) was fully decoded.
    public var firstUpdateAt: Date?

    public init() {}
}
