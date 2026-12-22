import AppKit
import SwiftUI

/// Blackhole for Mac: a menu bar item that runs the hub your iPhone connects to.
@main
struct BlackholeMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(hub: appDelegate.hub)
        } label: {
            Image(appDelegate.hub.config.locked ? .menuBarIconLocked : .menuBarIcon)
            // The iPhone app's days left, only when it needs you (a day or less, expired, renewing, or a failed try).
            if let badge = RenewalWords.badge(appDelegate.hub.renewal) {
                Text(badge)
            }
        }
        .menuBarExtraStyle(.window)
        // No ⌘Q: a program could post it with the lock up and the menu open. Quit is in the menu.
        .commands { CommandGroup(replacing: .appTermination) {} }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor let hub = Hub()

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            NSApp.setActivationPolicy(.accessory)
            hub.start()
        }
    }
}
