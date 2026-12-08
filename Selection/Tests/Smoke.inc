// A second process pastes through AppKit's native text editor and reads only its named fixture board.
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--paste-fixture" {
    let board = NSPasteboard(name: .init(CommandLine.arguments[2]))
    let editor = NSTextView()
    editor.isRichText = false
    let pasted = editor.readSelection(from: board, type: .string)
    exit(pasted && editor.string == CommandLine.arguments[3] ? 0 : 1)
}


private final class SelectionClickFixture: NSObject {
    let board = NSPasteboard.withUniqueName()
    let source = AXUIElementCreateApplication(getpid())

    func sample(text: String = "划词样本", start: Int = 3, focus: AXUIElement? = nil,
                marker: CFTypeRef? = nil) -> SelectionSnapshot {
        SelectionSnapshot(pid: getpid(), element: source, focus: focus ?? source, text: text,
                          range: CFRange(location: start, length: text.utf16.count), marker: marker, bounds: nil)
    }

    @objc func clickCopy() {
        sample().copyIfUnchanged(since: sample(), to: board)
    }
}

extension SelectionReader {
    fileprivate static func testSelectionGuards() {
        let app = AXUIElementCreateApplication(getpid())
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        for status: AXError in [.cannotComplete, .apiDisabled, .invalidUIElement] {
            let failed = SelectionOrigin(status: status, value: nil)
            guard case .failed = failed else { fatalError("AX failure counted as a verified origin") }
            precondition(verifiedSources(focus: failed, hit: .found(app), hint: app, pid: getpid(), deadline: deadline) == nil)
            precondition(verifiedSources(focus: .found(app), hit: failed, hint: app, pid: getpid(), deadline: deadline) == nil)
        }
        precondition(verifiedSources(focus: .absent, hit: .absent, hint: app, pid: getpid(), deadline: deadline) == nil)
        guard case .failed = SelectionOrigin(status: .success, value: "invalid" as CFString),
              case .absent = SelectionOrigin(status: .noValue, value: nil) else { fatalError("Invalid AX origin") }
        precondition(!allowsReading(role: kAXSecureTextFieldSubrole) { _ in fatalError("Secure role should stop immediately") })
        precondition(!allowsReading(role: kAXTextFieldRole) { _ in (.success, kAXSecureTextFieldSubrole as CFString) })
        precondition(!allowsReading(role: kAXWindowRole) { key in
            key == kAXSubroleAttribute ? (.attributeUnsupported, nil) : (.success, kCFBooleanTrue)
        })
        precondition(!allowsReading(role: kAXTextAreaRole) { _ in (.cannotComplete, nil) })
        precondition(!allowsReading(role: kAXTextAreaRole) { _ in (.success, nil) })
        precondition(allowsReading(role: kAXTextAreaRole) { key in
            key == kAXSubroleAttribute ? (.noValue, nil) : (.success, kCFBooleanFalse)
        })
        precondition(selectedString(direct: { "" }, marked: { "网页选区" }, ranged: { fatalError() }) == "网页选区")
        precondition(selectedString(direct: { nil }, marked: { nil }, ranged: { "文本选区" }) == "文本选区")
        let start = AXTextMarkerCreate(nil, [1], 1)
        let end = AXTextMarkerCreate(nil, [2], 1)
        precondition(nonemptyMarker(AXTextMarkerRangeCreate(nil, start, end)) != nil)
        precondition(nonemptyMarker(AXTextMarkerRangeCreate(nil, start, start)) == nil)
        var caret = CFRange(location: 3, length: 0)
        precondition(textRange(AXValueCreate(.cfRange, &caret)) == nil)
    }
}

private func testSelection() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    SelectionReader.testSelectionGuards()
    let pointOnSource = CGPoint(x: 212, y: 390)
    let sourceControl = AXUIElementCreateApplication(getpid())
    let firstHit = SelectionHit.resolve(at: pointOnSource, previous: nil) { _ in .found(sourceControl) }.captured
    precondition(firstHit != nil)
    var recheckPoint: CGPoint?
    let recheck = SelectionHit.resolve(at: nil, previous: firstHit) { point in
        recheckPoint = point
        return .found(sourceControl)
    }
    guard recheckPoint == pointOnSource, recheck.captured != nil else {
        print("FAIL: clicking a hit-only selection did not recheck its original point")
        exit(1)
    }
    let anotherControl = AXUIElementCreateSystemWide()
    for changed in [SelectionOrigin.absent, .failed, .found(anotherControl)] {
        let recheck = SelectionHit.resolve(at: nil, previous: firstHit) { _ in changed }
        guard case .failed = recheck.origin, recheck.captured == nil else {
            fatalError("Changed, inaccessible or missing hit target must cancel the action")
        }
    }
    let focusOnly = SelectionHit.resolve(at: nil, previous: nil) { _ in fatalError("No point for keyboard selection") }
    guard case .absent = focusOnly.origin else { fatalError("Unexpected pointer origin") }
    let fixture = SelectionClickFixture()
    let board = fixture.board
    defer { board.releaseGlobally() }
    board.setString("原文", forType: .string)

    let mixedCase = fixture.sample(text: "XTools")
    mixedCase.copyIfUnchanged(since: mixedCase, to: board, action: .uppercase)
    precondition(board.string(forType: .string) == "XTOOLS")
    mixedCase.copyIfUnchanged(since: mixedCase, to: board, action: .lowercase)
    precondition(board.string(forType: .string) == "xtools")
    board.setString("原文", forType: .string)
    let original = fixture.sample()
    let changed = [fixture.sample(text: "其他文字"), fixture.sample(start: 9),
                   fixture.sample(focus: AXUIElementCreateSystemWide())]
    for candidate in changed {
        candidate.copyIfUnchanged(since: original, to: board)
        precondition(board.string(forType: .string) == "原文")
    }

    let bytes: [UInt8] = [1, 4, 8]
    let point = AXTextMarkerCreate(nil, bytes, bytes.count)
    let next = AXTextMarkerCreate(nil, [2, 4, 8], 3)
    let end = AXTextMarkerCreate(nil, [3, 4, 8], 3)
    let rangeA = AXTextMarkerRangeCreate(nil, point, end)
    let rangeB = AXTextMarkerRangeCreate(nil, next, end)
    precondition(!CFEqual(rangeA, rangeB))
    fixture.sample(marker: rangeA).copyIfUnchanged(since: fixture.sample(marker: rangeB), to: board)
    precondition(board.string(forType: .string) == original.text)

    board.clearContents()
    board.setString("原文", forType: .string)
    let panel = SelectionPanel(target: fixture, action: #selector(SelectionClickFixture.clickCopy))
    precondition(!panel.canBecomeMain && !panel.canBecomeKey)
    precondition(panel.styleMask.contains(.nonactivatingPanel))
    let area = NSRect(x: -9000, y: -9000, width: 600, height: 400)
    panel.present(near: NSPoint(x: area.maxX - 2, y: area.maxY - 2), within: area)
    precondition(area.contains(panel.frame))
    guard let button = panel.contentView?.subviews.first as? SelectionButton else {
        fatalError("Missing copy control")
    }
    precondition(button.acceptsFirstMouse(for: nil))
    precondition(!panel.isKeyWindow && !panel.isMainWindow)
    button.performClick(nil)
    precondition(board.string(forType: .string) == original.text)
    panel.orderOut(nil)
    let controller = SelectionCopyController()
    if !AXIsProcessTrusted() { controller.setEnabled(true) }
    controller.setEnabled(false)
    print("Selection tests passed: AX failures, secure controls, source verification, stale text, range and focus, native and web selection ranges, offscreen panel, copy button, private pasteboard, lifecycle.")
}

testSelection()

/// Read actual AppKit selection attributes from a non-frontmost synthetic NSTextView.
private func testCompatibilitySamples() {
    let surface = SelectionCompatibility.Sample(surface: .textEdit, appVersion: "fixture")
    let content = surface.content
    let textView = NSTextView()
    textView.string = content
    let fixture = SelectionClickFixture()
    let board = fixture.board
    defer { board.releaseGlobally() }
    var matches = 0, rejected = 0
    for number in 1...20 {
        let token = surface.token(number)
        precondition(surface.index(token) == number)
        let range = (content as NSString).range(of: token)
        textView.setSelectedRange(range)
        let read = textView.accessibilitySelectedText() ?? ""
        let liveRange = textView.accessibilitySelectedTextRange()
        let selected = fixture.sample(text: read, start: liveRange.location)
        selected.copyIfUnchanged(since: fixture.sample(text: token, start: range.location), to: board)
        if board.string(forType: .string) == token { matches += 1 }
        let generation = board.changeCount
        textView.setSelectedRange(NSRange(location: range.location + 1, length: range.length - 1))
        let stale = fixture.sample(text: textView.accessibilitySelectedText() ?? "", start: textView.accessibilitySelectedTextRange().location)
        stale.copyIfUnchanged(since: selected, to: board)
        if board.changeCount == generation { rejected += 1 }
        precondition(surface.index(token + "x") == nil && surface.index(token.lowercased()) == nil)
    }
    precondition(matches == 20 && rejected == 20)
    for target in SelectionSurface.allCases {
        let fixture = SelectionCompatibility.Sample(surface: target, appVersion: "fixture")
        let content = fixture.content
        for index in 1...20 { precondition(content.contains(fixture.token(index))) }
        precondition(!content.contains("http://") && !content.contains("https://"))
        precondition(content.contains("<textarea") == (target == .safariForm))
    }
    print("Native NSTextView AX attributes → private clipboard: 20/20 matched; 20/20 stale selections preserved the board. Five local fixture formats passed.")
}
testCompatibilitySamples()

// This fixture has no access to the user's general pasteboard, apps or preferences.
extension SelectionCompatibility {
    fileprivate static func verifySessionIsolation() {
        let suite = "local.xtools.tests.selection-lab." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let lab = SelectionCompatibility(prefs: prefs)
        let run = Sample(surface: .safariPage, appVersion: "test")
        lab.active = run
        lab.board = NSPasteboard.withUniqueName()
        precondition(!lab.receive("unrelated selection", bundle: run.surface.bundleID) { _ in fatalError() })
        precondition(!lab.receive(run.token(1), bundle: "other.app") { _ in fatalError() })
        for n in 1...20 {
            let word = run.token(n)
            precondition(lab.receive(word, bundle: run.surface.bundleID))
            precondition(lab.receive(word, bundle: run.surface.bundleID) { _ in })
            precondition(lab.active?.copied.count == n - 1)
            for _ in 0..<2 {
                precondition(lab.receive(word, bundle: run.surface.bundleID) { board in board.setString(word, forType: .string) })
            }
        }
        lab.finish()
        let saved = SelectionCompatibility(prefs: prefs).records[run.surface.rawValue]
        precondition(saved?.seen == 20 && saved?.copied == 20 && saved?.copyRejections == 20)
        precondition(!lab.receive(run.token(1), bundle: run.surface.bundleID) { _ in fatalError() })
        let archive = String(data: prefs.data(forKey: key)!, encoding: .utf8)!
        precondition(!archive.contains(run.token(1)))
        print("Diagnostic sessions ignore unrelated selections/apps, count each matched sample once, and persist counts only")
    }
}
SelectionCompatibility.verifySessionIsolation()

extension SelectionPanel {
    fileprivate var visibleMessage: String? { feedback.isHidden ? nil : feedbackLabel.stringValue }
}

extension SelectionCompatibility {
    fileprivate func beginIsolatedSample(_ sample: Sample) -> NSPasteboard {
        precondition(active == nil)
        let output = NSPasteboard.withUniqueName()
        active = sample
        board = output
        return output
    }
}

private func pasteInNewProcess(from board: NSPasteboard, expected: String) throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--paste-fixture", board.name.rawValue, expected]
    try child.run()
    child.waitUntilExit()
    precondition(child.terminationStatus == 0, "A separate NSTextView could not paste the written plain text")
}

extension SelectionCopyController {
    fileprivate static func verifyPanelTransaction(verification: Bool, changeSelection: Bool) throws {
        let sample = SelectionCompatibility.Sample(surface: .textEdit, appVersion: "fixture")
        let output = NSPasteboard.withUniqueName()
        defer { output.releaseGlobally() }
        let lab = SelectionCompatibility.shared
        let verificationBoard = verification ? lab.beginIsolatedSample(sample) : nil
        defer { if verification { lab.cancel() } }

        let source = AXUIElementCreateApplication(getpid())
        let editor = NSTextView()
        editor.string = "文稿 \(sample.token(1)) 已选"
        let range = (editor.string as NSString).range(of: sample.token(1))
        editor.setSelectedRange(range)
        let original = SelectionSnapshot(pid: getpid(), element: source, focus: source,
            text: editor.accessibilitySelectedText()!, range: CFRange(location: range.location, length: range.length),
            marker: nil, bounds: nil)
        if changeSelection { editor.setSelectedRange(NSRange(location: 0, length: 2)) }
        let freshRange = editor.accessibilitySelectedTextRange()
        let checked = SelectionSnapshot(pid: getpid(), element: source, focus: source,
            text: editor.accessibilitySelectedText()!, range: CFRange(location: freshRange.location, length: freshRange.length),
            marker: nil, bounds: nil)
        let gate = DispatchSemaphore(value: 0)
        var runtime = SelectionRuntime()
        runtime.frontPID = { getpid() }
        runtime.frontBundle = { sample.surface.bundleID }
        runtime.authorized = { true }
        runtime.normalBoard = { output }
        runtime.read = { _, _, _, previous in
            precondition(previous != nil)
            _ = gate.wait(timeout: .now() + 2)
            return checked
        }
        let controller = SelectionCopyController(runtime: runtime)
        controller.enabled = true
        controller.pid = getpid()
        let screen = NSScreen.screens.first!.visibleFrame
        controller.present(original, mouse: CGPoint(x: screen.midX, y: screen.midY), desktopTop: screen.maxY)
        let panel = controller.panel!
        defer { controller.setEnabled(false) }
        panel.setFrameOrigin(NSPoint(x: -8800, y: -8800))
        guard let button = panel.contentView?.subviews.compactMap({ $0 as? SelectionButton }).first(where: { $0.tag == SelectionAction.copy.rawValue }) else {
            fatalError("No copy button")
        }
        precondition(!button.needsPanelToBecomeKey)
        if verification { precondition(button.title == "验证复制") }
        output.setString("上次内容", forType: .string)
        // Route a complete mouse press/release through AppKit window hit testing and button tracking.
        let click = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: click, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let down = mouse(.leftMouseDown)
        NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
        panel.sendEvent(down)
        precondition(panel.visibleMessage == "正在处理" && panel.isVisible && !panel.isKeyWindow)
        controller.received(source, kAXFocusedUIElementChangedNotification)
        controller.received(source, kAXSelectedTextChangedNotification)
        precondition(output.string(forType: .string) == "上次内容")
        gate.signal()
        let deadline = Date(timeIntervalSinceNow: 2)
        while controller.phase != .receipt, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        let expected = changeSelection ? "选区已变化" : verification ? "验证板已写入" : "已复制"
        precondition(controller.phase == .receipt && panel.visibleMessage == expected, "Missing confirmed action outcome")
        if verification || changeSelection { precondition(output.string(forType: .string) == "上次内容") }
        if !changeSelection { try pasteInNewProcess(from: verificationBoard ?? output, expected: sample.token(1)) }
    }

    fileprivate static func verifySourceUnavailableBeforeRead() {
        let sample = SelectionCompatibility.Sample(surface: .textEdit, appVersion: "fixture")
        let board = SelectionCompatibility.shared.beginIsolatedSample(sample)
        var runtime = SelectionRuntime()
        runtime.frontBundle = { nil }
        runtime.read = { _, _, _, _ in fatalError("Unavailable source reached AX reader") }
        let controller = SelectionCopyController(runtime: runtime)
        controller.pid = getpid()
        controller.enabled = true
        defer { controller.setEnabled(false) }
        let source = AXUIElementCreateApplication(getpid())
        controller.panel = SelectionPanel(target: controller, action: #selector(copySelection(_:)))
        let original = SelectionSnapshot(pid: getpid(), element: source, focus: source, text: sample.token(1),
                                         range: nil, marker: nil, bounds: nil)
        let generation = board.changeCount
        controller.schedule(hint: source, mouse: nil, copy: original)
        guard controller.phase == .receipt, controller.panel?.visibleMessage == "无法复核选区",
              board.changeCount == generation else {
            print("FAIL: an unavailable verification source left the copy button without a result")
            exit(1)
        }
    }
}

SelectionCopyController.verifySourceUnavailableBeforeRead()
try SelectionCopyController.verifyPanelTransaction(verification: false, changeSelection: false)
try SelectionCopyController.verifyPanelTransaction(verification: false, changeSelection: true)
try SelectionCopyController.verifyPanelTransaction(verification: true, changeSelection: false)
print("Production panel clicks survived duplicate AX notifications, pasted plain text in a second NSTextView process, rejected a changed selection and isolated verification clipboard writes.")

extension SelectionCopyController {
    private enum PasteTiming { case release, changedDuringPress, switchApps, copiedElsewhere, deactivate }

    private static func checkPasteTiming(_ timing: PasteTiming) {
        let output = NSPasteboard.withUniqueName()
        defer { output.releaseGlobally() }
        let oldText = "previous-clipboard"
        let selected = "new-selected-text"
        let laterText = "other-copy-after-click"
        precondition(output.setString(oldText, forType: .string))
        let source = AXUIElementCreateApplication(getpid())
        let original = SelectionSnapshot(pid: getpid(), element: source, focus: source, text: selected,
            range: CFRange(location: 0, length: selected.utf16.count), marker: nil, bounds: nil)
        let readStarted = DispatchSemaphore(value: 0)
        let allowRead = DispatchSemaphore(value: 0)
        let sourceChanged = DispatchSemaphore(value: 0)
        var foreground = getpid()
        var runtime = SelectionRuntime()
        runtime.frontPID = { foreground }
        runtime.authorized = { true }
        runtime.normalBoard = { output }
        runtime.read = { _, _, _, previous in
            precondition(previous != nil)
            readStarted.signal()
            if timing == .changedDuringPress, sourceChanged.wait(timeout: .now()) == .success {
                return SelectionSnapshot(pid: getpid(), element: source, focus: source, text: "new range",
                    range: CFRange(location: 12, length: 9), marker: nil, bounds: nil)
            }
            if timing != .release && timing != .changedDuringPress { _ = allowRead.wait(timeout: .now() + 2) }
            return original
        }
        let controller = SelectionCopyController(runtime: runtime)
        controller.enabled = true
        controller.pid = getpid()
        let screen = NSScreen.screens.first!.visibleFrame
        controller.present(original, mouse: CGPoint(x: screen.midX, y: screen.midY), desktopTop: screen.maxY)
        let panel = controller.panel!
        defer { controller.setEnabled(false) }
        panel.setFrameOrigin(NSPoint(x: -8800, y: -8800))
        let button = panel.contentView!.subviews.compactMap { $0 as? SelectionButton }.first { $0.tag == SelectionAction.copy.rawValue }!
        if timing == .release || timing == .changedDuringPress {
            defer { panel.onPress = nil }
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            let release = mouse(.leftMouseUp)
            if timing == .changedDuringPress {
                let normalPress = panel.onPress
                panel.onPress = { tracking, tag in
                    normalPress?(tracking, tag)
                    guard tracking else { return }
                    precondition(panel.isTrackingPress && controller.pressCheck?.ready(within: 500) == true)
                    sourceChanged.signal()
                    controller.received(source, kAXSelectedTextChangedNotification)
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                _ = readStarted.wait(timeout: .now() + 0.6)
                Thread.sleep(forTimeInterval: 0.06)
                precondition(output.string(forType: .string) == oldText, "Pressing without releasing committed a copy")
                NSApp.postEvent(release, atStart: false)
            }
            panel.sendEvent(mouse(.leftMouseDown))
            if timing == .release {
                precondition(output.string(forType: .string) == selected, "Immediate paste after release still sees the previous clipboard")
            } else {
                let deadline = Date().addingTimeInterval(2)
                while controller.phase != .receipt && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
                precondition(panel.visibleMessage == "选区已变化" && output.string(forType: .string) == oldText,
                             "A source change between down and up must invalidate the completed preflight")
            }
            return
        }
        // Accessibility activation has no mouse-down preflight. The accepted click must
        // survive switching to the paste destination, with security and ownership fences.
        controller.copySelection(button)
        precondition(readStarted.wait(timeout: .now() + 1) == .success)
        switch timing {
        case .switchApps:
            foreground += 1
            controller.detach(preservingCopy: true)
        case .copiedElsewhere:
            output.clearContents()
            precondition(output.setString(laterText, forType: .string))
        case .deactivate:
            controller.setEnabled(false)
        case .release, .changedDuringPress: preconditionFailure()
        }
        allowRead.signal()
        let deadline = Date().addingTimeInterval(2)
        while controller.busy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        let expected = timing == .switchApps ? selected : timing == .copiedElsewhere ? laterText : oldText
        precondition(!controller.busy && output.string(forType: .string) == expected, "Wrong pasteboard after pending copy: \(timing)")
    }

    fileprivate static func verifyImmediatePaste() {
        for timing in [PasteTiming.release, .changedDuringPress, .switchApps, .copiedElsewhere, .deactivate] { checkPasteTiming(timing) }
    }

    fileprivate static func verifyQueuedDragLocations() {
        let controller = SelectionCopyController()
        controller.enabled = true
        controller.pid = getpid()
        defer { controller.setEnabled(false) }
        func mouse(_ type: CGEventType, x: CGFloat) -> NSEvent {
            let cg = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: 150), mouseButton: .left)!
            return NSEvent(cgEvent: cg)!
        }
        let down = mouse(.leftMouseDown, x: 100), up = mouse(.leftMouseUp, x: 340)
        let top = NSScreen.screens.first!.frame.maxY
        precondition(Self.mouseLocation(for: down, desktopTop: top) == NSPoint(x: 100, y: top - 150))
        precondition(Self.mouseLocation(for: up, desktopTop: top) == NSPoint(x: 340, y: top - 150))
        // Both events reach the callback together; the real pointer has not moved.
        controller.received(down)
        controller.received(up)
        precondition(controller.delay != nil, "A queued 240 pt selection drag was treated as a single click")
    }
}
SelectionCopyController.verifyImmediatePaste()
SelectionCopyController.verifyQueuedDragLocations()
print("Verified paste immediately on mouse-up, application switch after click, newer external copy preserved and disabling cancels pending copy.")
