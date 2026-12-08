import AppKit
import ImageIO
import ScreenCaptureKit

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
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("XTools 截图 " + UUID().uuidString)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    tool.directory = folder
    let resolved = try! tool.verifiedDirectory()
    precondition(resolved.standardizedFileURL.path == folder.standardizedFileURL.path)
    var openCount = 0
    let recordOpen: ScreenshotTool.OpenURLs = { urls, app, configuration, _ in
        openCount += 1
        precondition(urls.count == 1 && urls[0].standardizedFileURL.path == folder.standardizedFileURL.path)
        precondition(Bundle(url: app)?.bundleIdentifier == "com.apple.finder" && configuration.activates)
    }
    tool.openDirectory(using: recordOpen)
    precondition(openCount == 1)
    try! FileManager.default.removeItem(at: folder)
    tool.openDirectory(using: recordOpen)
    precondition(tool.status.contains("不可用") && openCount == 1)
    try! Data().write(to: folder)
    tool.openDirectory(using: recordOpen)
    precondition(tool.status.contains("不可用") && openCount == 1)
    try! FileManager.default.removeItem(at: folder)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    tool.openDirectory(using: recordOpen)
    precondition(openCount == 2 && tool.status.isEmpty)
    print("Open screenshot directory: verified real Finder bundle, exact selected folder, deletion, regular file replacement and recovery")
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

private func bitmap(width: Int, height: Int, color: CGColor) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

private func pixel(_ image: CGImage, x: Int, bottomY: Int) -> [UInt8] {
    let region = CGRect(x: x, y: image.height - bottomY - 1, width: 1, height: 1)
    let part = image.cropping(to: region)!
    var value = [UInt8](repeating: 0, count: 4)
    value.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(part, in: CGRect(x: 0,y: 0,width: 1,height: 1))
    }
    return value
}

private func isRed(_ p: [UInt8]) -> Bool { p[0] > 185 && p[1] < 100 && p[2] < 95 && p[3] == 255 }

private func checkMarkup() throws {
    let leftScreen = CGRect(x: -120, y: -15, width: 120, height: 100)
    let rightScreen = CGRect(x: 0, y: 15, width: 160, height: 110)
    let selection = CGRect(x: -60, y: 25, width: 180, height: 40)
    let left = leftScreen.intersection(selection), right = rightScreen.intersection(selection)
    precondition(CaptureGeometry.sourceRect(left, screen: leftScreen) == CGRect(x: 60, y: 20, width: 60, height: 40))
    precondition(CaptureGeometry.sourceRect(right, screen: rightScreen) == CGRect(x: 0, y: 60, width: 120, height: 40))
    let white = bitmap(width: 60, height: 40, color: CGColor(gray: 1, alpha: 1))
    let blue = bitmap(width: 240, height: 80, color: CGColor(srgbRed: 0, green: 0.3, blue: 0.8, alpha: 1))
    let joined = try CaptureRaster.compose(tiles: [.init(rect: left, scale: 1, image: white),
                                                        .init(rect: right, scale: 2, image: blue)], in: selection)
    precondition(joined.width == 360 && joined.height == 80)
    precondition(pixel(joined, x: 55, bottomY: 30)[0] > 245 && pixel(joined, x: 280, bottomY: 30)[2] > 175)

    let box = CaptureMark(tool: .rectangle, start: .init(x: 7, y: 6), end: .init(x: 26, y: 16))
    let arrow = CaptureMark(tool: .arrow, start: .init(x: 72, y: 12), end: .init(x: 123, y: 12))
    let cover = CaptureMark(tool: .cover, start: .init(x: 135, y: 3), end: .init(x: 158, y: 24))
    let result = try CaptureRaster.render(image: joined, size: selection.size, marks: [box, arrow, cover])
    precondition(!isRed(pixel(joined, x: 40, bottomY: 12)))
    precondition(isRed(pixel(result, x: 40, bottomY: 12)) && isRed(pixel(result, x: 190, bottomY: 24)))
    precondition(!isRed(pixel(result, x: 40, bottomY: 65)) && !isRed(pixel(result, x: 190, bottomY: 55)))
    let screen = CGRect(x: -900, y: -400, width: 700, height: 500)
    let size = CGSize(width: 285, height: 40)
    let normal = CGRect(x: -770, y: -280, width: 350, height: 100)
    let bar = CaptureGeometry.toolbarFrame(selection: normal, visible: screen, size: size)
    precondition(screen.contains(bar) && bar.maxY < normal.minY)
    let low = CGRect(x: -899, y: -399, width: 110, height: 60)
    let inverted = CaptureGeometry.toolbarFrame(selection: low, visible: screen, size: size)
    precondition(screen.contains(inverted) && inverted.minY > low.maxY)

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    for format in ["png", "jpg", "tiff"] {
        let file = try CaptureOutput.deliverEdited(result, format: format, folder: folder, board: nil)!
        let encoded = CGImageSourceCreateWithURL(file as CFURL, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(encoded, 0, nil)!
        precondition(file.pathExtension == format && decoded.width == 360 && decoded.height == 80)
        let covered = pixel(decoded, x: 282, bottomY: 20)
        precondition(covered[0] < 8 && covered[1] < 8 && covered[2] < 8 && covered[3] == 255, "redaction not baked into " + format)
        precondition(isRed(pixel(decoded, x: 40, bottomY: 12)) && isRed(pixel(decoded, x: 190, bottomY: 24)))
    }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let saved = try CaptureOutput.deliverEdited(result, format: "jpg", folder: folder, board: board)
    let png = board.data(forType: .png)!
    let pasted = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(png as CFData, nil)!, 0, nil)!
    precondition(saved == nil && NSImage(pasteboard: board) != nil && isRed(pixel(pasted, x: 190, bottomY: 24)))
    let document = NSTextView(frame: NSRect(x: 0, y: 0, width: 280, height: 100))
    document.isRichText = true
    document.importsGraphics = true
    precondition(document.readSelection(from: board), "AppKit rich-text paste rejected the copied image")
    let text = document.attributedString()
    precondition(text.length > 0 && text.attribute(.attachment, at: 0, effectiveRange: nil) != nil,
                 "Pasting did not create an image attachment in the blank rich-text document")
    print("Mixed-scale negative-origin composition, bottom-up Retina markup, toolbar bounds, PNG/JPEG/TIFF and pasteboard pixels passed")
}
try checkMarkup()

@MainActor private final class CaptureFixtureView: NSView {
    override func draw(_ dirty: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        NSColor(srgbRed: 0.93, green: 0.1, blue: 0.08, alpha: 1).setFill()
        NSRect(x: 0, y: bounds.midY, width: bounds.width/2, height: bounds.height/2).fill()
        NSColor(srgbRed: 0.05, green: 0.75, blue: 0.12, alpha: 1).setFill()
        NSRect(x: bounds.midX, y: 0, width: bounds.width/2, height: bounds.height/2).fill()
    }
}

@MainActor private func verifyActualRegion() async throws {
    guard CGPreflightScreenCaptureAccess(), let screen = NSScreen.main else {
        print("SC region fixture unavailable: capture permission or screen missing")
        return
    }
    let rect = NSRect(x: screen.visibleFrame.midX.rounded() - 80, y: screen.visibleFrame.midY.rounded() - 50,
                      width: 160, height: 100)
    let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
    window.setFrame(rect, display: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = true
    window.ignoresMouseEvents = true
    window.contentView = CaptureFixtureView(frame: NSRect(origin: .zero, size: rect.size))
    window.orderBack(nil)
    window.displayIfNeeded()
    defer { window.orderOut(nil); window.close() }
    try await Task.sleep(nanoseconds: 150_000_000)
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let fixture = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }),
          let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let display = content.displays.first(where: { $0.displayID == id.uint32Value }) else {
        throw AreaCaptureError.displayChanged
    }
    // Include only the fixture: this check cannot capture the user's windows.
    let filter = SCContentFilter(display: display, including: [fixture])
    let crop = rect.insetBy(dx: 20, dy: 15)
    let tile = try await CaptureRaster.captureTile(crop, on: screen, filter: filter)
    let w = tile.image.width, h = tile.image.height
    precondition(w == Int(crop.width * screen.backingScaleFactor) && h == Int(crop.height * screen.backingScaleFactor))
    let red = pixel(tile.image, x: w/4, bottomY: 3*h/4), green = pixel(tile.image, x: 3*w/4, bottomY: h/4)
    precondition(isRed(red) && green[1] > 150 && green[0] < 90 && green[2] < 90,
                 "SC source crop mismatch; upper-left \(red), lower-right \(green)")
    print("Real ScreenCaptureKit partial-window crop and Retina orientation passed (\(w) × \(h) pixels)")
}

@MainActor private func checkEditorWindow() async throws {
    guard let screen = NSScreen.main else { throw AreaCaptureError.displayChanged }
    let rect = NSRect(x: screen.visibleFrame.midX - 270, y: screen.visibleFrame.midY - 130, width: 540, height: 260)
    let start = CGPoint(x: rect.minX + 55, y: rect.minY + 80)
    let end = CGPoint(x: rect.maxX - 50, y: rect.maxY - 20)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    var action: CaptureDestination?
    let editor = AreaCaptureEditor(surfaces: { [(screen, rect)] }, snapshot: { selection in
        bitmap(width: Int(selection.width*2), height: Int(selection.height*2), color: CGColor(gray: 1, alpha: 1))
    }, deliver: { image, _, selected in
        action = selected
        _ = try CaptureOutput.deliverEdited(image, format: "png", folder: FileManager.default.temporaryDirectory, board: board)
    })
    func button(_ label: String, in root: NSView) -> NSButton? {
        if let b = root as? NSButton, b.accessibilityLabel() == label { return b }
        return root.subviews.lazy.compactMap { button(label, in: $0) }.first
    }
    let running = Task { try await editor.run() }
    try await Task.sleep(nanoseconds: 120_000_000)
    guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.level == .screenSaver && $0.frame == rect }),
          let canvas = panel.contentView else { throw AreaCaptureError.image }
    func drag(_ a: CGPoint, _ b: CGPoint) {
        let pairs: [(NSEvent.EventType, CGPoint)] = [(.leftMouseDown,a),(.leftMouseDragged,b),(.leftMouseUp,b)]
        for (kind,point) in pairs {
            let local = panel.convertPoint(fromScreen: point)
            let event = NSEvent.mouseEvent(with: kind, location: local, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)!
            switch kind {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
    }
    drag(start,end)
    try await Task.sleep(nanoseconds: 100_000_000)
    precondition(editor.phase == .editing && editor.image != nil)
    let box = button("画矩形框 (R)", in: canvas)!
    let arrow = button("画箭头 (A)", in: canvas)!
    let undo = button("撤销上一次标注 (⌘Z)", in: canvas)!
    let copy = button("复制到剪贴板 (Return)", in: canvas)!
    let toolbarRect = panel.convertToScreen(canvas.convert(copy.bounds, from: copy))
    precondition(toolbarRect.maxY < editor.selection.minY && rect.contains(toolbarRect))
    box.performClick(nil)
    drag(CGPoint(x: start.x+12, y: start.y+15), CGPoint(x:start.x+115, y:start.y+58))
    precondition(editor.marks.count == 1 && undo.isEnabled)
    undo.performClick(nil)
    precondition(editor.marks.isEmpty && !undo.isEnabled)
    arrow.performClick(nil)
    drag(CGPoint(x:start.x+20, y:start.y+8), CGPoint(x:start.x+110, y:start.y+8))
    copy.performClick(nil)
    try await running.value
    let png = board.data(forType: .png)!
    let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(png as CFData, nil)!, 0, nil)!
    precondition(action == .clipboard && isRed(pixel(image, x: 128, bottomY: 16)))
    precondition(!panel.isVisible)
    print("Native selection surface, attached toolbar placement, rectangle/undo/arrow and copy button passed")
}

Task { @MainActor in
    do {
        try await verifyActualRegion()
        if CommandLine.arguments.contains("--editor-window") { try await checkEditorWindow() }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Capture integration check failed: \(error)\n".utf8))
        exit(1)
    }
}
NSApplication.shared.run()
