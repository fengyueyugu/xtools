import AppKit
import Carbon

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let arguments = CommandLine.arguments
if arguments.count == 3 && arguments[1] == "--reserve", let key = UInt32(arguments[2]) {
    var ref: EventHotKeyRef?
    let flags = UInt32(cmdKey | shiftKey | controlKey | optionKey)
    let status = RegisterEventHotKey(key, flags, EventHotKeyID(signature:0x58545448,id:7),
                                     GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
    FileHandle.standardOutput.write(Data(status == noErr ? [1] : [0]))
    if status == noErr, let ref { _ = FileHandle.standardInput.readDataToEndOfFile(); UnregisterEventHotKey(ref) }
    exit(0)
}

MainActor.assumeIsolated {
    let flags: NSEvent.ModifierFlags = [.control, .option, .command, .shift]
    var tested = false
    for code: UInt16 in [80, 79, 64, 106, 113, 107] {
        let chord = ShortcutChord(keyCode: code, modifiers: flags)
        guard CarbonSlot.inspect(chord) == .available else { continue }
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: arguments[0]).standardizedFileURL
        child.arguments = ["--reserve",String(code)]
        child.standardInput = input
        child.standardOutput = output
        try! child.run()
        let ready = output.fileHandleForReading.readData(ofLength:1) == Data([1])
        if ready { precondition(CarbonSlot.inspect(chord) == .occupied) }
        try! input.fileHandleForWriting.close()
        child.waitUntilExit()
        if ready { precondition(CarbonSlot.inspect(chord) == .available); tested = true; break }
    }
    precondition(tested, "No spare test combination for a controlled second-process hotkey")
    print("Carbon probe found a separately registered hotkey, then confirmed release")
}

let fm = FileManager.default
let tmp = fm.temporaryDirectory.appendingPathComponent("xtools-extra-sources-" + UUID().uuidString)
try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
defer { try? fm.removeItem(at:tmp) }
let product = tmp.appendingPathComponent("Test/Tools/Sample.app")
try fm.createDirectory(at:product.appendingPathComponent("Contents/Helpers/Hidden.app"),withIntermediateDirectories:true)
let extra = ShortcutScanLocations.additionalApps(at:[tmp,product])
precondition(extra == [product.standardizedFileURL] || extra.map(\.path) == [product.resolvingSymlinksInPath().standardizedFileURL.path])
let map = ShortcutKeyMap()
precondition(ServicesShortcutScan.chord("Y",layout:map) == ShortcutChord(keyCode:16,modifiers:[.command,.shift]))
precondition(ServicesShortcutScan.chord("$^@C",layout:map) == ShortcutChord(keyCode:8,modifiers:[.shift,.control,.command]))
let source = ShortcutInstalledApp(id:"local.test.services",name:"Service fixture",url:product,info:[
    "NSServices": [["NSMenuItem":["default":"Action","zh-Hans":"示例服务"],"NSKeyEquivalent":["default":"Y"],"NSMessage":"performFixture"]]
])
var report = ShortcutReport()
ServicesShortcutScan.scan(apps:[source],layout:map,report:&report)
precondition(report.facts.contains { $0.owner == source.id && $0.scope == .services && $0.action == "示例服务" })
print("Extra application roots and localized service shortcuts passed")

guard CarbonSlot.occupied.text.contains("归属未知") else {
    fputs("FAIL: occupied probe must distinguish an occupied slot from the identity of its owner\n", stderr)
    exit(1)
}
let reference = ShortcutFact(chord: ShortcutChord(keyCode: 0, modifiers: [.command, .control]), scope: .vendorDefault,
    owner:"com.tencent.xinWeChat", name:"微信", action:"截屏", source:"历史默认值")
precondition(reference.evidenceLevel.contains("待核验") && reference.verificationStep.contains("设置 → 快捷键"))
let output = ShortcutFact(chord: reference.chord, scope: .gestureOutput, owner:"local.xtools.app",
    name:"XTools", action:"四指轻点双击", source:"手势输出")
precondition(!output.scope.global && output.verificationStep.contains("手势"))
print("Unknown owner, historical evidence and verification destinations passed")

let saveA = ShortcutFact(chord: reference.chord, scope: .app, owner:"local.test.a", name:"App A", action:"保存", source:"运行中菜单")
let saveB = ShortcutFact(chord: reference.chord, scope: .app, owner:"local.test.b", name:"App B", action:"保存", source:"运行中菜单")
precondition(ShortcutOverlap([saveA, saveB]) == .sharedByForegroundApps)
precondition(ShortcutOverlap([reference, output]) == .none)
print("Two foreground commands coexist; a historical candidate and gesture output are not global ownership evidence")
