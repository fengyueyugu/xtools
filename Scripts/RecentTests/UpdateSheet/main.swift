import AppKit

// Offscreen fixture: only the update progress sheet is safe to dismiss.
final class Fixture: NSObject, NSApplicationDelegate {
    let window = NSWindow(contentRect: NSRect(x: -8000, y: -8000, width: 480, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 170),
                        styleMask: [.titled], backing: .buffered, defer: false)
    let log = URL(fileURLWithPath: CommandLine.arguments[1])
    func record(_ text: String) { try! text.write(to: log, atomically: true, encoding: .utf8) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.alphaValue = 0
        sheet.alphaValue = 0
        let title = NSTextField(labelWithString: "版本与更新")
        let state = NSTextField(labelWithString: CommandLine.arguments[2])
        let close = NSButton(title: "关闭", target: self, action: #selector(dismissUpdate))
        let stack = NSStackView(views: [title, state, close])
        stack.orientation = .vertical
        stack.frame = sheet.contentView!.bounds
        sheet.contentView?.addSubview(stack)
        window.orderFront(nil)
        window.beginSheet(sheet)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.record("ready") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
            if let current = self.window.attachedSheet { self.window.endSheet(current) }
            NSApp.terminate(nil)
        }
    }

    @objc private func dismissUpdate() {
        record("dismissed")
        window.endSheet(sheet)
    }
}
let app = NSApplication.shared
let fixture = Fixture()
app.delegate = fixture
app.run()
