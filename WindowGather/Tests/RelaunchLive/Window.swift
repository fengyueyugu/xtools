import AppKit

@main @MainActor struct Fixture {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: CGRect(x: 120, y: 190, width: 466, height: 318),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "XTools 重新打开应用测试"
        // The first window arrives well after the application launch notification.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { window.orderBack(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { app.terminate(nil) }
        withExtendedLifetime(window) { app.run() }
    }
}
