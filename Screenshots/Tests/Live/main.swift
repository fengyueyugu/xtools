// This optional smoke test uses a short-lived, synthetic card in a second process.
// The selected rectangle lies entirely within that card; normal user windows are never requested for export.
import AppKit
import ImageIO
import ScreenCaptureKit

private let rect = CGRect(x: NSScreen.main!.visibleFrame.midX.rounded() - 250,
                          y: NSScreen.main!.visibleFrame.midY.rounded() - 130, width: 500, height: 260)

private final class Card: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        NSColor(srgbRed: 0.09, green: 0.27, blue: 0.30, alpha: 1).setFill()
        NSRect(x: 0, y: bounds.midY, width: bounds.width, height: bounds.height/2).fill()
        ("样本订单" as NSString).draw(at: .init(x: 55, y: 183), withAttributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 20, weight: .semibold)
        ])
        ("本地验收专用" as NSString).draw(at: .init(x: 55, y: 156), withAttributes: [
            .foregroundColor: NSColor(white: 0.9, alpha: 1), .font: NSFont.systemFont(ofSize: 12)
        ])
        ("订单编号" as NSString).draw(at: .init(x: 65, y: 95), withAttributes: [
            .foregroundColor: NSColor.black, .font: NSFont.systemFont(ofSize: 14)
        ])
        ("XTOOLS-DEMO-0421" as NSString).draw(at: .init(x: 148, y: 95), withAttributes: [
            .foregroundColor: NSColor.black, .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .medium)
        ])
    }
}

@MainActor private func checkMixedDisplays() async throws {
    let screens = NSScreen.screens
    var pair: (NSScreen, NSScreen, CGRect)?
    for left in screens {
        for right in screens where right.backingScaleFactor != left.backingScaleFactor {
            let overlap = left.visibleFrame.intersection(
                right.visibleFrame.offsetBy(dx: left.visibleFrame.maxX - right.visibleFrame.minX - 1, dy: 0)
            )
            if abs(left.frame.maxX - right.frame.minX) < 1, !overlap.isNull, overlap.height >= 85 {
                let rect = CGRect(x: left.frame.maxX - 40, y: overlap.midY.rounded() - 30, width: 80, height: 60)
                pair = (left, right, rect)
                break
            }
        }
        if pair != nil { break }
    }
    guard let (left, right, area) = pair else { throw AreaCaptureError.displayChanged }
    let colors = [NSColor(srgbRed: 0.82, green: 0.12, blue: 0.16, alpha: 1),
                  NSColor(srgbRed: 0.15, green: 0.23, blue: 0.82, alpha: 1)]
    let windows = [left, right].enumerated().map { index, screen in
        let frame = screen.frame.intersection(area)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false, screen: screen)
        panel.setFrame(frame, display: false)
        panel.backgroundColor = colors[index]
        panel.isOpaque = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        return panel
    }
    defer { windows.forEach { $0.close() } }
    try await Task.sleep(for: .milliseconds(160))
    let share = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    var tiles: [CaptureTile] = []
    for (index, screen) in [left, right].enumerated() {
        guard let display = share.displays.first(where: { $0.displayID == CaptureDisplay.id(of: screen) }),
              let window = share.windows.first(where: { $0.windowID == CGWindowID(windows[index].windowNumber) }) else {
            throw AreaCaptureError.displayChanged
        }
        let filter = SCContentFilter(display: display, including: [window])
        tiles.append(try await CaptureRaster.captureTile(area.intersection(screen.frame), on: screen, filter: filter))
    }
    let image = try CaptureRaster.compose(tiles: tiles, in: area)
    let scale = max(left.backingScaleFactor, right.backingScaleFactor)
    guard image.width == Int(area.width * scale), image.height == Int(area.height * scale) else { throw AreaCaptureError.image }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let red = rep.colorAt(x: image.width / 4, y: image.height / 2)?.usingColorSpace(.sRGB),
          let blue = rep.colorAt(x: image.width * 3 / 4, y: image.height / 2)?.usingColorSpace(.sRGB),
          red.redComponent > 0.7, red.blueComponent < 0.3,
          blue.blueComponent > 0.7, blue.redComponent < 0.3 else { throw AreaCaptureError.image }
    print("Actual adjacent \(left.backingScaleFactor)× and \(right.backingScaleFactor)× screens: \(image.width) × \(image.height), both fixture pixels aligned.")
}

if CommandLine.arguments.contains("--card") {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let w = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    w.setFrame(rect, display: false)
    w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
    w.isOpaque = true; w.isReleasedWhenClosed = false; w.ignoresMouseEvents = true
    w.contentView = Card(frame: NSRect(origin: .zero, size: rect.size))
    w.orderFrontRegardless(); w.displayIfNeeded()
    FileHandle.standardInput.readabilityHandler = { _ in DispatchQueue.main.async { app.terminate(nil) } }
    FileHandle.standardOutput.write(Data([1]))
    app.run()
    exit(0)
}

guard CGPreflightScreenCaptureAccess() else {
    print("No screen recording permission for this test process; live workflow check skipped")
    exit(0)
}
let app = NSApplication.shared
let prior = NSWorkspace.shared.frontmostApplication
app.setActivationPolicy(.accessory)
Task { @MainActor in
    let child = Process(), control = Pipe(), ready = Pipe()
    do {
        if CommandLine.arguments.contains("--mixed-displays") {
            try await checkMixedDisplays()
            exit(0)
        }
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        child.arguments = ["--card"]; child.standardInput = control; child.standardOutput = ready
        try child.run()
        guard ready.fileHandleForReading.readData(ofLength: 1) == Data([1]) else { throw AreaCaptureError.image }
        var result: CGImage?
        let editor = AreaCaptureEditor(surfaces: { [(NSScreen.main!, rect)] }, deliver: { image, _, destination in
            guard destination == .clipboard else { throw AreaCaptureError.image }
            result = image
        })
        let runner = Task { try await editor.run() }
        try await Task.sleep(nanoseconds: 160_000_000)
        let start = CGPoint(x: rect.minX + 35, y: rect.minY + 62)
        let end = CGPoint(x: rect.maxX - 35, y: rect.maxY - 30)
        editor.beginDrag(start); editor.endDrag(end)
        let expires = ProcessInfo.processInfo.systemUptime + 7
        while editor.phase == .fetching && ProcessInfo.processInfo.systemUptime < expires {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard editor.phase == .editing else { editor.cancel(); try await runner.value; throw AreaCaptureError.image }
        editor.setTool(.rectangle)
        editor.beginDrag(.init(x: start.x+20, y: start.y+25))
        editor.endDrag(.init(x: start.x+100, y: start.y+60))
        if let flag = CommandLine.arguments.firstIndex(of: "--proof"), CommandLine.arguments.indices.contains(flag+1) {
            editor.setTool(.arrow)
            editor.beginDrag(.init(x: start.x+360, y: start.y+100))
            editor.endDrag(.init(x: start.x+282, y: start.y+48))
            editor.setTool(.cover)
            editor.beginDrag(.init(x: start.x+107, y: start.y+25))
            editor.endDrag(.init(x: start.x+270, y:start.y+60))
            try await Task.sleep(nanoseconds: 180_000_000)
            let share = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let screen = NSScreen.main,
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let display = share.displays.first(where: { $0.displayID == number.uint32Value }) else { throw AreaCaptureError.displayChanged }
            let fixtures = share.windows.filter {
                $0.owningApplication?.processID == child.processIdentifier ||
                ($0.owningApplication?.processID == getpid() && $0.windowLayer == Int(NSWindow.Level.screenSaver.rawValue))
            }
            guard fixtures.count >= 2 else { throw AreaCaptureError.image }
            let shot = try await CaptureRaster.captureTile(rect, on: screen, filter: SCContentFilter(display: display, including: fixtures))
            try CaptureRaster.encode(shot.image, format: "png").write(to: URL(fileURLWithPath:CommandLine.arguments[flag+1]))
        }
        editor.complete(.clipboard)
        try await runner.value
        guard let result else { throw AreaCaptureError.image }
        let rep = NSBitmapImageRep(cgImage: result)
        func color(_ x: CGFloat, _ y: CGFloat) -> NSColor {
            let scale = CGFloat(result.width)/(end.x-start.x)
            return rep.colorAt(x:Int(x*scale), y:result.height-1-Int(y*scale))!.usingColorSpace(.sRGB)!
        }
        let top = color(310, 122), bottom = color(100, 48), markup = color(80,25)
        precondition(top.greenComponent > 0.22 && top.greenComponent < 0.35 && top.redComponent < 0.3 &&
                     bottom.redComponent > 0.92 && markup.redComponent > 0.75 && markup.greenComponent < 0.3,
                     "Unexpected region colors: \(top) / \(bottom) / \(markup)")
        try control.fileHandleForWriting.close()
        child.waitUntilExit()
        if NSApp.isActive { prior?.activate() }
        print("Actual two-process selection: XTools overlay excluded, crop pixels and annotation confirmed (\(result.width) × \(result.height)).")
        exit(0)
    } catch {
        try? control.fileHandleForWriting.close()
        if child.isRunning { child.terminate() }
        if NSApp.isActive { prior?.activate() }
        FileHandle.standardError.write(Data("Live area capture failed: \(error)\n".utf8))
        exit(1)
    }
}
app.run()
