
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
    let rangeA = AXTextMarkerRangeCreate(nil, point, point)
    let rangeB = AXTextMarkerRangeCreate(nil, point, point)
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
