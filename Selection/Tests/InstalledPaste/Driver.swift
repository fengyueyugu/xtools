import AppKit
import ApplicationServices
import Foundation

struct Failure: Error, CustomStringConvertible { let description: String; init(_ s: String) { description=s } }
func require(_ ok: Bool, _ reason: String) throws { if !ok { throw Failure(reason) } }
func now() -> Double { ProcessInfo.processInfo.systemUptime }
func wait(_ time: Double, _ check: () -> Bool) -> Bool {
    let end=now()+time
    repeat {
        if check() { return true }
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.015))
    } while now()<end
    return false
}
let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let token="XToolsQA"+UUID().uuidString.prefix(8)
let board=NSPasteboard.general
let front = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
let original=NSWorkspace.shared.frontmostApplication
let originalMouse=CGEvent(source:nil)?.location
let args=Set(CommandLine.arguments.dropFirst(2))
let noWrite=args.contains("--observe")
let quick=args.contains("--quick")
let surfaces=args.contains("--custom") ? ["custom"] : args.contains("--input") ? ["input"] : args.contains("--body") ? ["body"] : ["body","input","custom"]
let supported=["public.utf8-plain-text","public.utf16-external-plain-text","public.utf16-plain-text","NSStringPboardType","public.rtf","public.rtfd","public.html","public.tiff","public.png","public.jpeg","com.adobe.pdf","Apple HTML pasteboard type","NeXT Rich Text Format v1.0 pasteboard type","NeXT RTFD pasteboard type","NeXT TIFF v4.0 pasteboard type"]
typealias Item = [(NSPasteboard.PasteboardType,Data)]
var snapshot:[Item]=[]
var ownerGeneration:Int?
var expected=""
var latestMouse:CGPoint?
var ownedPids=Set<pid_t>()
var seq=0
var restorationFailed = false
func reply(_ who:String,_ action:String,_ surface:String) throws -> String {
    seq+=1
    let name=String(seq)
    try (name+" "+action+" "+surface).write(to:root.appendingPathComponent(who+".in"),atomically:true,encoding:.utf8)
    var output:String?
    let url=root.appendingPathComponent(who+"."+name)
    try require(wait(2) {
        output=try? String(contentsOf:url,encoding:.utf8);return !(output ?? "").isEmpty
    },who+" did not reply to "+action)
    return output!
}
func seed() throws {
    if let own=ownerGeneration {
        try require(board.changeCount==own,"clipboard changed concurrently before next case")
    } else {
        let start=board.changeCount
        var total=0
        guard let items=board.pasteboardItems else { throw Failure("existing clipboard cannot be snapshotted") }
        snapshot = try items.map { item in
            try item.types.map { type in
                try require(supported.contains(type.rawValue),"clipboard contains a non-restorable type; left intact")
                guard let data=item.data(forType:type) else { throw Failure("clipboard data not materialized; left intact") }
                total+=data.count
                try require(total<=16*1024*1024,"clipboard exceeds snapshot limit; left intact")
                return (type,data)
            }
        }
        try require(board.changeCount==start,"clipboard changed during snapshot")
    }
    board.clearContents()
    ownerGeneration=board.changeCount
    try require(board.setString(token+"-old",forType:.string),"could not seed fixture text")
    ownerGeneration=board.changeCount
}
func acceptClipboard() -> Bool {
    guard board.string(forType:.string)==expected else { return false }
    ownerGeneration=board.changeCount
    return true
}
func restore() {
    guard let own=ownerGeneration else { return }
    if board.changeCount != own && !acceptClipboard() { print("Clipboard changed outside fixture; newer contents preserved."); return }
    let items=snapshot.map { fields -> NSPasteboardItem in
        let item=NSPasteboardItem(); for (type,data) in fields { item.setData(data,forType:type) }; return item
    }
    board.clearContents()
    if !items.isEmpty && !board.writeObjects(items) { print("FAIL: original clipboard restore failed."); restorationFailed = true; return }
    let current=board.pasteboardItems ?? []
    let exact=current.count==snapshot.count && zip(current,snapshot).allSatisfy { (item,fields) in
        Set(item.types)==Set(fields.map{$0.0}) && fields.allSatisfy{item.data(forType:$0.0)==$0.1}
    }
    if !exact { print("FAIL: restored clipboard did not match its original data."); restorationFailed = true; return }
    print("Original system clipboard restored and verified byte-for-byte.")
}
struct Window {
    let pid:pid_t, id:Int, layer:Int, rect:CGRect, title:String
}
func windows()->[Window] {
    let list=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] ?? []
    return list.compactMap { obj in
        guard let pid=obj[kCGWindowOwnerPID as String] as? Int32,
              let raw=obj[kCGWindowBounds as String] as? NSDictionary,
              let rect=CGRect(dictionaryRepresentation:raw),let id=obj[kCGWindowNumber as String] as? Int,
              let layer=obj[kCGWindowLayer as String] as? Int else { return nil }
        let title = ownedPids.contains(pid) ? obj[kCGWindowName as String] as? String ?? "" : ""
        return Window(pid:pid,id:id,layer:layer,rect:rect,title:title)
    }
}
func sendMouse(_ type:CGEventType, _ point:CGPoint, _ target:Window, _ source:pid_t) throws {
    try require(front()==source && target.rect.contains(point),"focus changed or pointer outside designated window")
    var hit:AXUIElement?, owner:pid_t=0
    let hitStatus=AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit)
    try require(hitStatus == .success && hit != nil && AXUIElementGetPid(hit!,&owner) == .success && owner==target.pid,
                "pointer is not over the verified target according to the system hit test")
    CGWarpMouseCursorPosition(point); latestMouse=point
    guard let event=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left) else { throw Failure("mouse event unavailable") }
    event.setIntegerValueField(.mouseEventWindowUnderMousePointer,value:Int64(target.id))
    event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,value:Int64(target.id))
    event.setIntegerValueField(.mouseEventClickState,value:1)
    // Session delivery reaches both the source and XTools' ordinary global mouse monitor.
    event.post(tap:.cghidEventTap)
}
func drag(from start: CGPoint, to end: CGPoint, in window: Window, pid: pid_t) throws {
    try sendMouse(.leftMouseDown, start, window, pid)
    do {
        for step in 1...9 {
            let fraction = Double(step)/9
            let position = CGPoint(x:start.x+(end.x-start.x)*fraction, y:start.y+(end.y-start.y)*fraction)
            try sendMouse(.leftMouseDragged, position, window, pid)
            Thread.sleep(forTimeInterval:0.012)
        }
        try sendMouse(.leftMouseUp, end, window, pid)
    } catch {
        CGEvent(mouseEventSource:nil, mouseType:.leftMouseUp, mouseCursorPosition:start, mouseButton:.left)?.postToPid(pid)
        throw error
    }
}
func paste(_ sink:pid_t) throws {
    try require(front()==sink && ownedPids.contains(sink),"target lost focus before Cmd+V")
    for down in [true,false] {
        let e=CGEvent(keyboardEventSource:nil,virtualKey:9,keyDown:down)!
        e.flags = .maskCommand; e.postToPid(sink)
    }
}
func start(_ executable:String,_ arguments:[String]) throws -> Process {
    let proc=Process(); proc.executableURL=URL(fileURLWithPath:executable);proc.arguments=arguments
    try proc.run();return proc
}
func pidFile(_ name:String) throws -> pid_t {
    var pid:pid_t?
    try require(wait(14){
        if let str=try? String(contentsOf:root.appendingPathComponent(name+".pid"),encoding:.utf8) {pid=Int32(str)}
        return pid != nil
    },"fixture did not launch: "+name)
    return pid!
}
func run() throws {
    try require(AXIsProcessTrusted() && CGPreflightPostEventAccess(),"driver needs existing Accessibility / event posting permission")
    let installed=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/XTools.app").standardizedFileURL
    guard let xt=NSRunningApplication.runningApplications(withBundleIdentifier:"local.xtools.app").first(where:{$0.bundleURL?.standardizedFileURL==installed}) else { throw Failure("installed XTools is not running") }
    let xtpid=xt.processIdentifier
    let sinkApp=root.appendingPathComponent("sink.app").standardizedFileURL
    var procs:[Process]=[]
    defer {
        restore()
        try? "".write(to:root.appendingPathComponent("stop"),atomically:true,encoding:.utf8)
        if let p=front(), ownedPids.contains(p), let original, !original.isTerminated {
            _ = original.activate(options: [.activateAllWindows])
            if !wait(0.4, { front() == original.processIdentifier }), let current = front(), ownedPids.contains(current),
               let path = original.bundleURL {
                NSWorkspace.shared.openApplication(at:path, configuration:.init()) { _, _ in }
                if !wait(2, { front() == original.processIdentifier }) { print("Original foreground application could not be restored."); restorationFailed = true }
            }
        }
        if let originalMouse,let latestMouse,let current=CGEvent(source:nil)?.location,hypot(current.x-latestMouse.x,current.y-latestMouse.y)<3 { CGWarpMouseCursorPosition(originalMouse) }
        let grace=now()+2
        while procs.last?.isRunning==true && now()<grace { Thread.sleep(forTimeInterval:0.025) }
        for child in procs where child.isRunning { child.terminate() }
    }
    if !noWrite { try seed() }
    procs.append(try start(sinkApp.appendingPathComponent("Contents/MacOS/Editor").path,[root.path,token]))
    let sink=try pidFile("sink");ownedPids.insert(sink)
    try require(NSRunningApplication(processIdentifier:sink)?.bundleURL?.standardizedFileURL==sinkApp,"unexpected receiver identity")
    procs.append(try start("/usr/bin/env",["python3",root.appendingPathComponent("Browser.py").path,root.path,token]))
    let source=try pidFile("source")
    try require(NSRunningApplication(processIdentifier:source)?.bundleIdentifier=="com.google.Chrome","unexpected Chrome fixture identity")
    ownedPids.insert(source)
    for (index,surface) in surfaces.enumerated() {
        expected=token+"-"+surface
        if index>0 && !noWrite { try seed() }
        _=try reply("source","show",surface)
        _=NSRunningApplication(processIdentifier:source)?.activate(options:[])
        try require(wait(2){front()==source},"source Chrome could not activate")
        Thread.sleep(forTimeInterval:0.35)
        guard let w=windows().first(where:{$0.pid==source && $0.layer==0 && $0.title.contains(token)}) else { throw Failure("could not verify test browser window") }
        let g=try reply("source","geometry",surface).split(separator:" ").compactMap{Double($0)}
        try require(g.count==4,"fixture returned invalid browser coordinates")
        let a=CGPoint(x:g[0],y:g[1]), b=CGPoint(x:g[2],y:g[3])
        try drag(from:a, to:b, in:w, pid:source)
        try require(wait(1){(try? reply("source","selected",surface))=="ok"},"physical drag did not select the exact browser test text on "+surface)
        print(surface == "custom" ? "Canvas selection verified; browser DOM selection is empty." : surface+": exact selection verified by live Chrome DOM.")
        var overlay:Window?
        try require(wait(2){
            overlay=windows().first(where:{$0.pid==xtpid && $0.rect.height==36 && $0.layer>0 && $0.rect.intersects(w.rect)})
            return overlay != nil
        },"installed XTools did not display a copy panel on "+surface)
        let panel=overlay!
        let p=CGPoint(x:panel.rect.minX+18,y:panel.rect.midY)
        var element:AXUIElement?,desc:CFTypeRef?
        let axApp=AXUIElementCreateApplication(xtpid)
        try require(AXUIElementCopyElementAtPosition(axApp,Float(p.x),Float(p.y),&element) == .success && element != nil,"could not verify XTools copy control")
        for attr in [kAXDescriptionAttribute,kAXTitleAttribute,kAXHelpAttribute] {
            var val:CFTypeRef?
            if AXUIElementCopyAttributeValue(element!,attr as CFString,&val) == .success,(val as? String)=="复制" {desc=val;break}
        }
        try require(desc != nil,"panel control is not the ordinary copy button")
        print(surface+": installed copy button verified.")
        if noWrite { continue }
        try sendMouse(.leftMouseDown,p,panel,source)
        Thread.sleep(forTimeInterval:0.04)
        try sendMouse(.leftMouseUp,p,panel,source)
        if !quick { _=wait(0.9){acceptClipboard()} }
        _=try reply("sink","show",surface)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: sinkApp, configuration: config) { _, _ in }
        try require(wait(3){front()==sink}, "target editor did not activate (board matched: " + String(acceptClipboard()) + ")")
        try paste(sink)
        var actual="empty"
        _=wait(1){actual=(try? reply("sink","pasted",surface)) ?? "unavailable";return actual != "empty"}
        let matched=acceptClipboard()
        print(surface+": general clipboard="+(matched ? "selected":"unchanged or other")+"; Cmd+V="+actual+"; switch="+(quick ? "immediate":"after feedback interval"))
        if surface == "custom" {
            let nativeCopy = try reply("source","native-copy",surface)
            print("Canvas native copy event: " + nativeCopy)
            try require(nativeCopy == "ok","source canvas did not receive exactly one native copy command")
        }
        try require(matched && actual=="selected","installed cross-process paste mismatch ("+surface+")")
    }
}
do { try run(); if restorationFailed { exit(2) } } catch { fputs("FAIL: \(error)\n",stderr); exit(1) }
