import Foundation
import RFBBase

/// Security the mock server requires.
public enum MockSecurity: Sendable, Equatable {
    /// Security type 1 (None).
    case none
    /// Security type 2 (classic VNC authentication) with a real DES challenge/response check.
    /// Only the first 8 UTF-8 bytes of the password are significant (as in every VNC server).
    case vncPassword(String)
    /// Security type 30 (Apple Remote Desktop: Diffie-Hellman, then the Mac account's user name and
    /// password AES encrypted), checked against these values; see `MockARDAuth`.
    case macAccount(username: String, password: String)
    /// Security type 33 (macOS's Mac account login: RSA, then the user name and password AES encrypted),
    /// checked against these values; see `MockAppleRSAAuth`. With the Apple version line its AES key
    /// lets a client start the encrypted session.
    case macAccountRSA(username: String, password: String)

    /// The RFB security type number.
    public var securityType: UInt8 {
        switch self {
        case .none: return 1
        case .vncPassword: return 2
        case .macAccount: return 30
        case .macAccountRSA: return 33
        }
    }
}

/// Configuration of a `MockRFBServer`.
public struct MockServerConfiguration: Sendable {
    /// Initial framebuffer width in pixels.
    public var width: Int
    /// Initial framebuffer height in pixels.
    public var height: Int
    /// Desktop name sent in ServerInit.
    public var desktopName: String
    /// The 12-byte protocol version line the server sends, e.g. `"RFB 003.008\n"` (default) or
    /// `"RFB 003.889\n"` (what macOS sends) or `"RFB 003.003\n"`. Invalid values fall back to 003.008.
    public var versionLine: String
    /// The security the server actually implements.
    public var security: MockSecurity
    /// Security types to advertise in RFB 3.7+ (default: just `security.securityType`). Lets tests mimic
    /// macOS (`[30, 33, 36, 2, 35]`); selecting a type other than `security.securityType` fails the
    /// handshake with a SecurityResult failure.
    public var advertisedSecurityTypes: [UInt8]?
    /// Real encodings the server is willing to use. For each update it uses the first encoding in the
    /// client's SetEncodings list that is also in this set (Raw if none). CopyRect (1) is only used by the
    /// `copyRect(fromX:fromY:to:)` hook. Supported values: raw, copyRect, hextile, zlib, tight, zrle.
    public var supportedEncodings: Set<Int32>
    /// When true and the client advertised LastRect (-224), updates are sent with a rectangle count of
    /// 0xFFFF and terminated by a LastRect pseudo-rectangle.
    public var useLastRect: Bool
    /// Creates the scene for each connection, given the initial width and height.
    public var sceneFactory: @Sendable (_ width: Int, _ height: Int) -> any MockScene
    /// Maximum number of entries kept in `receivedEvents` / `sentUpdates` (oldest dropped). 0 = record nothing.
    public var eventLogLimit: Int
    /// Called with every received event as it arrives, independent of `eventLogLimit` (e.g. to stream
    /// events to a file). Runs on the connection's reader task; keep it short.
    public var eventObserver: (@Sendable (MockEvent) -> Void)?
    /// Test-only pauses that stretch the connection stages so a client's loading states can be seen.
    public var stalls: MockStalls = MockStalls()
    /// Answers the first FramebufferUpdateRequest with only the cursor shape, as if that answered it;
    /// pixels follow only for areas that change later. Mimics a server that leaves a client which then
    /// asks incrementally with a black screen and a live cursor.
    public var cursorBeforePicture: Bool = false
    /// When set, a connection that starts while no other is open and at least this many seconds after
    /// the last one ended (the server's first connection always) gets an all-black desktop that never
    /// changes, whatever it is asked, unless the client wrote more bytes (its SetPixelFormat and
    /// SetEncodings) together with ClientInit; a connection opened sooner gets the real scene. Mimics
    /// macOS Screen Sharing, which exits about 15 s after its last viewer and, freshly started, starts
    /// screen capture for a connection only if that viewer's SetEncodings was already read when its
    /// screen buffer became ready; otherwise the connection stays black and the next one, on the
    /// still-running server, gets the real picture (see `docs/macos-screen-sharing-notes.md`).
    public var blackAfterIdle: TimeInterval?
    /// macOS Screen Sharing's sound (needs the Apple version line and a type 33 login, so the client can
    /// start the encrypted session): nil = the server never announces media.
    public var sound: MockSound?

    public init(width: Int = 1280, height: Int = 800, desktopName: String = "Duo VNC Mock",
                versionLine: String = "RFB 003.008\n", security: MockSecurity = .none,
                advertisedSecurityTypes: [UInt8]? = nil,
                supportedEncodings: Set<Int32> = MockServerConfiguration.allEncodings,
                useLastRect: Bool = false,
                eventLogLimit: Int = 10_000,
                eventObserver: (@Sendable (MockEvent) -> Void)? = nil,
                sceneFactory: @escaping @Sendable (_ width: Int, _ height: Int) -> any MockScene = { _, _ in TestPatternScene() }) {
        self.width = width
        self.height = height
        self.desktopName = desktopName
        self.versionLine = versionLine
        self.security = security
        self.advertisedSecurityTypes = advertisedSecurityTypes
        self.supportedEncodings = supportedEncodings
        self.useLastRect = useLastRect
        self.eventLogLimit = eventLogLimit
        self.eventObserver = eventObserver
        self.sceneFactory = sceneFactory
    }

    /// Every real encoding the mock can produce.
    public static let allEncodings: Set<Int32> = [RFBEncoding.raw, RFBEncoding.copyRect, RFBEncoding.hextile,
                                                  RFBEncoding.zlib, RFBEncoding.tight, RFBEncoding.zrle]

    /// A configuration for the app's offline demo mode: 3840x2160 `DemoDesktopScene`, no auth,
    /// macOS-like version line, nothing recorded.
    public static func demo(width: Int = 3840, height: Int = 2160) -> MockServerConfiguration {
        MockServerConfiguration(width: width, height: height, desktopName: "Demo Mac",
                                versionLine: "RFB 003.889\n", security: .none, eventLogLimit: 0,
                                sceneFactory: { w, h in DemoDesktopScene(width: w, height: h) })
    }
}

/// How the mock answers a media offer (see `MockSession.mediaOffer`).
public struct MockSound: Sendable, Equatable {
    /// UDP port on 127.0.0.1 the mock sends the audio to (macOS sends to the client's port 5900; tests
    /// pick a free port and give the client's receiver the same one).
    public var audioPort: UInt16
    /// Tone the mock plays, in Hz (stereo, half amplitude).
    public var frequency: Double
    /// Answer offers with a media error (type 2, as macOS does for an offer without video).
    public var refuses: Bool
    /// Answer, then send nothing.
    public var silentAfterAnswer: Bool
    /// After an offer, send nothing at all on that connection (no answer, no pictures), like macOS while
    /// launchd holds its media daemon back.
    public var stallsAfterOffer: Bool

    public init(audioPort: UInt16, frequency: Double = 440, refuses: Bool = false, silentAfterAnswer: Bool = false,
                stallsAfterOffer: Bool = false) {
        self.audioPort = audioPort
        self.frequency = frequency
        self.refuses = refuses
        self.silentAfterAnswer = silentAfterAnswer
        self.stallsAfterOffer = stallsAfterOffer
    }
}

/// Pauses a `MockRFBServer` inserts into every connection (all zero by default).
public struct MockStalls: Sendable, Equatable {
    /// Before the server sends its version line (the client sees a connected socket and no greeting).
    public var beforeVersion: TimeInterval
    /// Before the server sends its SecurityResult (the client is logging in).
    public var beforeSecurityResult: TimeInterval
    /// After ServerInit, before the first FramebufferUpdate goes out (the client waits for a picture).
    public var beforeFirstUpdate: TimeInterval

    public init(beforeVersion: TimeInterval = 0, beforeSecurityResult: TimeInterval = 0,
                beforeFirstUpdate: TimeInterval = 0) {
        self.beforeVersion = beforeVersion
        self.beforeSecurityResult = beforeSecurityResult
        self.beforeFirstUpdate = beforeFirstUpdate
    }
}

/// Something the server received from a client (for test assertions). Passwords are never recorded.
public enum MockEvent: Sendable, Equatable {
    /// The client's version line without the trailing newline, e.g. "RFB 003.008".
    case clientVersion(String)
    case securitySelected(UInt8)
    case authentication(succeeded: Bool)
    case clientInit(shared: Bool)
    case setPixelFormat(PixelFormat)
    case setEncodings([Int32])
    case updateRequest(incremental: Bool, rect: RFBRect)
    case pointer(x: Int, y: Int, buttons: RFBButtonMask)
    case key(keysym: UInt32, down: Bool)
    /// ClientCutText, decoded as UTF-8 when valid, else ISO 8859-1 (the RFC encoding).
    case cutText(String)
    /// macOS Screen Sharing mode: the client asked for the Mac's clipboard (Apple message 11).
    case macClipboardRequest
    /// macOS Screen Sharing mode: the client put text on the Mac's clipboard (Apple message 31).
    case macClipboard(String)
    /// macOS Screen Sharing mode: the client turned pasteboard watching on or off (Apple message 21).
    case macClipboardWatch(Bool)
    /// The raw ClientInit byte (recorded only when it carries more than the shared flag).
    case clientInitFlags(UInt8)
    /// macOS Screen Sharing mode: both directions switched to the encrypted session's record layer.
    case encryptedSession
    /// macOS Screen Sharing mode: a media offer (MediaStreamOptions) with these offer sizes.
    case mediaOffer(audioBytes: Int, videoBytes: Int)
    /// The connection ended; the reason is nil for a clean EOF.
    case disconnected(String?)
}

/// One rectangle of a sent FramebufferUpdate.
public struct MockSentRect: Sendable, Equatable {
    public var rect: RFBRect
    public var encoding: Int32
    /// Payload bytes after the 12-byte rectangle header.
    public var payloadBytes: Int
}

/// One FramebufferUpdate message the server sent.
public struct MockSentUpdate: Sendable, Equatable {
    public var rects: [MockSentRect]
}

/// One encoded rectangle: header fields plus payload (everything after the 12-byte header).
public struct MockEncodedRect: Sendable, Equatable {
    public var rect: RFBRect
    public var encoding: Int32
    public var payload: Data

    public init(rect: RFBRect, encoding: Int32, payload: Data) {
        self.rect = rect
        self.encoding = encoding
        self.payload = payload
    }

    /// The 12-byte rectangle header followed by the payload, as on the wire.
    public var wireBytes: Data {
        var b = ByteBuilder(capacity: 12 + payload.count)
        b.u16(UInt16(clamping: rect.x)); b.u16(UInt16(clamping: rect.y))
        b.u16(UInt16(clamping: rect.width)); b.u16(UInt16(clamping: rect.height))
        b.i32(encoding)
        b.bytes(payload)
        return b.data
    }
}
