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

// Load an explicit per-app exclusion through the persisted schema. A disabled exclusion inherits.
let exclusionsSuite = suite + ".exclude"
let exclusionsDefaults = UserDefaults(suiteName: exclusionsSuite)!
defer { exclusionsDefaults.removePersistentDomain(forName: exclusionsSuite) }
let initial = GestureBindingStore(defaults: exclusionsDefaults)
let globalRule = initial.rule(for: .fourDoubleTap, bundle: editor)!
let shell = GestureBinding(trigger: .fourDoubleTap, scope: .application(id: editor, name: "Edit fixture"), action: .chord(w))
var savedRows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(initial.bindings + [shell])) as! [[String: Any]]
savedRows[savedRows.count - 1]["action"] = ["ignore": [:] as [String: Any]]
exclusionsDefaults.set(try JSONSerialization.data(withJSONObject: savedRows), forKey: GestureBindingStore.preferenceKey)
let reloaded = GestureBindingStore(defaults: exclusionsDefaults)
guard reloaded.loadIssue == nil, var exclusion = reloaded.rule(for: .fourDoubleTap, bundle: editor),
      exclusion.id == shell.id, exclusion.action.shortcut(for: editor) == nil,
      reloaded.rule(for: .fourDoubleTap, bundle: chrome) == globalRule else {
    fputs("FAIL: per-application no-action must outrank the global Cmd-W rule after restart\n", stderr); exit(1)
}
exclusion.enabled = false
precondition(reloaded.save(exclusion))
precondition(reloaded.rule(for: .fourDoubleTap, bundle: editor) == globalRule)
print("Explicit per-app exclusion survives restart; disabling restores inheritance")


// Upgrade reads the 0.1.4 payload without modifying it, and writes exclusions separately.
exclusionsDefaults.removeObject(forKey: GestureBindingStore.preferenceKey)
let oldPayload = try JSONEncoder().encode([globalRule])
exclusionsDefaults.set(oldPayload, forKey: "gestures.bindings.v1")
let upgraded = GestureBindingStore(defaults: exclusionsDefaults)
precondition(upgraded.bindings == [globalRule])
exclusion.enabled = true
precondition(upgraded.save(exclusion))
precondition(exclusionsDefaults.data(forKey: "gestures.bindings.v1") == oldPayload)
precondition(GestureBindingStore(defaults: exclusionsDefaults).rule(for: .fourDoubleTap, bundle: editor)?.action == .ignore)

var swipes = GestureTrial(kind: .swipe)
var taps = GestureTrial(kind: .doubleTap)
for n in 0..<20 {
    swipes.observe(.fourLeft)
    taps.observe(.fourDoubleTap)
    if n == 0 { taps.observe(.fourDoubleTap) }
    swipes.advance()
    taps.advance()
}
precondition(swipes.finished && swipes.correct == 20 && swipes.unexpectedDoubleTaps == 0)
precondition(taps.finished && taps.correct == 19 && taps.unexpectedDoubleTaps == 1)
taps.advance()
precondition(taps.completed == 20)
print("Twenty-trial preview tracks missed/duplicate double taps separately from real window actions")
