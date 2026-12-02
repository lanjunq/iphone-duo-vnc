import Foundation
import RFBCore

/// The answer of the phone's owner check (Face ID, or the device passcode when Face ID is not
/// available) that guards typing a saved password.
public enum OwnerCheck: Equatable, Sendable {
    case confirmed
    /// Failed or cancelled: nothing is typed.
    case refused
    /// The phone cannot check its owner (for example no passcode is set): the saved password is not
    /// typed and the manual entry opens instead.
    case unavailable
}

/// Checks that the phone's owner is holding it. The app's implementation wraps LocalAuthentication;
/// tests pass a stub.
@MainActor
public protocol OwnerAuthenticator: AnyObject {
    /// `reason` says what the check unlocks; it is shown in the system prompt.
    func checkOwner(reason: String) async -> OwnerCheck
}

/// What the 密码 key did (`SessionController.typeSavedPassword`).
public enum SavedPasswordResult: Equatable, Sendable {
    /// Confirmed: the password and Return are queued for the Mac.
    case typed
    /// No Mac account password for this session (VNC password login, demo mode), or the phone cannot
    /// check its owner: the caller opens the manual entry.
    case manualEntry
    /// Not connected or input locked, before or after the check: nothing was sent.
    case notSent
    /// The owner check failed or was cancelled, or another one is already under way: nothing was sent.
    case notConfirmed
}

public enum SavedPassword {
    /// The text of the owner check's prompt.
    public static func reason(macName: String) -> String {
        String(localized: "Type the login password on “\(macName)”", bundle: .module)
    }

    /// The Mac login password a session holds: the password of a Mac account credential. A VNC
    /// password is not the Mac's login password, so it is never typed.
    public static func loginPassword(of endpoint: SessionEndpoint) -> String? {
        let credential: RFBCredential
        switch endpoint {
        case .remote(_, let c): credential = c
        case .inProcess(_, let c): credential = c
        }
        guard case .macAccount(_, let password) = credential, !password.isEmpty else { return nil }
        return password
    }
}
