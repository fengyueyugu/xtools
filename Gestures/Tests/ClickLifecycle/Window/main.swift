import AppKit
import SwiftUI

if CommandLine.arguments.contains("--front-pid") {
    print(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
    exit(0)
}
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
    let offscreen = CommandLine.arguments.contains("--offscreen-release")
    app.setActivationPolicy(offscreen ? .prohibited : .regular)
    let window = NSWindow(contentRect: NSRect(x: 110,y: 120,width: 320,height: 160), styleMask:[.titled],backing:.buffered,defer:false)
    window.title = "XTools · 按钮点击测试"
    window.contentView = NSHostingView(rootView: Fixture())
    window.isReleasedWhenClosed = false
    @MainActor func settle(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    func closeFixture() {
        let ours = app.isActive
        window.orderOut(nil)
        if ours, let text = ProcessInfo.processInfo.environment["XTOOLS_TEST_PREVIOUS_PID"],
           let pid = Int32(text), pid > 0, pid != getpid() {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
        }
    }
    func require(_ condition: Bool, _ message: String) {
        if !condition {
            print("FAIL: " + message)
            closeFixture()
            exit(1)
        }
    }
    Task { @MainActor in
        if offscreen {
            window.setFrameOrigin(NSPoint(x: -9500, y: -9500))
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            app.activate()
            let deadline = Date().addingTimeInterval(4)
            while !window.isKeyWindow || !app.isActive {
                if Date() >= deadline { print("FAIL: foreground test window unavailable"); exit(2) }
                await settle(0.05)
            }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let full = offscreen || CommandLine.arguments.contains("--release") || CommandLine.arguments.contains("--smoke-three")
        let entries = full ? ["查询", "手势编辑", "截图设置"] : ["共享控件"]
        let rounds = (offscreen || CommandLine.arguments.contains("--release")) ? 10 : 1
        let suite = "local.xtools.tests.release." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let rules = GestureBindingStore(defaults: prefs)
        let screenshots = ScreenshotTool(prefs: prefs)
        let ctrlCmd: NSEvent.ModifierFlags = [.control, .command]
        let usual = [ShortcutChord(keyCode: 1, modifiers: ctrlCmd), ShortcutChord(keyCode: 0, modifiers: ctrlCmd)]

        for entry in entries {
            var keys = usual
            switch entry {
            case "查询":
                window.contentView = NSHostingView(rootView: ShortcutInspectorView())
            case "手势编辑":
                let rule = rules.rule(for: .fourDoubleTap, bundle: "local.fixture")!
                window.contentView = NSHostingView(rootView: GestureBindingEditor(initial: BindingDraft(rule: rule), store: rules))
            case "截图设置":
                let modifier: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
                // Screenshot settings commits its global key. Only use two previously unused
                // high function keys in this fixture bundle; the user's actual binding is untouched.
                keys = [UInt16(80), 79, 64, 106, 113, 107].map { ShortcutChord(keyCode: $0, modifiers: modifier) }
                    .filter { CarbonSlot.inspect($0) == .available }
                require(keys.count >= 2, "no two unused fixture keys for screenshot registration")
                keys = Array(keys.prefix(2))
                window.contentView = NSHostingView(rootView: ScreenshotSettingsView(tool: screenshots))
            default: break
            }
            if full { window.setContentSize(NSSize(width: 620, height: 540)) }
            await settle(0.18)
            window.contentView?.layoutSubtreeIfNeeded()
            guard let root = window.contentView, let button = find(root) else { print("FAIL: missing recorder in " + entry); exit(1) }
            @MainActor func click() {
                require(app.isActive && window.isKeyWindow, "foreground changed during fixture; abort without taking it back")
                let point = button.convert(NSPoint(x:button.bounds.midX,y:button.bounds.midY),to:nil)
                for (i, kind) in [NSEvent.EventType.leftMouseDown,.leftMouseUp].enumerated() {
                    let event = NSEvent.mouseEvent(with:kind,location:point,modifierFlags:[],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                        context:nil,eventNumber:i+1,clickCount:1,pressure:kind == .leftMouseDown ? 1 : 0)!
                    app.postEvent(event, atStart:false)
                }
            }
            @MainActor func sendKey(_ key: ShortcutChord) async {
                let char = key.keyCode == 0 ? "a" : (key.keyCode == 1 ? "s" : "\u{f714}")
                for kind in [NSEvent.EventType.keyDown,.keyUp] {
                    let event = NSEvent.keyEvent(with:kind,location:.zero,modifierFlags:key.modifiers,
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                        characters:char,charactersIgnoringModifiers:char,isARepeat:false,keyCode:key.keyCode)!
                    app.sendEvent(event)
                }
                await settle(0.07)
            }
            @MainActor func offscreenInput(_ key: ShortcutChord, wait: Double) async {
                // Drive the production key decoder and this real view's binding callbacks.
                // No recording tap is created, no application focus or desktop keyboard event is used.
                let capture = ShortcutCaptureSession()
                let previous = button.value
                button.onRecordingChange?(true)
                await settle(wait)
                require(find(root) === button, entry + " recreated the input during a session")
                require(button.value == (entry == "查询" ? nil : previous), entry + " did not preserve waiting state")
                let pair = key.makeKeyEvents()!
                let down = capture.routeQuartz(.keyDown, event: pair.down, ownerPID: getpid()) { true }
                let up = capture.routeQuartz(.keyUp, event: pair.up, ownerPID: getpid()) { true }
                require(down == .consume, entry + " decoder lost key down")
                if case .recorded(let chord) = up { button.onRecord?(chord) }
                else { require(up == .cancelled && key.keyCode == 53, entry + " decoder rejected key up") }
                button.onRecordingChange?(false)
                await settle(0.07)
            }
            for _ in 0..<rounds {
                for key in keys {
                    if offscreen { await offscreenInput(key, wait: 1.2) }
                    else {
                        click(); await settle(1.2)
                        require(button.title.contains("录入中"), entry + " lost recording state or received outside keyboard input")
                        await sendKey(key)
                    }
                    require(button.value == key, entry + " did not commit " + key.displayName)
                }
            }
            if full {
                let escape = ShortcutChord(keyCode: 53, modifiers: [])
                if offscreen { await offscreenInput(escape, wait: 0.1) }
                else { click(); await settle(0.1); await sendKey(escape) }
                require(button.value == (entry == "查询" ? nil : keys.last), entry + " cancellation corrupted the binding")
            }
            if entry == "截图设置" { screenshots.setHotKey(nil) }
            let mode = offscreen ? "offscreen SwiftUI binding + Quartz decoder" : "native mouse and AppKit dispatch"
            print("PASS: " + entry + " / " + mode + " / " + String(rounds) + " rounds, 1.2s waits and consecutive chords.")
        }
        print("PASS SUITE: completed all selected recorder entry points")
        closeFixture()
        exit(0)
    }
    app.run()
}
