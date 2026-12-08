import AppKit

private func assertThat(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data(("FAIL " + message + "\n").utf8)); exit(1)
    }
}

let layout = ShortcutKeyMap()
if CommandLine.arguments.contains("--installed") {
    for name in ["Antigravity", "OpenMTP", "BenchLocal"] {
        let url = URL(fileURLWithPath: "/Applications/\(name).app", isDirectory: true)
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
        var report = ShortcutReport()
        let start = ProcessInfo.processInfo.systemUptime
        ElectronMenuScan.scan(app: .init(id:id,name:name,url:url,info:bundle.infoDictionary ?? [:]), layout:layout, report:&report)
        print("\(name) \(report.facts.count) declarations in \(String(format:"%.3f",ProcessInfo.processInfo.systemUptime - start)) s")
        for fact in report.facts.sorted(by: { ($0.action,$0.chord.displayName) < ($1.action,$1.chord.displayName) }) {
            assertThat(fact.scope == .declaration, "only declaration scope")
            print("  \(fact.action) · \(fact.chord.displayName) [\(fact.path)]")
        }
    }
    exit(0)
}

let source = #"""
// { label: "Line Comment", accelerator: "Cmd+L" }
/* { label: 'Block Comment', accelerator: 'Ctrl+B' } */
const docs = "{ label: 'Quoted Example', accelerator: 'Cmd+Q' }";
const template = `docs ${`inner text`} { label: "Template Example", accelerator: "Cmd+T" }`;
const re = /{label:"Regex Example",accelerator:"Cmd+R"}/g;
const cross = [{label:'Sibling A'}, {accelerator:'Cmd+A'}];
const nested = {label:'Outer', meta: {accelerator:'Cmd+O'}, extra:true};
const disabled = {label:'Disabled', accelerator:'Cmd+D', click() { return true }, enabled:false};
const hiddenGroup = {submenu:[{ label:'Hidden Child', accelerator:'Cmd+H' }], visible:false};
const inverted = {label:"Explicitly disabled", accelerator:"Cmd+J", disabled:!0};
const spread = {label:"Supplied elsewhere", accelerator:"Cmd+Q", ...overrides};
const computed = {label:"Unknown property", accelerator:"Cmd+Q", [setting]:true};
const dynamic = {label:'Dynamic', accelerator:'Cmd+E' + suffix};
const off = {label:'Off', accelerator:'Cmd+F', registerAccelerator: !1};
const override = {label:'Overwritten', accelerator:'Cmd+O', accelerator:runtimeKey};
const actual = [
  {label:'真实菜单', click() { let demo = '{label:"Fake",accelerator:"Ctrl+J"}' }, accelerator:'Cmd+Shift+N'},
  {role:'reload', accelerator:'Command+R'},
  {"label": "保存副本", "accelerator": "Control+S", "enabled": true}
];
"""#
let found = ElectronMenuScan.items(in:Data(source.utf8), layout:layout)
let expected = Set(["真实菜单","重新加载","保存副本"])
let titles = Set(found.map(\.action))
assertThat(titles == expected, "literal declarations only; unexpected=\(titles.subtracting(expected)) missing=\(expected.subtracting(titles))")
assertThat(found.contains(where: { $0.action == "真实菜单" && $0.chord == ShortcutChord(keyCode:45,modifiers:[.command,.shift]) }), "match fields across nested method")
print("Electron lexical declarations passed")


let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-electron-" + UUID().uuidString)
defer { try? FileManager.default.removeItem(at: dir) }
let appURL = dir.appendingPathComponent("Sample.app")
let resource = appURL.appendingPathComponent("Contents/Resources/app")
let mainDir = resource.appendingPathComponent("src")
try FileManager.default.createDirectory(at: mainDir, withIntermediateDirectories: true)
try Data(#"{"main":"./src/start.js"}"#.utf8).write(to:resource.appendingPathComponent("package.json"))
try Data("const item = {label:'测试入口', accelerator:'Cmd+J'}".utf8).write(to:mainDir.appendingPathComponent("start.js"))
try Data(#"[{"label":"测试菜单","accelerator":"Ctrl+F"}]"#.utf8).write(to:mainDir.appendingPathComponent("menu.json"))
let outside = dir.appendingPathComponent("outside.js")
try Data("const other = {label:'不得读取', accelerator:'Cmd+Q'}".utf8).write(to:outside)
try FileManager.default.createSymbolicLink(at:mainDir.appendingPathComponent("linkedMenu.js"), withDestinationURL:outside)
let app = ShortcutInstalledApp(id:"test.electron", name:"Sample", url:appURL, info:[:])
var report = ShortcutReport()
ElectronMenuScan.scan(app:app,layout:layout,report:&report)
assertThat(report.facts.isEmpty, "plain Resources/app without Electron runtime must stay unattributed")
try FileManager.default.createDirectory(at:appURL.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"), withIntermediateDirectories:true)
ElectronMenuScan.scan(app:app,layout:layout,report:&report)
assertThat(Set(report.facts.map(\.action)) == Set(["测试入口", "测试菜单"]), "expanded manifest fallback includes only bounded in-package files")
assertThat(report.facts.allSatisfy { $0.scope == .declaration && $0.path.hasPrefix("Contents/Resources/app/src/") }, "expanded resource provenance")
let malformed = Data("const x = {submenu:[{label:'incomplete',accelerator:'Cmd+A'}]".utf8)
assertThat(ElectronMenuScan.items(in:malformed, layout:layout).isEmpty, "unclosed ancestor must not publish descendants")
print("Expanded Electron app, resource isolation, provenance and incomplete source checks passed")
