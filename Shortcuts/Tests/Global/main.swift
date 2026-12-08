import AppKit
import Carbon

let layout = ShortcutKeyMap()
let wanted = ShortcutChord(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command,.control])
let typedA = layout.chord("a", modifiers: [.control,.command])
precondition(ExternalHotkeyScan.displayedChord("⌃⌘A", layout: layout) == typedA)
precondition(ExternalHotkeyScan.displayedChord("Ctrl + Command + A", layout: layout) == typedA)
precondition(ExternalHotkeyScan.displayedChord("Control + Foo + A", layout: layout) == nil)
precondition(ExternalHotkeyScan.raycast("Control-Command-0") == wanted)
precondition(ExternalHotkeyScan.raycast("Unrecognized-0") == nil)
precondition(ExternalHotkeyScan.raycast("Control-999") == nil)
precondition(ExternalHotkeyScan.screenshotPreferenceAction("globalScreenshotHotkey") == "截取屏幕")
precondition(ExternalHotkeyScan.screenshotPreferenceAction("receiveShortcutData") == nil)
precondition(ExternalHotkeyScan.screenshotPreferenceAction("ScreenshotLastSavePath") == nil)
precondition(ExternalHotkeyScan.preferenceChord(["keyCode":0,"modifierFlags":wanted.modifiers.rawValue],layout: layout) == wanted)
precondition(ExternalHotkeyScan.preferenceChord(["carbonKeyCode":0,"carbonModifiers":cmdKey | controlKey],layout: layout) == wanted)
precondition(ExternalHotkeyScan.preferenceChord(["keyCode":0,"modifierFlags":1],layout:layout) == nil)

let config = Data(#"{"profiles":[{"selected":false,"complex_modifications":{"rules":[{"manipulators":[{"type":"basic","from":{"key_code":"b"}}]}]}},{"selected":true,"complex_modifications":{"rules":[{"manipulators":[{"type":"basic","from":{"key_code":"a","modifiers":{"mandatory":["right_control","left_command"],"optional":["shift"]}},"to":[{"key_code":"f12"}],"conditions":[{"type":"device_if"}]},{"type":"basic","from":{"key_code":"c","modifiers":{"mandatory":["fn"]}},"to":[{"key_code":"f1"}]}]}]}}]}"#.utf8)
let remaps = ExternalHotkeyScan.karabiner(config)
precondition(remaps.count == 2 && remaps.contains { $0.chord == wanted })
precondition(remaps.allSatisfy { $0.detail.contains("条件") && $0.detail.contains("左右") })
let wechat = ShortcutInstalledApp(id:"com.tencent.xinWeChat",name:"微信",url:URL(fileURLWithPath:"/Applications/WeChat.app"),info:[:])
var local = ShortcutReport()
ExternalHotkeyScan.scan(app: wechat, layout: layout, report: &local)
let candidate = local.facts.first { $0.owner == wechat.id && $0.chord == wanted }
if let candidate, candidate.scope == .vendorDefault {
    precondition(candidate.source.contains("待核验") && !candidate.scope.global)
    precondition(local.referenceSources[wechat.id]?.isEmpty == false)
}
let sampleApp = ShortcutInstalledApp(id:"cn.better365.ishotpro",name:"iShot Pro",url:URL(fileURLWithPath:"/mock/iShot Pro.app"),info:[:])
var report = ShortcutReport()
ExternalHotkeyScan.scan(app:sampleApp,layout:layout,report:&report)
precondition(report.facts.contains { $0.action == "OCR 文字识别" && $0.scope == .vendorDefault } || report.facts.contains { $0.action == "OCR 文字识别" && $0.scope == .globalPreference })
print("External shortcut sources passed: modifier/physical-key decoding, selected Karabiner profile, conditional variants and separation of product references.")
if let candidate { print("Installed WeChat candidate:",candidate.chord.displayName,candidate.scope.rawValue,candidate.source) }
