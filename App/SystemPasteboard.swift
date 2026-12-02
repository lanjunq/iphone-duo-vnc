import UIKit
import UniformTypeIdentifiers
import DuoVNCSession

/// The phone's system pasteboard for text copied on the Mac. Local only: Universal Clipboard must not
/// carry it on to the Mac (or other devices), which would report it back as a new copy.
@MainActor
final class SystemPasteboard: PhonePasteboard {
    func setText(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
    }
}
