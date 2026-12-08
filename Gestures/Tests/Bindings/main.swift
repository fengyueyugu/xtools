import AppKit

let suite = "local.xtools.tests.bindings." + UUID().uuidString
let settings = UserDefaults(suiteName: suite)!
defer { settings.removePersistentDomain(forName: suite) }
let rules = GestureBindingStore(defaults: settings)
let editor = "com.example.editor"
let chrome = "com.google.Chrome"

let w = ShortcutChord(keyCode: 13, modifiers: [.command])
precondition(rules.bindings.count == 3)
precondition(rules.rule(for: .fourDoubleTap, bundle: editor)?.action.shortcut(for: editor) == w)
let events = w.makeKeyEvents()!
precondition(events.down.type == .keyDown && events.up.type == .keyUp)
for event in [events.down, events.up] {
    precondition(event.flags == [.maskCommand] && event.getIntegerValueField(.keyboardEventKeycode) == 13)
}
precondition(rules.rule(for: .leftTap, bundle: editor) == nil)
precondition(rules.rule(for: .leftTap, bundle: chrome)?.action.shortcut(for: chrome) == ShortcutChord(keyCode: 123, modifiers: [.command, .option]))
precondition(rules.rule(for: .leftTap, bundle: "com.apple.Safari")?.action.shortcut(for: "com.apple.Safari") == ShortcutChord(keyCode: 48, modifiers: [.shift, .control]))

let browserOverride = GestureBinding(trigger: .leftTap, scope: .application(id: chrome, name: "Chrome"), action: .chord(w))
precondition(rules.save(browserOverride))
precondition(rules.rule(for: .leftTap, bundle: chrome)?.id == browserOverride.id)
let conflict = GestureBinding(trigger: .leftTap, scope: .application(id: chrome, name: "中文名"), action: .chord(w))
precondition(rules.issue(for: conflict) != nil && !rules.save(conflict))
var extra = GestureBinding(trigger: .fiveUp, scope: .allApps, action: .chord(ShortcutChord(keyCode: 0, modifiers: .control)))
precondition(rules.save(extra))
precondition(rules.extraMask == TrackpadGesture.fiveUp.mask)
precondition(GestureBindingStore(defaults: settings).rule(for: .fiveUp, bundle: editor) == extra)
extra.enabled = false
precondition(rules.save(extra) && rules.extraMask == 0)
precondition(rules.rule(for: .fiveUp, bundle: editor) == nil)
rules.remove(browserOverride.id)
precondition(rules.rule(for: .leftTap, bundle: chrome)?.action == .previousTab)
for rule in rules.bindings { rules.remove(rule.id) }
precondition(GestureBindingStore(defaults: settings).bindings.isEmpty)
settings.set(Data([0xff]), forKey: GestureBindingStore.preferenceKey)
let corrupt = GestureBindingStore(defaults: settings)
precondition(corrupt.bindings.isEmpty && corrupt.loadIssue != nil)
precondition(corrupt.save(browserOverride))
precondition(settings.data(forKey: GestureBindingStore.preferenceKey + ".recovery") == Data([0xff]))
precondition(TrackpadGesture.selectable.count == 22)
print("Gesture binding storage, scope precedence, native ⌘W event pair, enabled-mask and recovery passed")
