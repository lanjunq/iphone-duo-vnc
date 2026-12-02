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
    /// When SetPixelFormat and SetEncodings go out. Default `.appleScreenSharing`.
    public var earlySetup: EarlySetup = .appleScreenSharing
    /// The pixel format requested in SetPixelFormat, for the whole connection (it goes out with the
    /// setup, see `earlySetup`; there is no switch mid-session). `rgb565` leaves Tight out of
    /// SetEncodings. Default `.bgrx8888`.
    public var pixelFormat: WirePixelFormat = .bgrx8888
    /// Diagnostics only: wait this many seconds after ServerInit before sending SetPixelFormat,
    /// SetEncodings and the first update request. Default 0.
    public var setupDelay: TimeInterval = 0
    /// Ask macOS Screen Sharing for its encrypted session, which its media (sound) needs. Takes effect
    /// only with Apple's `RFB 003.889` and a type 33 login; then ClientInit carries the Apple flag,
    /// the request for encryption goes out with it, and every later message travels in the record
    /// layer. Default false: the wire is exactly as without this option.
    public var appleEncryptedSession: Bool = false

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

/// Whether SetPixelFormat and SetEncodings are written in the same write as ClientInit, before
/// ServerInit arrives, or after ServerInit.
///
/// macOS Screen Sharing decides once per connection, when its per-user agent has the screen buffer
/// ready (a few to a few tens of milliseconds after ServerInit on a freshly started server), whether
/// to start screen capture; it starts it only if the viewer's SetEncodings has already been read.
/// A later SetEncodings does not revisit that, so the connection gets a black screen for good.
/// Sending them with ClientInit means they are already waiting when the server reads its socket.
public enum EarlySetup: Sendable, Equatable {
    /// After ServerInit (classic order).
    case never
    /// With ClientInit when the server greets with Apple's `RFB 003.889`; after ServerInit otherwise.
    case appleScreenSharing
    /// With ClientInit on every server.
    case always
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
    /// Clipboard text from the server: ServerCutText (Latin-1 decoded), or on macOS Screen Sharing the
    /// answer to `RFBClient.requestMacClipboard()`.
    case clipboard(String)
    /// Something was copied on the Mac (macOS Screen Sharing, after `setMacClipboardWatching(true)`).
    case macClipboardChanged
    /// A media message from macOS Screen Sharing (the payload of an encoding 1010 rectangle; see
    /// `RFBMedia.MediaMessage`). Only in the encrypted session.
    case appleMedia([UInt8])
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
    /// Apple clipboard messages whose text was delivered, and those dropped (too large, or no text).
    public var macClipboardReceived: Int = 0
    public var macClipboardDropped: Int = 0

    public init() {}
}
