import AppKit

// Run in a logged-in desktop session with room for a status item. A plain
// AppKit control establishes that this host exposes local status windows.
@MainActor final class StatusItemSmoke: NSObject, NSApplicationDelegate {
    private var failure: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            let suite = "test.xtools.status." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            let preferences = MenuBarPreferences(defaults: defaults)
            preferences.setOverflowTab(false)
            let controller = XToolsStatusItem(preferences)
            let control = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            control.button?.title = "T"
            try? await Task.sleep(for: .milliseconds(800))
            if control.button?.window == nil {
                failure = "This desktop does not expose a local status window for the reference item."
            }
            NSStatusBar.system.removeStatusItem(control)

            for attempt in 1...2 where failure == nil {
                controller.start()
                try? await Task.sleep(for: .milliseconds(900))
                if preferences.presence != .registered {
                    failure = "Start \(attempt) did not attach a usable status button (\(preferences.presence))."
                } else {
                    controller.refresh(afterHostChange: true)
                    try? await Task.sleep(for: .milliseconds(900))
                    if preferences.presence != .registered {
                        failure = "Lost the native status button after display refresh."
                    }
                }
                controller.stop()
            }
            defaults.removePersistentDomain(forName: suite)
            if let failure {
                print("FAIL:", failure)
                exit(1)
            }
            print("PASS: native status button attaches, refreshes and reattaches on this desktop")
            NSApp.terminate(nil)
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = StatusItemSmoke()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
