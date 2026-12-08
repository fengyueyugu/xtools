import AppKit
import SwiftUI

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--activate" {
    let url = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
    let deadline = Date().addingTimeInterval(4)
    while Date() < deadline {
        if let target = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleURL?.standardizedFileURL == url && $0.processIdentifier != getpid()
        }), target.isFinishedLaunching {
            _ = target.activate(options: [.activateAllWindows])
            if target.isActive { break }
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
    }
    exit(0)
}

private struct Fixture: View {
    @State var chord: ShortcutChord?
    var body: some View {
        ShortcutRecorder(chord: $chord).padding(24).frame(width: 320, height: 160)
    }
}

@MainActor private func find(_ view: NSView) -> ChordRecorderButton? {
    if let b = view as? ChordRecorderButton { return b }
    return view.subviews.lazy.compactMap(find).first
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let window = NSWindow(contentRect: NSRect(x: 110,y: 120,width: 320,height: 160), styleMask:[.titled],backing:.buffered,defer:false)
    let host = NSHostingView(rootView: Fixture())
    window.title = "XTools · 按钮点击测试"
    window.contentView = host
    window.isReleasedWhenClosed = false
    @MainActor func settle(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        host.layoutSubtreeIfNeeded()
    }
    func require(_ condition: Bool, _ message: String) {
        if !condition {
            print("FAIL: " + message)
            window.orderOut(nil)
            exit(1)
        }
    }
    Task { @MainActor in
        window.makeKeyAndOrderFront(nil)
        app.activate()
        let deadline = Date().addingTimeInterval(4)
        while !window.isKeyWindow || !app.isActive {
            if Date() >= deadline { print("FAIL: foreground test window unavailable"); exit(2) }
            await settle(0.05)
        }
        host.layoutSubtreeIfNeeded()
        guard let button = find(host) else { print("FAIL: missing recorder"); exit(1) }
        @MainActor func click() {
            let point = button.convert(NSPoint(x:button.bounds.midX,y:button.bounds.midY),to:nil)
            for (i, kind) in [NSEvent.EventType.leftMouseDown,.leftMouseUp].enumerated() {
                let event = NSEvent.mouseEvent(with:kind,location:point,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:i+1,clickCount:1,pressure:kind == .leftMouseDown ? 1 : 0)!
                app.postEvent(event, atStart:false)
            }
        }
        @MainActor func sendKey(_ code: UInt16, _ name: String) async {
            for kind in [NSEvent.EventType.keyDown,.keyUp] {
                let event = NSEvent.keyEvent(with:kind,location:.zero,modifierFlags:[.control,.command],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                    characters:name,charactersIgnoringModifiers:name,isARepeat:false,keyCode:code)!
                app.sendEvent(event)
            }
            await settle(0.07)
        }
        // Exercise hit-testing, NSButton tracking and responder dispatch in the real window.
        // All mouse and key events above are sent to this process only.
        click(); await settle(1.2)
        require(button.title.contains("录入中"), "first click did not stay armed: " + button.title)
        await sendKey(1, "s")
        require(button.value == ShortcutChord(keyCode:1,modifiers:[.control,.command]), "S not committed")
        click(); await settle(1.2)
        require(button.title.contains("录入中"), "second click did not stay armed: " + button.title)
        await sendKey(0, "a")
        require(button.value == ShortcutChord(keyCode:0,modifiers:[.control,.command]), "A not committed")
        print("PASS: two native mouse clicks stayed armed for 1.2 s each; S then A committed on release")
        window.orderOut(nil)
        exit(0)
    }
    app.run()
}
