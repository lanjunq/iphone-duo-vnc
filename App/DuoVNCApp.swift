import SwiftUI

/// App entry: the saved-host list; a session opens full screen on top of it.
@main
struct DuoVNCApp: App {
    @StateObject private var model: AppModel = AppModel()

    var body: some Scene {
        WindowGroup {
            HostListView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
    }
}

#if DEBUG || TESTHOOKS
import UIKit

/// Development aid for `scripts/screenshot-matrix.sh`: `-DuoVNCOrientation portrait|landscape` asks the
/// scene for that interface orientation, because `simctl` / `devicectl` cannot rotate the simulator.
/// Debug and Profile (TESTHOOKS) builds only.
@MainActor
enum DebugOrientation {
    static func apply(to scene: UIWindowScene?) {
        let mask: UIInterfaceOrientationMask
        switch UserDefaults.standard.string(forKey: "DuoVNCOrientation") {
        case "portrait": mask = .portrait
        case "landscape": mask = .landscapeRight
        default: return
        }
        let target: UIWindowScene? = scene ?? UIApplication.shared.connectedScenes.compactMap { (s: UIScene) -> UIWindowScene? in s as? UIWindowScene }.first
        target?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { (error: Error) in
            print("DuoVNCOrientation: \(error)")
        }
    }
}
#endif
