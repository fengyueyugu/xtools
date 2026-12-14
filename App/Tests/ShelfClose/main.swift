import AppKit

@MainActor final class ShelfCloseSmoke: NSObject, NSApplicationDelegate {
    private func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw NSError(domain: "ShelfClose", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private func window(_ name: String) -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.title == name }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await run()
                NSApp.terminate(nil)
            } catch {
                print("FAIL:", error.localizedDescription)
                exit(1)
            }
        }
    }

    private func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let file = root.appendingPathComponent("fixture.txt")
        try Data("fixture".utf8).write(to: file)
        let directory = root.appendingPathComponent("shelf")
        let store = ShelfStore(persistentDirectory: directory)
        let shelf = ShelfPanel(store: store)
        defer { shelf.shutdown() }
        let tabName = "暂存架侧边按钮"
        let screen = NSScreen.screens.first!
        shelf.show(on: screen)
        try await Task.sleep(for: .milliseconds(140))
        let panel = window("暂存架")!
        let original = panel.frame
        try store.addFinderFiles([file])
        let red = panel.standardWindowButton(.closeButton)!
        let center = red.convert(NSPoint(x: red.bounds.midX, y: red.bounds.midY), to: nil)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        panel.sendEvent(click)
        try await Task.sleep(for: .milliseconds(450))
        try check(!panel.isVisible && window(tabName) != nil && shelf.isOpen, "nonempty red close must leave the right edge tab")
        let tab = window(tabName)!
        try check(abs(tab.frame.maxX - screen.visibleFrame.maxX) <= 1, "tab must stay on the same display's usable right edge")
        shelf.setCaptureHidden(true)
        try check(!tab.isVisible, "capture hides the tab")
        shelf.setCaptureHidden(false)
        try check(tab.isVisible, "capture completion restores the tab")
        shelf.show()
        try await Task.sleep(for: .milliseconds(400))
        try check(panel.isVisible && !tab.isVisible && panel.frame == original, "reopen restores the same panel and frame")
        try check(store.validatedItems().count == 1, "collapse must not change the contents")
        print("PASS: red close, tab location, capture visibility, reopen and preserved contents")

        let commandW = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "w",
            charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)!
        try check(panel.performKeyEquivalent(with: commandW), "shelf must handle Command-W without a Dock menu")
        try await Task.sleep(for: .milliseconds(400))
        try check(!panel.isVisible && tab.isVisible, "Command-W on a nonempty shelf must collapse it")
        shelf.show()
        try await Task.sleep(for: .milliseconds(400))
        store.clear()
        try check(panel.isVisible && !tab.isVisible, "clear alone should keep the panel open")
        panel.performClose(nil)
        try check(!shelf.isOpen && !tab.isVisible, "empty shelf closes without any tab")
        shelf.show(on: screen)
        let reopened = window("暂存架")!
        try store.addFinderFiles([file])
        reopened.performClose(nil)
        shelf.shutdown()
        try await Task.sleep(for: .milliseconds(400))
        try check(!shelf.isOpen && window(tabName) == nil, "quit must not bring the tab back")
        try check(ShelfStore(persistentDirectory: directory).validatedItems().count == 1, "quit retains saved contents")
        print("PASS: Command-W, clear, empty close, shutdown during animation and restart")
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = ShelfCloseSmoke()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
