import SwiftUI
import UIKit
import DuoVNCKit
import DuoVNCSession

/// SwiftUI wrapper around the UIKit session screen.
struct SessionScreen: UIViewControllerRepresentable {
    let launch: SessionLaunch
    /// The session reached the connected state for the first time.
    let onConnected: () -> Void
    let onClose: () -> Void
    @EnvironmentObject var model: AppModel

    func makeUIViewController(context: Context) -> SessionViewController {
        let controller: SessionViewController = SessionViewController(endpoint: launch.endpoint, title: launch.title,
                                                                      settings: SessionSettings.current())
        let appModel: AppModel = model
        let close: () -> Void = onClose
        controller.onClose = {
            close()
        }
        controller.onConnected = onConnected
        controller.onPinHost = { [weak appModel] (host: SavedHost) in
            appModel?.pin(host)
        }
        if let hostID = launch.hostID, model.previewsEnabled {
            controller.onPreview = { [weak appModel] (preview: DesktopPreview) in
                appModel?.savePreview(preview, for: hostID)
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: SessionViewController, context: Context) {
    }

    static func dismantleUIViewController(_ uiViewController: SessionViewController, coordinator: ()) {
        uiViewController.shutdown()
    }
}
