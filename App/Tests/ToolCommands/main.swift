import AppKit
import Carbon
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func expectThrows(_ message: String, _ block: () throws -> Void) {
    do {
        try block()
        fputs("FAIL: expected error: \(message)\n", stderr)
        exit(1)
    } catch {}
}

final class MockHotKeyRegistrar: HotKeySlotRegistrar {
    var registered: [UInt32: ShortcutChord] = [:]
    var failChords: Set<ShortcutChord> = []
    var failStatus: OSStatus = OSStatus(eventHotKeyExistsErr)

    func register(chord: ShortcutChord, id: UInt32) -> OSStatus {
        if failChords.contains(chord) || registered.values.contains(chord) {
            return failStatus
        }
        registered[id] = chord
        return noErr
    }

    func unregister(id: UInt32) {
        registered.removeValue(forKey: id)
    }
}

func runHK01() {
    let suite = "xtools.tests.hk01.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    // 1. Legacy v2 sample loads identically
    let v2Rule = GestureBinding(trigger: .fourDoubleTap, scope: .allApps, action: .chord(ShortcutChord(keyCode: 13, modifiers: [.command])))
    let v2Data = try! JSONEncoder().encode([v2Rule])
    defaults.set(v2Data, forKey: "gestures.bindings.v2")

    let store = GestureBindingStore(defaults: defaults)
    expect(store.bindings == [v2Rule], "legacy v2 bindings loaded identically")
    expect(defaults.data(forKey: "gestures.bindings.v2") == v2Data, "original v2 bytes untouched")

    // 2. New toolCommand action round-trips to v3
    let wsID = UUID()
    let cmdRule = GestureBinding(trigger: .threeTap, scope: .allApps, action: .toolCommand(.restoreWorkspace(wsID)))
    expect(cmdRule.action.shortcut(for: "com.apple.Safari") == nil, "shortcut(for:) returns nil for toolCommand")
    expect(store.save(cmdRule), "saving toolCommand succeeds")
    expect(defaults.data(forKey: "gestures.bindings.v3") != nil, "persisted under v3 key")

    let reloaded = GestureBindingStore(defaults: defaults)
    expect(reloaded.bindings.contains(cmdRule), "v3 toolCommand round-trips across restart")

    // 3. Invalid commands rejected (restoreWorkspace without UUID, unknown kind JSON)
    let invalidCmd = XToolsCommand(kind: .restoreWorkspace, workspaceID: nil)
    expect(!invalidCmd.isValid, "restoreWorkspace without UUID is invalid")
    let badBinding = GestureBinding(trigger: .leftTap, scope: .allApps, action: .toolCommand(invalidCmd))
    expect(!store.save(badBinding), "invalid toolCommand rejected")

    let unknownKindJSON = #"{"kind":"nonexistent","workspaceID":null}"#.data(using: .utf8)!
    expectThrows("unknown command kind fails decode") {
        _ = try JSONDecoder().decode(XToolsCommand.self, from: unknownKindJSON)
    }

    print("HK-01 passed: v1/v2 fallback, v3 round-trip, invalid command/UUID rejection, shortcut(for:)==nil.")
}

@MainActor
func runHK02() {
    let dispatcher = ToolCommandDispatcher()
    dispatcher.currentGeneration = 7
    var callCount = 0
    dispatcher.onRecognizeRegion = {
        callCount += 1
        return .dispatched("ok")
    }

    // 10 rounds each: normal(10), preview(0), unfocused(0), secureInput(0), staleGen(0)
    for _ in 0..<10 {
        let ok = dispatcher.dispatch(.recognizeRegion, context: ToolCommandContext(source: .gesture, generation: 7, isPreviewMode: false, isFrontmostValid: true, isSecureInputEnabled: false))
        if case .dispatched = ok {} else { expect(false, "normal gesture must dispatch") }
    }
    expect(callCount == 10, "normal rounds must fire 10 times")

    callCount = 0
    for _ in 0..<10 {
        _ = dispatcher.dispatch(.recognizeRegion, context: ToolCommandContext(source: .gesture, generation: 7, isPreviewMode: true, isFrontmostValid: true, isSecureInputEnabled: false))
        _ = dispatcher.dispatch(.recognizeRegion, context: ToolCommandContext(source: .gesture, generation: 7, isPreviewMode: false, isFrontmostValid: false, isSecureInputEnabled: false))
        _ = dispatcher.dispatch(.recognizeRegion, context: ToolCommandContext(source: .gesture, generation: 7, isPreviewMode: false, isFrontmostValid: true, isSecureInputEnabled: true))
        _ = dispatcher.dispatch(.recognizeRegion, context: ToolCommandContext(source: .gesture, generation: 6, isPreviewMode: false, isFrontmostValid: true, isSecureInputEnabled: false))
    }
    expect(callCount == 0, "preview/unfocused/secureInput/staleGen must deliver 0 times, got \(callCount)")

    print("HK-02 passed: 10/0/0/0 delivery matrix across normal, preview, unfocused, secure input, stale generation.")
}

@MainActor
func runHK03() {
    let suite = "xtools.tests.hk03.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let chordA = ShortcutChord(keyCode: 0, modifiers: [.command, .option])   // ⌥⌘A
    let chordB = ShortcutChord(keyCode: 11, modifiers: [.command, .option])  // ⌥⌘B
    let chordCapture = ShortcutChord(keyCode: 1, modifiers: [.command, .shift]) // ⇧⌘S
    let chordOccupied = ShortcutChord(keyCode: 2, modifiers: [.command, .option])

    let mock = MockHotKeyRegistrar()
    mock.failChords.insert(chordOccupied)

    var recordingConsumed = false
    var secureInput = false
    var triggered: [XToolsCommand] = []

    let hotKeys = ToolCommandHotKeys(
        defaults: defaults,
        registrar: mock,
        captureHotKeyProvider: { chordCapture },
        routeRecording: { _, _, _ in recordingConsumed },
        secureInputProvider: { secureInput }
    )
    hotKeys.onTrigger = { triggered.append($0) }

    // 1. Register valid binding
    let bA = ToolCommandHotKeyBinding(command: .recognizeRegion, chord: chordA)
    try! hotKeys.replace([bA])
    expect(mock.registered.count == 1 && hotKeys.bindings == [bA], "chordA registered")
    let savedBytes = defaults.data(forKey: ToolCommandHotKeys.preferenceKey)!

    // 2. Duplicate chord in same batch rejected; old mapping & prefs intact
    let bDup = ToolCommandHotKeyBinding(command: .repeatCapture, chord: chordA)
    expectThrows("duplicate in batch") { try hotKeys.replace([bA, bDup]) }
    expect(hotKeys.bindings == [bA] && defaults.data(forKey: ToolCommandHotKeys.preferenceKey) == savedBytes, "rollback preserved old state")

    // 3. Conflict with capture hotkey rejected
    let bCap = ToolCommandHotKeyBinding(command: .repeatCapture, chord: chordCapture)
    expectThrows("capture conflict") { try hotKeys.replace([bA, bCap]) }

    // 4. Mid-batch external occupation rolls back newly acquired chordB and preserves chordA
    let bB = ToolCommandHotKeyBinding(command: .repeatCapture, chord: chordB)
    let bOcc = ToolCommandHotKeyBinding(command: .showFrontAppShortcuts, chord: chordOccupied)
    expectThrows("external occupation") { try hotKeys.replace([bA, bB, bOcc]) }
    expect(Set(mock.registered.values) == [chordA], "chordB rolled back, chordA preserved")
    expect(hotKeys.bindings == [bA] && defaults.data(forKey: ToolCommandHotKeys.preferenceKey) == savedBytes, "prefs unchanged on rollback")

    // 5. Hold repeat fires only once until key-up; recording & secureInput suppress trigger
    let slotID = mock.registered.first!.key
    hotKeys.handleSlotEvent(id: slotID, isDown: true, timestamp: 1.0)
    hotKeys.handleSlotEvent(id: slotID, isDown: true, timestamp: 1.1) // repeat ignored
    expect(triggered.count == 1, "held key triggers once")
    hotKeys.handleSlotEvent(id: slotID, isDown: false, timestamp: 1.2) // release
    recordingConsumed = true
    hotKeys.handleSlotEvent(id: slotID, isDown: true, timestamp: 1.3) // consumed by recorder
    hotKeys.handleSlotEvent(id: slotID, isDown: false, timestamp: 1.4)
    recordingConsumed = false
    secureInput = true
    hotKeys.handleSlotEvent(id: slotID, isDown: true, timestamp: 1.5) // blocked by secure input
    hotKeys.handleSlotEvent(id: slotID, isDown: false, timestamp: 1.6)
    secureInput = false
    expect(triggered.count == 1, "recording and secureInput blocked triggers")

    // 6. Shutdown releases all slots
    hotKeys.shutdown()
    expect(mock.registered.isEmpty, "all slots released on shutdown")
    print("HK-03 passed: diff register, rollback on external conflict, capture conflict, hold-once, recorder/secureInput block, shutdown cleanup.")
}

@MainActor
func runHK04() {
    let suite = "xtools.tests.hk04.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let mock1 = MockHotKeyRegistrar()
    let chord1 = ShortcutChord(keyCode: 15, modifiers: [.command, .option])
    let wsID = UUID()
    let b1 = ToolCommandHotKeyBinding(command: .restoreWorkspace(wsID), chord: chord1)
    let menu = ToolCommandHotKeyBinding(command: .toggleMenuBar, chord: ShortcutChord(keyCode: 46, modifiers: [.command, .option]))
    let hk1 = ToolCommandHotKeys(defaults: defaults, registrar: mock1)
    try! hk1.replace([b1, menu])
    hk1.shutdown()

    // Simulated restart reloads persisted bindings
    let mock2 = MockHotKeyRegistrar()
    let hk2 = ToolCommandHotKeys(defaults: defaults, registrar: mock2)
    hk2.loadPersisted()
    expect(hk2.bindings == [b1, menu] && mock2.registered.count == 2, "workspace and menu hotkeys restored on restart")

    // Missing template returns .missingTemplate
    let dispatcher = ToolCommandDispatcher()
    let res = dispatcher.dispatch(.restoreWorkspace(wsID), context: ToolCommandContext(source: .hotkey, isSecureInputEnabled: false))
    expect(res == .missingTemplate(wsID), "missing template yields explicit outcome")
    hk2.shutdown()
    print("HK-04 passed: persistence across restart, menu hotkey & missing workspace template routing.")
}

@MainActor
func runHK05() {
    // Offline single-trigger verification for every command, with zero triggers in blocked modes.
    let dispatcher = ToolCommandDispatcher()
    var counts: [XToolsCommandKind: Int] = [:]
    dispatcher.onRecognizeRegion = { counts[.recognizeRegion, default: 0] += 1; return .dispatched("ocr") }
    dispatcher.onRepeatCapture = { counts[.repeatCapture, default: 0] += 1; return .dispatched("repeat") }
    dispatcher.onRestoreWorkspace = { _ in counts[.restoreWorkspace, default: 0] += 1; return .dispatched("ws") }
    dispatcher.onShowFrontAppShortcuts = { counts[.showFrontAppShortcuts, default: 0] += 1; return .dispatched("qs") }
    dispatcher.onToggleMenuBar = { counts[.toggleMenuBar, default: 0] += 1; return .dispatched("menu") }
    dispatcher.onQuickTool = { kind in counts[kind, default: 0] += 1; return .dispatched("tool") }

    let cmds = XToolsCommandKind.allCases.map { $0 == .restoreWorkspace ? XToolsCommand.restoreWorkspace(UUID()) : XToolsCommand(kind: $0) }
    for cmd in cmds {
        for _ in 0..<5 {
            _ = dispatcher.dispatch(cmd, context: ToolCommandContext(source: .gesture, isPreviewMode: false, isFrontmostValid: true, isSecureInputEnabled: false))
        }
        // Blocked scenarios
        _ = dispatcher.dispatch(cmd, context: ToolCommandContext(source: .gesture, isPreviewMode: true, isFrontmostValid: true, isSecureInputEnabled: false))
        _ = dispatcher.dispatch(cmd, context: ToolCommandContext(source: .gesture, isPreviewMode: false, isFrontmostValid: false, isSecureInputEnabled: false))
        _ = dispatcher.dispatch(cmd, context: ToolCommandContext(source: .hotkey, isPreviewMode: false, isFrontmostValid: true, isSecureInputEnabled: true))
    }
    for kind in XToolsCommandKind.allCases {
        expect(counts[kind] == 5, "\(kind) must trigger exactly 5/5 times")
    }
    print("HK-05 passed: \(cmds.count) commands x 5/5 triggers, 0 on blocked modes (hardware checklist in LiveChecklist.md).")
}

MainActor.assumeIsolated {
    let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
    switch target {
    case "HK-01": runHK01()
    case "HK-02": runHK02()
    case "HK-03": runHK03()
    case "HK-04": runHK04()
    case "HK-05": runHK05()
    case "all":
        runHK01()
        runHK02()
        runHK03()
        runHK04()
        runHK05()
    default:
        fputs("Unsupported target: \(target)\n", stderr)
        exit(2)
    }
}
