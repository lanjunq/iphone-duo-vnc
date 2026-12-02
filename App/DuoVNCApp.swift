import SwiftUI
import UIKit

/// App entry: the saved-host list; a session opens full screen on top of it.
@main
struct DuoVNCApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model: AppModel = AppModel()

    init() {
        AppSettings.register()
    }

    var body: some Scene {
        WindowGroup {
            HostListView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
    }
}

/// Tells whether the process was started to open a link or a file. SwiftUI delivers that URL through
/// `onOpenURL` with no defined order relative to the home screen's first `onAppear`, so the launch-time
/// automatic connection asks here instead, before anything is shown.
final class AppDelegate: NSObject, UIApplicationDelegate, ObservableObject {
    private(set) var launchedToOpenURL: Bool = false

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if !options.urlContexts.isEmpty { launchedToOpenURL = true }
        return UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    }
}

#if DEBUG || TESTHOOKS
/// Development aid for `scripts/screenshot-matrix.sh`: `-DuoVNCOrientation portrait|landscape` asks the
/// scene for that interface orientation, because `simctl` / `devicectl` cannot rotate the simulator.
/// Debug and Profile (TESTHOOKS) builds only.
@MainActor
enum DebugOrientation {
    static func apply(to scene: UIWindowScene?) {
        let mask: UIInterfaceOrientationMask
        switch DebugLaunch.orientation {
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
