import Foundation

var failures = 0
func check(_ valid: Bool, _ message: String) {
    if !valid {
        failures += 1
        print("FAIL: \(message)")
    }
}

let group = #"""
{
    "number": 2,
    "displayName": "Redmi 27 NU",
    "desktopIndex": 1,
    "layout": {"mode":"tiled","preset":"columns","columns":[0.45],"row":0.5},
    "apps": [
        {"bundleID":"com.example.Editor","name":"Editor","regionIndex":0,
         "windowFrame":{"x":0.1,"y":0.2,"width":0.6,"height":0.7}},
        {"executableName":"Local Tool","name":"本地工具","regionIndex":1}
    ],
    "activeIndex": 1
}
"""#

func json(_ groups: String) -> Data {
    Data(#"{"schemaVersion":1,"workspaces":[],"windowGroups":[\#(groups)]}"#.utf8)
}

let current = PortableConfiguration(workspaces: [
    WorkspaceTemplate(name: "Development", apps: [.init(bundleID: "com.example.Editor", displayName: "Editor", regionIndex: 0)],
                      layout: .init(mode: .maximized, preset: .columns, columns: [0.5], row: 0.5))
])
let incoming = try PortableConfigurationCodec.decode(json(group)).configuration
let encoded = try PortableConfigurationCodec.encode(incoming)
let document = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
check((document["windowGroups"] as? [Any])?.count == 1, "group lost in schema-1 round trip")
check(String(decoding: encoded, as: UTF8.self).contains("windowFrame"), "normalized source window geometry lost")
let preview = ConfigurationMigrationPlanner.preview(incoming: incoming, current: current)
check(preview.restoreWindowGroups && preview.selectedModules.isEmpty, "group-only preview unavailable")
check(!preview.selectedModules.contains(.workspaces), "empty import would overwrite local templates by default")
check(preview.warnings.contains { $0.contains("清空本机模板") }, "explicit template removal must warn")
check(preview.localReselectionNotes.contains { $0.contains("已运行") && $0.contains("保留原分组") }, "runtime restore impact missing")
check(MigrationModule.allCases.count == 5, "runtime groups must not enter the settings transaction")
let legacy = try PortableConfigurationCodec.decode(Data(#"{"schemaVersion":1,"workspaces":[]}"#.utf8)).configuration
let legacyData = try PortableConfigurationCodec.encode(legacy)
check(!String(decoding: legacyData, as: UTF8.self).contains("windowGroups"), "legacy file gains a new field")
for empty in [legacy, PortableConfiguration(windowGroups: [])] {
    let plan = ConfigurationMigrationPlanner.preview(incoming: empty, current: current)
    check(!plan.restoreWindowGroups && !plan.selectedModules.contains(.workspaces), "empty or absent groups must not be restored")
}

let second = PortableWindowGroup(number: 3, displayName: "MSI MD342CQP", desktopIndex: nil,
    layout: .init(mode: .maximized, preset: .rows, columns: [], row: 0.5,
                  normalizedFrame: .init(x: 0.1, y: 0.1, width: 0.6, height: 0.7)),
    apps: [.init(bundleID: "com.example.Browser", executableName: nil, name: "Browser", regionIndex: 0)],
    activeIndex: nil)
if let first = incoming.windowGroups?.first {
    check(first.number == 2 && first.desktopIndex == 1 && first.activeIndex == 1, "numbering and active app must be preserved")
    check(first.apps.first?.windowFrame == .init(x: 0.1, y: 0.2, width: 0.6, height: 0.7),
          "normalized window frame changed")
    check(first.apps.last?.executableName == "Local Tool" && first.apps.last?.bundleID == nil, "executable-only fallback lost")
    let config = PortableConfiguration(workspaces: current.workspaces, windowGroups: [first, second])
    let roundTrip = try PortableConfigurationCodec.decode(PortableConfigurationCodec.encode(config)).configuration
    check(roundTrip == config, "multi-display order, optional desktop, layout and regions must round trip")
    var plan = ConfigurationMigrationPlanner.preview(incoming: roundTrip, current: current)
    plan.restoreWindowGroups = false
    check(plan.selectedModules == [.workspaces], "disabling runtime restore must not disable nonempty templates")
}

let withLocalFields = group.replacingOccurrences(of: #""number": 2"#,
    with: #""number":2, "displayID":"private-display", "spaceID":123, "windowTitle":"private-title""#)
    .replacingOccurrences(of: #""name":"Editor""#, with: #""name":"Editor","pid":987,"path":"/private/path""#)
let clean = try PortableConfigurationCodec.encode(PortableConfigurationCodec.decode(json(withLocalFields)).configuration)
check((try JSONSerialization.jsonObject(with: clean) as! NSDictionary) == (document as NSDictionary),
      "local screen, Space, process, title and paths must never be re-exported")

func reject(_ rawGroup: String) throws {
    let data = json(rawGroup)
    let rawConfig = try JSONDecoder().decode(PortableConfiguration.self, from: data)
    do {
        _ = try PortableConfigurationCodec.decode(data)
        check(false, "invalid group accepted on import")
    } catch PortableConfigurationError.invalidWindowGroup {}
    do {
        _ = try PortableConfigurationCodec.encode(rawConfig)
        check(false, "invalid group accepted on export")
    } catch PortableConfigurationError.invalidWindowGroup {}
}
try reject(group + "," + group)
for (needle, replacement) in [
    (#""number": 2"#, #""number": 0"#),
    (#""desktopIndex": 1"#, #""desktopIndex": -1"#),
    (#""activeIndex": 1"#, #""activeIndex": 2"#),
    ("Redmi 27 NU", UUID().uuidString),
    ("Local Tool", "/Applications/Tool"),
    ("Local Tool", ".."),
    ("com.example.Editor", " "),
    (#""bundleID":"com.example.Editor","#, ""),
    (#""name":"Editor""#, #""executableName":"Editor","name":"Editor""#),
    (#""regionIndex":1"#, #""regionIndex":2"#),
    (#""width":0.6"#, #""width":-1"#),
    (#""row":0.5"#, #""row":1"#),
    ("[0.45]", "[0.45,0.4]"),
    ("[0.45]", "[-1]"),
    (#""row":0.5"#, #""row":0.5,"normalizedFrame":{"x":0,"y":0,"width":0,"height":0.7}"#)
] {
    let bad = group.replacingOccurrences(of: needle, with: replacement)
    check(bad != group, "fixture mutation failed")
    try reject(bad)
}
if failures > 0 { exit(1) }
print("PASS: schema-1 groups, multi-screen layout, privacy, validation, separate runtime preview, empty template protection")
