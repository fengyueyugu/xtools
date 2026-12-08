import AppKit
import ImageIO
import ScreenCaptureKit

private final class SampleCard: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        NSColor(srgbRed: 0.12, green: 0.28, blue: 0.28, alpha: 1).setFill()
        NSRect(x: 0, y: bounds.height - 145, width: bounds.width, height: 145).fill()
        ("样本订单" as NSString).draw(at: .init(x:34,y:278),withAttributes:[.font:NSFont.systemFont(ofSize:32),.foregroundColor:NSColor.white])
        ("订单编号" as NSString).draw(at:.init(x:34,y:160),withAttributes:[.font:NSFont.systemFont(ofSize:17),.foregroundColor:NSColor.black])
        ("XTOOLS-DEMO-0421" as NSString).draw(at:.init(x:154,y:160),withAttributes:[.font:NSFont.monospacedSystemFont(ofSize:17,weight:.regular),.foregroundColor:NSColor.black])
    }
}

@MainActor private func measure() async throws {
    guard CGPreflightScreenCaptureAccess(), let screen = NSScreen.main else { throw AreaCaptureError.permission }
    let fm = FileManager.default, temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: temporary) }
    let size = CGSize(width:640,height:360)
    let frame = NSRect(x:screen.visibleFrame.midX.rounded()-320, y:screen.visibleFrame.midY.rounded()-180,
                       width:size.width,height:size.height)
    let window = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    window.setFrame(frame,display:false)
    window.isOpaque = true; window.ignoresMouseEvents = true; window.isReleasedWhenClosed = false
    window.contentView = SampleCard(frame: NSRect(origin:.zero,size:size))
    window.orderBack(nil); window.displayIfNeeded()
    defer { window.orderOut(nil); window.close() }
    try await Task.sleep(nanoseconds:150_000_000)
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly:true)
    guard let fixture = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }),
          let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let display = content.displays.first(where: { $0.displayID == num.uint32Value }) else { throw AreaCaptureError.displayChanged }
    let filter = SCContentFilter(display:display,including:[fixture])
    let expected = CGSize(width:size.width*screen.backingScaleFactor,height:size.height*screen.backingScaleFactor)
    var csv = ["轮次,工具,任务,状态,自动处理毫秒,人工操作数,人工任务耗时,范围"]
    var timings: [String:[Double]] = [:]

    func captureWindow(_ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
        process.arguments = ["-x","-o","-l",String(window.windowNumber),url.path]
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AreaCaptureError.image }
    }
    func validate(_ url: URL) throws {
        guard let data = CGImageSourceCreateWithURL(url as CFURL,nil),
              (CGImageSourceGetType(data) as String?) == "public.png", let image = CGImageSourceCreateImageAtIndex(data,0,nil),
              image.width == Int(expected.width), image.height == Int(expected.height) else { throw AreaCaptureError.image }
    }

    for round in 0...5 { // cold warm-up excluded from the five measured rounds
        for kind in round.isMultiple(of:2) ? ["系统归档","XTools归档","XTools脱敏"] : ["XTools脱敏","XTools归档","系统归档"] {
            let file = temporary.appendingPathComponent(UUID().uuidString + ".png")
            let start = ProcessInfo.processInfo.systemUptime
            if kind == "XTools脱敏" {
                let tile = try await CaptureRaster.captureTile(frame,on:screen,filter:filter)
                let cover = CaptureMark(tool:.cover,start:.init(x:148,y:150),end:.init(x:350,y:194))
                let marked = try CaptureRaster.render(image:tile.image,size:size,marks:[cover])
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                _ = try CaptureOutput.deliverEdited(marked, format:"png",folder:temporary,board:board)
                guard NSImage(pasteboard:board) != nil, let bytes = board.data(forType:.png),
                      let source = CGImageSourceCreateWithData(bytes as CFData,nil),
                      let pasted = CGImageSourceCreateImageAtIndex(source,0,nil) else { throw AreaCaptureError.image }
                let rep = NSBitmapImageRep(cgImage:pasted), scale = screen.backingScaleFactor
                for y in stride(from:155,to:190,by:2) { for x in stride(from:150,to:345,by:2) {
                    guard let color = rep.colorAt(x:Int(CGFloat(x)*scale),y:pasted.height-1-Int(CGFloat(y)*scale))?.usingColorSpace(.sRGB),
                          color.redComponent < 0.02 && color.greenComponent < 0.02 && color.blueComponent < 0.02 else { throw AreaCaptureError.image }
                }}
            } else {
                try captureWindow(file)
                if kind == "XTools归档" {
                    guard let saved = try CaptureOutput.deliver(file,folder:temporary,board:nil) else { throw AreaCaptureError.image }
                    try validate(saved)
                } else { try validate(file) }
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime-start)*1000
            if round > 0 {
                csv.append("\(round),\(kind == "系统归档" ? "macOS" : "XTools"),\(kind == "XTools脱敏" ? "脱敏" : "归档"),自动验收通过,\(String(format:"%.1f",elapsed)),未测,未测,固定窗口及像素校验")
                timings[kind,default:[]].append(elapsed)
            }
        }
        if round > 0 {
            csv += ["\(round),macOS,脱敏,待人工标记复核,,未测,未测,需系统标记或预览的实际界面",
                    "\(round),微信,归档,待人工操作,,未测,未测,实际微信界面",
                    "\(round),微信,脱敏,待人工操作,,未测,未测,实际微信界面"]
        }
    }
    let path = URL(fileURLWithPath:CommandLine.arguments[1])
    try Data(("\u{feff}"+csv.joined(separator:"\n")+"\n").utf8).write(to:path)
    for kind in timings.keys.sorted() {
        let list = timings[kind]!.sorted()
        print("\(kind): \(list.count)/5 自动产物检查；机器处理与校验中位 \(String(format:"%.1f",list[list.count/2])) ms")
    }
    print("人工操作数与用户任务耗时均未计入，微信和系统标记请使用同目录 index.html 完成。")
}

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
Task { @MainActor in
    do { try await measure(); exit(0) }
    catch { print("对照夹具未完成：\(error.localizedDescription)"); exit(1) }
}
NSApp.run()
