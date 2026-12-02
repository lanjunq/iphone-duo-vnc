import Foundation
import RFBCore

/// Mac → phone clipboard (macOS Screen Sharing only): once input flows on a connection, the session
/// asks the Mac to report copies; each report fetches the Mac's clipboard and its text goes to
/// `phonePasteboard`. The text is not logged or recorded. View-only mode does not stop it: reading
/// the Mac's clipboard changes nothing on the Mac.
extension SessionController {
    func startMacClipboardWatching() {
        macClipboardSync = MacClipboardSync()
        guard copiesMacClipboardToPhone, phonePasteboard != nil, let client,
              serverInfo?.isAppleScreenSharing == true else { return }
        client.setMacClipboardWatching(true)
    }

    func macClipboardChanged(on source: RFBClient) {
        guard copiesMacClipboardToPhone, source === client,
              macClipboardSync.macCopied(at: ProcessInfo.processInfo.systemUptime) else { return }
        source.requestMacClipboard()
    }

    func macClipboardArrived(_ text: String, on source: RFBClient) {
        guard copiesMacClipboardToPhone, source === client, serverInfo?.isAppleScreenSharing == true else { return }
        if macClipboardSync.answered(at: ProcessInfo.processInfo.systemUptime) { source.requestMacClipboard() }
        guard !text.isEmpty else { return }
        phonePasteboard?.setText(text)
    }
}
