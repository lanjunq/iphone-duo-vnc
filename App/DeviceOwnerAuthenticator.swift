import LocalAuthentication
import DuoVNCSession

/// The owner check before a saved password is typed: Face ID, or the device passcode when Face ID is
/// not available or fails (`.deviceOwnerAuthentication`). A new context per check, so an earlier
/// success is never reused.
final class DeviceOwnerAuthenticator: OwnerAuthenticator {
    func checkOwner(reason: String) async -> OwnerCheck {
        let context: LAContext = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return .unavailable }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) ? .confirmed : .refused
        } catch {
            return .refused
        }
    }
}
