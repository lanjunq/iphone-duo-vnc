import Foundation
import os
import RFBCore
import RFBMockServer
import DuoVNCKit

/// What a session connects to.
public enum SessionEndpoint: Sendable {
    /// A real server over TCP.
    case remote(host: SavedHost, credential: RFBCredential)
    /// An in-process `MockRFBServer` over a `PipeByteStream` pair (no network). Demo mode and tests.
    case inProcess(MockServerConfiguration, credential: RFBCredential)

    /// The app's offline demo: 3840x2160 `DemoDesktopScene`, no authentication.
    public static var demo: SessionEndpoint { .inProcess(.demo(), credential: .none) }

    public var isDemo: Bool {
        if case .inProcess = self { return true }
        return false
    }
}

/// Why the last host-key check refused the key (to explain `RFBError.hostKeyRejected`).
public enum HostKeyEvent: Equatable, Sendable {
    /// The user declined the fingerprint shown on first use.
    case declined
    /// A different key is pinned for this host (trusted on first use, or brought by the link it was added from).
    case mismatch(presented: String)
}

/// A failure the UI shows. `kind` decides whether to reconnect automatically.
public struct SessionFailure: Equatable, Sendable {
    public var kind: ReconnectPolicy.Failure
    /// User-facing text (Simplified Chinese). Never contains credentials.
    public var message: String
    public var error: RFBError?

    public init(kind: ReconnectPolicy.Failure, message: String, error: RFBError?) {
        self.kind = kind
        self.message = message
        self.error = error
    }

    /// This failure once the automatic reconnects have run out: a transient one says so and points
    /// to 重试; others are unchanged.
    public func afterReconnectsGaveUp() -> SessionFailure {
        guard kind == .transient else { return self }
        var f = self
        let base: String = message.trimmingCharacters(in: CharacterSet(charactersIn: ".\u{3002}"))
        f.message = String(localized: "\(base). Several reconnects failed. Tap “Retry” later.", bundle: .module)
        return f
    }
}

/// Where a connection attempt (`SessionState.connecting`) has got to.
public enum ConnectStep: Equatable, Sendable {
    /// Opening the connection; the server has not greeted yet.
    case reaching
    /// The server greeted; security handshake and login are under way (including the host-key prompt).
    case loggingIn
}

/// Unified-log channel for the picture's life cycle (status changes, repeated requests, failed draws),
/// kept in every build so a black screen on a device can be traced afterwards (`log show`, sysdiagnose).
public enum SessionLog {
    public static let picture: Logger = Logger(subsystem: "com.lanjunq.duovnc", category: "Picture")
}

/// What the current connection has delivered of the remote picture.
public enum PictureStatus: Equatable, Sendable {
    /// No pixels yet (cursor shapes and size changes do not count).
    case awaiting
    /// Still no pixels `SessionController.pictureDeadline` after connecting; a whole picture was
    /// requested again.
    case overdue
    /// Pixels arrived and the picture is not entirely black.
    case shown
    /// Pixels arrived but every sampled pixel is black (a sleeping display, or a server that has not
    /// sent the real picture yet).
    case blank
}

public enum SessionState: Equatable, Sendable {
    case idle
    /// `attempt` 0 = first connection; n > 0 = the n-th automatic reconnect.
    case connecting(attempt: Int)
    case connected(ServerInfo)
    /// A transient failure; the next attempt starts after `delay` seconds.
    case waitingToReconnect(attempt: Int, delay: TimeInterval, reason: String)
    /// Disconnected on purpose while the app is in the background; resumes on `resume()`.
    case suspended
    /// Gave up (authentication, host key, permanent error, or too many attempts).
    case failed(SessionFailure)
    /// Closed by the user.
    case closed

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// Maps client errors to user-facing text and a reconnect decision.
public enum SessionErrorDescription {
    public static func describe(_ error: RFBError, hostKeyEvent: HostKeyEvent? = nil) -> SessionFailure {
        // Only fixed advice reaches the screen; the underlying reason (the system's, the server's or the
        // decoder's, usually in English) stays in `error` for the logs.
        switch error {
        case .connectionClosed:
            return SessionFailure(kind: .transient, message: String(localized: "Connection lost", bundle: .module), error: error)
        case .connectionFailed:
            return SessionFailure(kind: .transient, message: String(localized: "Can't connect to the Mac. Check that the Mac is on, Screen Sharing is turned on, and this iPhone is connected to Tailscale.", bundle: .module), error: error)
        case .timeout:
            return SessionFailure(kind: .transient, message: String(localized: "The connection timed out. Check that the Mac is online and this iPhone is connected to Tailscale.", bundle: .module), error: error)
        case .protocolViolation:
            return SessionFailure(kind: .permanent, message: String(localized: "The Mac sent data Unfold doesn't understand", bundle: .module), error: error)
        case .unsupportedProtocolVersion(let s):
            return SessionFailure(kind: .permanent, message: String(localized: "Unsupported VNC protocol version: \(s)", bundle: .module), error: error)
        case .noUsableSecurityType(let offered):
            let list = offered.map { String($0) }.joined(separator: ", ")
            return SessionFailure(kind: .permanent,
                                  message: String(localized: "The server doesn't accept this sign-in method (it offers \(list)). A Mac account needs type 33 or 30; a VNC password needs type 2.", bundle: .module),
                                  error: error)
        case .authenticationFailed:
            return SessionFailure(kind: .authentication, message: String(localized: "Login failed: wrong user name or password, or this account isn't allowed to use Screen Sharing", bundle: .module), error: error)
        case .hostKeyRejected:
            switch hostKeyEvent {
            case .declined?:
                return SessionFailure(kind: .hostKey, message: String(localized: "You didn't trust this Mac's key fingerprint, so the connection was canceled", bundle: .module), error: error)
            case .mismatch(let presented)?:
                return SessionFailure(kind: .hostKey,
                                      message: String(localized: "This Mac's key fingerprint doesn't match the one remembered, so the connection was blocked. The Mac may have been reinstalled, the link it was added from may have had a wrong fingerprint, or someone may be impersonating it. New fingerprint: \(HostKeyTrust.formatted(presented)). If you're sure it's fine, clear the remembered fingerprint in “Edit Mac” and connect again.", bundle: .module),
                                      error: error)
            case nil:
                return SessionFailure(kind: .hostKey, message: String(localized: "Couldn't verify the Mac's key fingerprint, so the connection was blocked", bundle: .module), error: error)
            }
        case .unsupportedEncoding:
            return SessionFailure(kind: .permanent, message: String(localized: "The Mac used a picture encoding Unfold doesn't support", bundle: .module), error: error)
        case .decodeFailed:
            return SessionFailure(kind: .transient, message: String(localized: "Couldn't decode the picture", bundle: .module), error: error)
        case .cryptoFailed:
            return SessionFailure(kind: .permanent, message: String(localized: "The encrypted login failed", bundle: .module), error: error)
        }
    }
}
