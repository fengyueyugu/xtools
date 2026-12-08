import AppKit
import SwiftUI
import ApplicationServices

let map = ShortcutKeyMap()
let ctrlA = ShortcutChord(keyCode:0,modifiers:.control)
let cmdW = ShortcutChord(keyCode:13,modifiers:.command)
precondition(map.equivalent("^a") == ctrlA)
precondition(map.equivalent("@w") == cmdW)
precondition(map.equivalent("^A") == ShortcutChord(keyCode:0,modifiers:[.control,.shift]))
precondition(ShortcutKeyMap.carbon(code:0,mask:4096) == ctrlA)
precondition(ShortcutKeyMap.carbon(code:0,mask:131072 + 4096) == nil)
precondition(MenuArchive.read(Data("NIBArchive".utf8),chinese:[:]) == nil)
let fixture = URL(fileURLWithPath:"/Applications/Safari.app/Contents/Resources/Base.lproj/MainMenu.nib")
if let bytes = ShortcutResource.data(fixture), bytes.starts(with:"NIBArchive".utf8) {
    let translations = ShortcutResource.localizedTable(fixture.deletingLastPathComponent().deletingLastPathComponent(),base:"MainMenu")
    let items = MenuArchive.read(bytes,chinese:translations)!
    precondition(items.contains {
        $0.originalTitle == "Close Window" && map.chord($0.key,modifiers:.init(rawValue:$0.flags)) == cmdW
    })
    // Reject truncated tables without instantiating classes from the bundle.
    precondition(MenuArchive.read(bytes.prefix(164),chinese:[:]) == nil)
}
// Starting query two invalidates query one's input, filter, probe and indexed matches immediately.
let ctrlCmdS = ShortcutChord(keyCode:1,modifiers:[.control,.command])
let ctrlCmdA = ShortcutChord(keyCode:0,modifiers:[.control,.command])
var query = ShortcutQuery(seed:ctrlCmdS)
query.filter = "上次过滤"
query.recordingChanged(true)
precondition(query.lookup == nil && query.chord == nil && query.filter.isEmpty)
query.recordingChanged(false) // focus loss / timeout
precondition(query.lookup == nil)
query.recordingChanged(true)
query.select(ctrlCmdA) // key-up delivers to the binding before the recorder finishes
precondition(query.lookup == nil)
query.recordingChanged(false)
precondition(query.lookup == ctrlCmdA && query.lookup != ctrlCmdS)
query.recordingChanged(true)
query.recordingChanged(false)
query.select(ctrlCmdS) // manual picker / callback arriving after recording ended
precondition(query.lookup == ctrlCmdS)

// Exercise the actual SwiftUI view -> NSViewRepresentable callbacks, including index completion
// between sessions. No key monitor is installed and no events are posted to other applications.
@MainActor func testContinuousQueryWindow() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = NSWindow(contentRect:NSRect(x:-4000,y:-4000,width:640,height:440),
                          styleMask:.borderless,backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0; window.ignoresMouseEvents = true
    let host = NSHostingView(rootView:ShortcutInspectorView(initialChord:ctrlCmdS))
    window.contentView = host
    window.orderBack(nil)
    func pump() {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until:Date().addingTimeInterval(0.10))
    }
    func recorder(_ view: NSView) -> ChordRecorderButton? {
        if let field = view as? ChordRecorderButton { return field }
        return view.subviews.lazy.compactMap(recorder).first
    }
    pump()
    guard let button = recorder(host) else { fatalError("query view recorder missing") }
    precondition(button.value == ctrlCmdS)
    button.onRecordingChange?(true)
    pump()
    precondition(button.value == nil && !button.title.contains("⌃⌘S"))
    button.onRecordingChange?(false)
    pump()
    precondition(button.value == nil)
    button.onRecordingChange?(true)
    button.onRecord?(ctrlCmdA)
    button.onRecordingChange?(false)
    pump()
    precondition(button.value == ctrlCmdA && button.title == ctrlCmdA.displayName)
    window.orderOut(nil)
    window.contentView = nil
}
MainActor.assumeIsolated { testContinuousQueryWindow() }

func testEditorBindings() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-editor-test-"+UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let bundle = root.appendingPathComponent("Editor.app")
    let res = bundle.appendingPathComponent("Contents/Resources/app")
    let ext = res.appendingPathComponent("extensions/my-package")
    let cfg = root.appendingPathComponent("Library/Application Support/Fixture/User")
    try FileManager.default.createDirectory(at:ext,withIntermediateDirectories:true)
    try FileManager.default.createDirectory(at:cfg,withIntermediateDirectories:true)
    try Data(#"{"darwinBundleIdentifier":"test.editor","nameShort":"Fixture","dataFolderName":".fixture"}"#.utf8)
        .write(to:res.appendingPathComponent("product.json"))
    let manifest = #"""
    {"name":"test","publisher":"fixture","contributes":{"commands":[{"command":"keep","title":"%translated%"},{"command":"gone","title":"移除"}],
    "keybindings":[{"key":"ctrl+s","command":"keep","mac":"cmd+s","when":"editorFocus"},
    {"key":"ctrl+k ctrl+c","command":"gone","when":"editorFocus && hasSelection"},
    {"key":"ctrl+a","command":"windowsOnly","when":"isWindows"}]}}
    """#
    try Data(manifest.utf8).write(to:ext.appendingPathComponent("package.json"))
    try Data(#"{"translated":"保留操作"}"#.utf8).write(to:ext.appendingPathComponent("package.nls.zh-cn.json"))
    let custom = #"""
    [
      // An unconditional mac override and partial prefix removal; URL in the label is not a comment.
      {"key":"ctrl+k","command":"-gone","when":"editorFocus"},
      {"key":"ctrl+a","command":"custom","when":"resourceScheme == 'https://local/'"},
    ]
    """#
    try Data(custom.utf8).write(to:cfg.appendingPathComponent("keybindings.json"))
    var scanned = ShortcutReport()
    EditorShortcutScan.scan(app:.init(id:"test.editor",name:"Editor",url:bundle,info:[:]),layout:map,report:&scanned,home:root)
    precondition(scanned.facts.count == 2)
    precondition(scanned.facts.contains { $0.action == "保留操作" && $0.chord == ShortcutChord(keyCode:1,modifiers:.command) && $0.scope == .declaration })
    precondition(scanned.facts.contains { $0.action == "custom" && $0.chord == ctrlA && $0.path.contains("https://local/") })
}
try testEditorBindings()
let oldNib = URL(fileURLWithPath:"/Applications/SanDisk Security Uninstaller.app/Contents/Resources/English.lproj/MainMenuDriveUtilities.nib")
if let data = ShortcutResource.data(oldNib), data.starts(with:"bplist00".utf8) {
    precondition(MenuArchive.read(data,chinese:[:])?.contains { $0.key == "q" || $0.key == "w" } == true)
}
let running = MainActor.assumeIsolated { ShortcutInventory.running() }
let started = Date()
DispatchQueue.global(qos:.utility).async {
    let result = ShortcutInventory.scan(map:map,running:running,trusted:AXIsProcessTrusted())
    let ctrl = result.facts.filter { $0.chord == ctrlA }
    precondition(ctrl.contains { $0.scope == .text && $0.action.contains("开头") } || FileManager.default.fileExists(atPath:NSHomeDirectory()+"/Library/KeyBindings/DefaultKeyBinding.dict"))
    let w = result.facts.filter { $0.chord == cmdW }
    print("Installed",result.appNames.count,"with sources",result.sources.count,"archived",result.staticCount,"live",result.liveCount,"system",result.symbolicCount,"entries",result.facts.count,"elapsed",String(format:"%.2fs",Date().timeIntervalSince(started)))
    for item in ctrl.sorted(by:{ $0.name < $1.name }).prefix(8) { print("Ctrl+A",item.name,item.action,item.source) }
    for item in w.filter({ $0.owner == "com.apple.Safari" }).sorted(by: { $0.action < $1.action }) { print("Cmd+W",item.name,item.action,item.source) }
    let screenshot = ShortcutChord(keyCode:21,modifiers:[.command,.shift])
    for item in result.facts.filter({ $0.chord == screenshot && $0.scope == .system }) {
        print("Shift+Cmd+4",item.action,item.source)
    }
    print("Shortcut index checks passed")
    exit(0)
}
dispatchMain()
