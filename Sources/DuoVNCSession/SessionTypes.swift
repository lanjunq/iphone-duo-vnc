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
        f.message = message + "。已多次重连失败，请稍后点“重试”"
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
        switch error {
        case .connectionClosed:
            return SessionFailure(kind: .transient, message: "连接已断开", error: error)
        case .connectionFailed:
            // The system's reason ("connection refused", ...) stays in `error`; the screen gets the advice.
            return SessionFailure(kind: .transient, message: "无法连接到 Mac。请确认 Mac 已开机、屏幕共享已打开、手机已连上 Tailscale", error: error)
        case .timeout:
            return SessionFailure(kind: .transient, message: "连接超时。请确认 Mac 在线、手机已连上 Tailscale", error: error)
        case .protocolViolation(let s):
            return SessionFailure(kind: .permanent, message: "服务器返回了无法识别的数据（\(s)）", error: error)
        case .unsupportedProtocolVersion(let s):
            return SessionFailure(kind: .permanent, message: "不支持的 VNC 协议版本：\(s)", error: error)
        case .noUsableSecurityType(let offered):
            let list = offered.map { String($0) }.joined(separator: ", ")
            return SessionFailure(kind: .permanent,
                                  message: "服务器不接受这种登录方式（服务器提供：\(list)）。Mac 账号需要类型 33 或 30，VNC 密码需要类型 2",
                                  error: error)
        case .authenticationFailed(let reason):
            var m = "登录失败：用户名或密码不对，或这个账号没有屏幕共享权限"
            if let reason, !reason.isEmpty { m += "（服务器：\(reason)）" }
            return SessionFailure(kind: .authentication, message: m, error: error)
        case .hostKeyRejected:
            switch hostKeyEvent {
            case .declined?:
                return SessionFailure(kind: .hostKey, message: "你没有信任这台 Mac 的主机指纹，已取消连接", error: error)
            case .mismatch(let presented)?:
                return SessionFailure(kind: .hostKey,
                                      message: "这台 Mac 的主机指纹和记住的不一致，已阻止连接。可能是重装了系统、添加时链接里的指纹不对，也可能有人冒充。新指纹：\(HostKeyTrust.formatted(presented))。确认没问题后，在主机设置里清除已记住的指纹再连接",
                                      error: error)
            case nil:
                return SessionFailure(kind: .hostKey, message: "主机指纹验证失败，已阻止连接", error: error)
            }
        case .unsupportedEncoding(let e):
            return SessionFailure(kind: .permanent, message: "服务器使用了不支持的编码（\(e)）", error: error)
        case .decodeFailed(let s):
            return SessionFailure(kind: .transient, message: "画面解码失败（\(s)）", error: error)
        case .cryptoFailed(let s):
            return SessionFailure(kind: .permanent, message: "加密握手失败（\(s)）", error: error)
        }
    }
}
