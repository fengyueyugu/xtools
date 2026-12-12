import AppKit

@main @MainActor struct Fixture {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: CGRect(x: 120, y: 190, width: 466, height: 318),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "XTools 独立验收窗口"
        window.isReleasedWhenClosed = false
        let label = NSTextField(labelWithString: "仅用于检查布局恢复与撤销")
        label.frame = CGRect(x: 32, y: 131, width: 390, height: 50)
        window.contentView?.addSubview(label)
        window.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { NSApp.terminate(nil) }
        withExtendedLifetime(window) { app.run() }
    }
}
