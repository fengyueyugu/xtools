import AppKit

MainActor.assumeIsolated {
    let suite = "local.xtools.screenshot-tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let tool = ScreenshotTool(prefs: defaults)
    tool.mode = .window
    tool.format = "jpg"
    tool.delay = 5
    tool.shadow = false
    tool.clipboard = true
    let restored = ScreenshotTool(prefs: defaults)
    precondition(restored.mode == .window && restored.format == "jpg" && restored.delay == 5 && restored.clipboard)
    let url = URL(fileURLWithPath: "/tmp/a b.png")
    for mode in CaptureMode.allCases {
        let options = CaptureOptions(mode: mode, format: "png", delay: 3, sound: false, shadow: false, cursor: true)
        let args = options.arguments(to: url)
        precondition(args.last == url.path && args.contains("-x"))
        switch mode {
        case .window: precondition(args.contains("-w") && args.contains("-o") && !args.contains("-C"))
        case .area: precondition(args.contains("-s") && !args.contains("-m"))
        case .display: precondition(args.contains("-m") && args.contains("-C") && !args.contains("-i"))
        }
    }
    if CGPreflightScreenCaptureAccess() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let rect = NSRect(x: 20, y: 20, width: 168, height: 96)
        let target = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        target.backgroundColor = .systemTeal
        target.isReleasedWhenClosed = false
        target.orderBack(nil)
        target.displayIfNeeded()
        defer { target.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("fixture.png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(target.windowNumber), file.path]
        try! process.run()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0, "Could not capture controlled fixture window")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let boardResult = try! CaptureOutput.deliver(file, folder: folder, board: board)
        precondition(boardResult == nil && NSImage(pasteboard: board) != nil)
        let saved = try! CaptureOutput.deliver(file, folder: folder, board: nil)!
        precondition(NSImage(contentsOf: saved) != nil && !FileManager.default.fileExists(atPath: file.path))
        print("Actual capture of fixture window, file delivery and private pasteboard passed")
    } else {
        print("Fixture-window capture skipped: test process lacks screen recording approval")
    }
    print("Capture modes, output arguments and persisted settings passed")
}
