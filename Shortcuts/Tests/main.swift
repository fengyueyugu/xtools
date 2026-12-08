import AppKit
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
