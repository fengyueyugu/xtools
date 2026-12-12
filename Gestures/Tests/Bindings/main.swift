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
precondition(TrackpadGesture.selectable.count == 25)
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

// Every learnable item has a real recognizer ID and a demonstration; only post-demo
// completed recognitions advance. Pointer rendering and partial contact frames cannot pass a lesson.
let allGestures = TrackpadGesture.selectable
precondition(allGestures.count == 25 && Set(allGestures).count == 25)
for target in allGestures {
    precondition(target.motion != nil && !target.instruction.isEmpty)
    precondition(target.demoTouches(at: 0.58).contains { $0.strength > 0 })
    var lesson = GestureLesson(target: target)
    lesson.observe(target, began: 5)
    precondition(lesson.phase == .demonstrating && lesson.streak == 0)
    lesson.beginPractice(at: 10)
    lesson.observe(target, began: 9.99)
    lesson.observe(.none, began: 11)
    lesson.observe(.firstFourTap, began: 11)
    precondition(lesson.phase == .practicing && lesson.streak == 0)
    lesson.observe(target, began: 11.1)
    precondition(lesson.streak == 1)
    let other: TrackpadGesture = target == .twoTap || target == .twoDoubleTap ? .threeTap : .twoTap
    lesson.observe(other, began: 11.4)
    precondition(lesson.mismatch == other && lesson.streak == 0)
    for i in 1...3 {
        lesson.observe(.firstFourTap, began: 12 + Double(i))
        lesson.observe(target, began: 12.2 + Double(i))
        precondition(lesson.streak == i)
    }
    precondition(lesson.phase == .passed && lesson.mismatch == nil)
    lesson.observe(other, began: 20)
    precondition(lesson.phase == .passed && lesson.streak == 3)
}
var splitDouble = GestureLesson(target:.fourDoubleTap)
splitDouble.observe(.firstFourTap, began: 2)
splitDouble.beginPractice(at: 2.1)
splitDouble.observe(.fourDoubleTap, began: 2.2)
precondition(splitDouble.streak == 0)
var heldAnchor = GestureLesson(target:.leftTap)
heldAnchor.beginPractice(at:1)
for time in [2.1, 2.1, 2.2] { heldAnchor.observe(.leftTap, began: 2, completedAt: time) }
precondition(heldAnchor.streak == 2)
let preview = GesturePreview()
var adopted: GestureAdoptionRequest?
preview.onAdopt = { adopted = $0 }
preview.target = GestureScope.allApps.identifier
preview.update(.firstFourTap, progress: 3, stamp: 0, interval: 0.5)
preview.adopt()
precondition(adopted == nil)
preview.update(.rightTap, progress: 0, stamp: 1, interval: 0.5)
preview.adopt()
precondition(adopted?.trigger == .rightTap && adopted?.scope == .allApps)
adopted = nil
preview.startLesson(.fiveRight)
let obsoleteLesson = preview.lesson!.id
preview.startLesson(.threeDown)
preview.finishDemo(obsoleteLesson, at: 2)
precondition(preview.lesson?.phase == .demonstrating)
preview.update(.threeDown, progress: 0, stamp: 2.1, interval: 0.5)
precondition(preview.last == .none && preview.adoptable == nil)
preview.finishDemo(preview.lesson!.id, at: 3)
for i in 0..<3 {
    preview.update(.threeDown, progress: 0, stamp: 4 + Double(i), interval: 0.5)
}
preview.adopt()
precondition(adopted?.trigger == .threeDown && preview.lesson?.phase == .passed)
preview.startLesson(nil)
precondition(preview.lesson == nil)
print("All 25 demonstrations, three consecutive practice matches, retry and adoption passed")
try checkDemonstrationCadence()

// A specific app inherits a suggested action but saves into its own scope. An exact
// rule is edited in place. Cancelling the draft performs no write.
let adoptSuite = suite + ".adopt"
let prefs = UserDefaults(suiteName: adoptSuite)!
defer { prefs.removePersistentDomain(forName: adoptSuite) }
let editorRules = GestureBindingStore(defaults: prefs)
let original = editorRules.bindings
let exactRequest = GestureAdoptionRequest(trigger: .fourDoubleTap, scope: .allApps)
let existingDraft = BindingDraft(adopting: exactRequest, store: editorRules)
precondition(existingDraft.binding == original.last && existingDraft.existing)
let targetScope = GestureScope.application(id: chrome, name: "Chrome")
let overrideRequest = GestureAdoptionRequest(trigger: .fourDoubleTap, scope: targetScope)
var override = BindingDraft(adopting: overrideRequest, store: editorRules)
precondition(!override.existing && override.scope == targetScope && override.id != original.last?.id)
precondition(override.binding?.action.shortcut(for:chrome) == w && editorRules.bindings == original)
override.action = .preset(.copy)
precondition(editorRules.save(override.binding!))
let persisted = GestureBindingStore(defaults:prefs)
precondition(persisted.bindings.count == original.count + 1 && persisted.rule(for:.fourDoubleTap,bundle:editor) == original.last)
precondition(persisted.rule(for:.fourDoubleTap,bundle:chrome)?.action.shortcut(for:chrome) == GestureShortcutPreset.copy.chord)
precondition(BindingDraft(adopting:overrideRequest,store:persisted).id == override.id)
let empty = BindingDraft(adopting:GestureAdoptionRequest(trigger:.fiveDown,scope:.allApps),store:persisted)
precondition(empty.binding == nil)
for item in GestureShortcutPreset.allCases {
    var draft = BindingDraft(trigger:.threeUp)
    draft.action = .preset(item)
    precondition(draft.binding?.action.shortcut(for:editor) == item.chord && item.chord.isUsable)
}
precondition(Set(GestureShortcutPreset.allCases.map(\.chord)).count == GestureShortcutPreset.allCases.count)
precondition(GestureShortcutPreset.closeWindow.chord == w)
print("Scope-preserving adopt/edit drafts and every built-in physical shortcut passed")
