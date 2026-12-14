
extension SelectionCopyController {
    fileprivate static func testIntent() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let screen = NSScreen.screens.first!
        let origin = CGPoint(x: screen.frame.midX - 230, y: screen.frame.midY - 120)
        let initial = CGRect(origin: origin, size: CGSize(width: 460, height: 240))
        let window = NSWindow(contentRect: initial, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        let a = CGPoint(x: initial.minX + 80, y: initial.midY)
        let b = CGPoint(x: a.x + 90, y: a.y)
        let top = screen.frame.maxY
        let source = AXUIElementCreateApplication(getpid())
        var box = CGRect(x: a.x, y: top - a.y - 10, width: b.x-a.x, height: 20)
        var reads = 0
        var runtime = SelectionRuntime()
        runtime.frontPID = { getpid() }
        runtime.frontBundle = { "dev.kiro.desktop" }
        runtime.authorized = { true }
        runtime.read = { _, _, _, _ in
            reads += 1
            return SelectionSnapshot(pid: getpid(), element: source, focus: source, text: "fixture",
                range: CFRange(location: 0, length: 7), marker: nil, bounds: box)
        }
        let controller = SelectionCopyController(runtime: runtime)
        controller.pid = getpid()
        controller.enabled = true
        defer { controller.setEnabled(false); window.close() }
        func wait(_ seconds: Double = 0.22) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func pointer(_ type: CGEventType, _ point: CGPoint, clicks: Int64 = 1) {
            let event = CGEvent(mouseEventSource: nil, mouseType: type,
                mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .left)!
            event.setIntegerValueField(.mouseEventClickState, value: clicks)
            event.flags = []
            controller.received(NSEvent(cgEvent: event)!)
        }
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) {
            controller.received(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(code))!)
        }
        func changed() { controller.received(source, kAXSelectedTextChangedNotification) }
        var failures = 0
        func expect(_ value: Bool, _ message: String) {
            if !value { failures += 1; print("FAIL:", message) }
        }
        func visible() -> Bool { controller.panel?.isVisible == true }
        wait(0.12)
        key(kVK_ANSI_A)
        changed(); changed(); wait()
        expect(!visible() && reads == 0, "typing must not read or present an unrelated selection")
        key(kVK_Space); changed(); wait()
        expect(!visible(), "input-method confirmation must stay quiet")
        controller.invalidate()
        key(kVK_RightArrow, .shift); changed(); wait()
        expect(visible(), "Shift + Arrow selects text")
        key(kVK_ANSI_W)
        expect(!visible(), "typing dismisses an existing toolbar immediately")
        controller.invalidate()
        key(kVK_ANSI_A, .command); changed(); wait()
        expect(visible(), "Command + A selects text")
        controller.invalidate()
        key(kVK_LeftArrow, .shift); changed(); key(kVK_Delete); wait()
        expect(!visible(), "typing cancels delayed selection work")
        controller.invalidate()
        pointer(.leftMouseDown, a); pointer(.leftMouseUp, b); wait()
        expect(visible(), "stationary window with a real selection")
        controller.invalidate()
        pointer(.leftMouseDown, a)
        window.setFrameOrigin(CGPoint(x: initial.minX+90, y: initial.minY))
        pointer(.leftMouseUp, b); wait()
        expect(!visible(), "window drag with stale AX selection")
        wait(0.24); changed(); wait()
        expect(!visible(), "late AX notification after dragging a window")
        controller.invalidate()
        window.setFrame(initial, display: true)
        wait(0.12)
        pointer(.leftMouseDown, a)
        window.setFrameOrigin(CGPoint(x: initial.minX+90, y: initial.minY))
        wait(0.08)
        pointer(.leftMouseDragged, b)
        window.setFrame(initial, display: true)
        wait(0.08)
        let readsBeforeShaking = reads
        pointer(.leftMouseUp, CGPoint(x: a.x+6, y: a.y)); wait()
        expect(!visible() && reads == readsBeforeShaking, "window shaken back to its original frame is not a selection")
        controller.invalidate()
        pointer(.leftMouseDown, a)
        window.setContentSize(CGSize(width: initial.width+60, height: initial.height))
        pointer(.leftMouseUp, b); wait()
        expect(!visible(), "window resize with stale AX selection")
        controller.invalidate()
        window.setFrame(initial, display: true)
        box.origin.y -= 95
        pointer(.leftMouseDown, a); pointer(.leftMouseUp, b); wait()
        expect(!visible(), "a distant stale AX selection must not follow the mouse")
        controller.invalidate()
        box.origin.y += 95
        pointer(.leftMouseDown, a, clicks: 2); pointer(.leftMouseUp, a, clicks: 2); wait()
        expect(visible(), "double-click selection remains available")
        if failures > 0 { exit(1) }
        print("PASS: typing, composition, delayed AX, keyboard selection, window drag, resize, stale bounds, drag and double-click")
    }
}
SelectionCopyController.testIntent()
