import SwiftUI

@main
struct BlackholeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var fleet = Fleet(demo: DemoHub.isOn)

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "screenGestureTest") {
                ScreenGestureHarness()
            } else if UserDefaults.standard.bool(forKey: "screenLayoutTest") {
                ScreenLayoutHarness()
            } else if UserDefaults.standard.bool(forKey: "logicChecks") {
                LogicChecksView()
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
            .environment(fleet)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Upright, except while a Mac's screen is laid on its side (`OrientationLock`).
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.shared.supported
    }
}
