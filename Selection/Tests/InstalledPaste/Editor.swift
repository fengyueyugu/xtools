import AppKit

// A separate, disposable AppKit target. Only a classification is returned, never clipboard text.
@main
final class Fixture: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let fixture = Fixture()
        app.delegate = fixture
        withExtendedLifetime(fixture) { app.run() }
    }
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let token = CommandLine.arguments[2]
    var window: NSWindow!
    let editor = NSTextView()
    var sequence = ""
    var timer: Timer?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu()
        main.addItem(NSMenuItem()) // macOS reserves item zero for the application menu.
        let edit = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "编辑")
        menu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        main.addItem(edit); edit.submenu = menu
        NSApp.mainMenu = main
        let area = NSScreen.main!.visibleFrame
        window = NSWindow(contentRect: NSRect(x: area.midX - 270, y: area.midY - 120, width: 540, height: 180),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "XTools 验收 · 粘贴目标"; window.isReleasedWhenClosed = false
        editor.isRichText = false; editor.isEditable = true; window.contentView = editor
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in self?.check() }
        try? String(getpid()).write(to:root.appendingPathComponent("sink.pid"),atomically:true,encoding:.utf8)
    }
    func check() {
        guard let command = try? String(contentsOf: root.appendingPathComponent("sink.in"), encoding: .utf8),
              command != sequence else { return }
        sequence = command
        let f = command.split(separator:" ").map(String.init)
        guard f.count==3, ["body","input","custom","retained"].contains(f[2]) else { return }
        let result: String
        if f[1]=="show" {
            window.makeKeyAndOrderFront(nil); NSApp.activate(); window.makeFirstResponder(editor); editor.string = ""
            result="ok"
        } else {
            result = editor.string==token+"-"+f[2] ? "selected" : editor.string==token+"-old" ? "old" : editor.string.isEmpty ? "empty":"other"
        }
        try? result.write(to:root.appendingPathComponent("sink."+f[0]),atomically:true,encoding:.utf8)
    }
}
