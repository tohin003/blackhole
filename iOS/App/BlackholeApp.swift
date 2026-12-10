import SwiftUI

@main
struct BlackholeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = HubStore()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "screenGestureTest") {
                ScreenGestureHarness()
            } else if UserDefaults.standard.bool(forKey: "screenLayoutTest") {
                ScreenLayoutHarness()
            } else {
                root
            }
            #else
            root
            #endif
        }
    }

    private var root: some View {
        RootView()
            .environment(store)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Upright, except while the Screen tab is laid on its side (`OrientationLock`).
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.shared.supported
    }
}
