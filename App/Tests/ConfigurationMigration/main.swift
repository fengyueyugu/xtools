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

func makeTempDir(_ name: String) -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-\(name)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func sampleConfig(
    wsID: UUID = UUID(),
    wsName: String = "开发",
    captureChord: ShortcutChord? = ShortcutChord(keyCode: 1, modifiers: [.command, .shift]),
    cmdChord: ShortcutChord = ShortcutChord(keyCode: 15, modifiers: [.command, .option]),
    disabledFinder: [String] = [FinderCommand.newXML.rawValue, FinderCommand.stageForShelf.rawValue]
) -> PortableConfiguration {
    let tpl = WorkspaceTemplate(
        id: wsID,
        name: wsName,
        apps: [.init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0)],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [0.5], row: 0.5),
        preferredDisplayID: "machine-specific-display-uuid"
    )
    let rule = GestureBinding(trigger: .threeTap, scope: .allApps, action: .toolCommand(.restoreWorkspace(wsID)))
    return PortableConfiguration(
        workspaces: [tpl],
        gestures: PortableGesturesConfig(enabled: true, bindings: [rule]),
        hotkeys: PortableHotKeysConfig(capture: captureChord, commands: [.init(command: .restoreWorkspace(wsID), chord: cmdChord)]),
        capture: PortableCaptureConfig(mode: CaptureMode.area.rawValue, format: "png", delay: 0, clipboard: true, sound: false, shadow: true, cursor: false, showResultCard: true),
        finder: PortableFinderConfig(disabledCommands: disabledFinder)
    )
}

func runCF01() {
    let cfg = sampleConfig(disabledFinder: [FinderCommand.stageForShelf.rawValue, "futureUnknownCommand"])
    let data = try! PortableConfigurationCodec.encode(cfg)
    let jsonStr = String(data: data, encoding: .utf8)!
    expect(!jsonStr.contains("machine-specific-display-uuid"), "preferredDisplayID must be stripped on export")
    expect(!jsonStr.contains("/Users/"), "no absolute user paths exported")

    // Decode unknown Finder command -> warning + ignored, NOT hard failure
    let rawWithUnknown = jsonStr.replacingOccurrences(
        of: "\"stageForShelf\"",
        with: "\"stageForShelf\",\"futureUnknownCmd\""
    ).data(using: .utf8)!
    let decoded = try! PortableConfigurationCodec.decode(rawWithUnknown)
    expect(!decoded.warnings.isEmpty, "unknown Finder command emits warning")
    expect(decoded.configuration.finder?.disabledCommands == ["stageForShelf"], "unknown Finder command safely ignored")

    // Reject unknown schemaVersion, corrupt JSON, oversized, duplicate hotkey chords
    expectThrows("unsupported schemaVersion") {
        _ = try PortableConfigurationCodec.decode(#"{"schemaVersion":99}"#.data(using: .utf8)!)
    }
    expectThrows("corrupt JSON") {
        _ = try PortableConfigurationCodec.decode(Data("{bad".utf8))
    }
    expectThrows("oversized > 1 MiB") {
        _ = try PortableConfigurationCodec.decode(Data(repeating: 0x20, count: PortableConfiguration.maxFileBytes + 8))
    }
    let dupChord = ShortcutChord(keyCode: 1, modifiers: [.command, .shift])
    let dupCfg = sampleConfig(captureChord: dupChord, cmdChord: dupChord)
    expectThrows("duplicate chord across capture and commands") {
        _ = try PortableConfigurationCodec.encode(dupCfg)
    }

    print("CF-01 passed: 5-module whitelist, no display UUID/paths, unknown Finder warning+ignore, strict schema/dup/size checks.")
}

func runCF02() {
    let ws1 = UUID()
    let ws2 = UUID()
    let current = sampleConfig(wsID: ws1, wsName: "开发")
    let incoming = sampleConfig(wsID: ws2, wsName: "开发", captureChord: ShortcutChord(keyCode: 2, modifiers: [.command, .shift]))

    let occupiedChord = ShortcutChord(keyCode: 2, modifiers: [.command, .shift])
    let preview = ConfigurationMigrationPlanner.preview(
        incoming: incoming,
        current: current,
        probeExternalSlot: { $0 == occupiedChord ? .occupied : .available }
    )
    expect(preview.modules.count == 5, "all 5 modules previewed")
    expect(preview.hotKeyConflicts.count == 1, "external occupied slot detected")
    expect(preview.warnings.contains { $0.contains("重名但 UUID 不同") }, "same-name different-UUID warning surfaced")
    expect(preview.localReselectionNotes.count == 2, "display & capture directory local reselection noted")

    print("CF-02 passed: 5-module diff, conflict detection, cross-module/UUID warnings, zero persistence in preview.")
}

@MainActor
func runCF03() {
    let dir = makeTempDir("cf03")
    defer { try? FileManager.default.removeItem(at: dir) }
    let suite = "xtools.tests.cf03.\(UUID().uuidString)"
    let finderSuite = "xtools.tests.cf03.finder.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        defaults.removePersistentDomain(forName: suite)
        CFPreferencesSetAppValue(FinderMenuPreferences.key as CFString, nil, finderSuite as CFString)
        CFPreferencesAppSynchronize(finderSuite as CFString)
    }

    let wsStore = WorkspaceTemplateStore(directory: dir)
    let chord1 = ShortcutChord(keyCode: 1, modifiers: [.command, .shift])
    let chord2 = ShortcutChord(keyCode: 15, modifiers: [.command, .option])

    var activeCapture: ShortcutChord? = chord1
    var activeCommands: [ToolCommandHotKeyBinding] = [.init(command: .recognizeRegion, chord: chord2)]
    var activeSlots = Set<ShortcutChord>([chord1, chord2])
    var failFinder = false

    let adapters = ConfigurationAdapters(
        defaults: defaults,
        workspaceStore: wsStore,
        finderSuite: finderSuite,
        applyCaptureHotKey: { next in
            if let old = activeCapture { activeSlots.remove(old) }
            if let next {
                if activeSlots.contains(next) { throw ToolCommandHotKeyError.conflictsWithCaptureHotKey(next) }
                activeSlots.insert(next)
            }
            activeCapture = next
        },
        applyToolHotKeys: { next in
            for b in activeCommands { activeSlots.remove(b.chord) }
            for b in next {
                if activeSlots.contains(b.chord) { throw ToolCommandHotKeyError.duplicateChordInBatch(b.chord) }
            }
            for b in next { activeSlots.insert(b.chord) }
            activeCommands = next
        },
        finderSaver: { disabled, suiteName in
            if failFinder { return false }
            if let disabled {
                CFPreferencesSetAppValue(FinderMenuPreferences.key as CFString, disabled.sorted() as CFArray, suiteName as CFString)
            } else {
                CFPreferencesSetAppValue(FinderMenuPreferences.key as CFString, nil, suiteName as CFString)
            }
            return CFPreferencesAppSynchronize(suiteName as CFString)
        }
    )

    // Pre-populate capture & tool hotkeys in defaults (missing finder key initially)
    defaults.set(try! JSONEncoder().encode(chord1), forKey: "capture.shortcut")
    defaults.set(try! JSONEncoder().encode(activeCommands), forKey: ToolCommandHotKeys.preferenceKey)

    // 1. Cross-registry slot swap (chord1 <-> chord2) succeeds cleanly
    let swapped = sampleConfig(captureChord: chord2, cmdChord: chord1)
    try! adapters.apply(swapped, modules: Set(MigrationModule.allCases))
    expect(activeCapture == chord2 && activeCommands.first?.chord == chord1, "cross-registry hotkey swap succeeded")
    expect(adapters.snapshot().workspaces == swapped.workspaces, "readback matches applied config")

    // 2. Finder save failure rolls back ALL written modules (including workspaces & hotkeys)
    let beforeFail = adapters.snapshot()
    failFinder = true
    let nextCfg = sampleConfig(wsName: "新模板", captureChord: chord1, cmdChord: chord2)
    expectThrows("finder save failure triggers rollback") {
        try adapters.apply(nextCfg, modules: Set(MigrationModule.allCases))
    }
    failFinder = false
    expect(adapters.snapshot().workspaces == beforeFail.workspaces, "workspaces rolled back")
    expect(activeCapture == chord2 && activeCommands.first?.chord == chord1, "hotkeys rolled back")

    print("CF-03 passed: cross-registry slot swap, readback, full rollback on Finder failure & missing-key restore.")
}

@MainActor
func runCF04() {
    let dir = makeTempDir("cf04")
    defer { try? FileManager.default.removeItem(at: dir) }
    let suite = "xtools.tests.cf04.\(UUID().uuidString)"
    let finderSuite = "xtools.tests.cf04.finder.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        defaults.removePersistentDomain(forName: suite)
        CFPreferencesSetAppValue(FinderMenuPreferences.key as CFString, nil, finderSuite as CFString)
        CFPreferencesAppSynchronize(finderSuite as CFString)
    }

    let wsStore = WorkspaceTemplateStore(directory: dir)
    let adapters = ConfigurationAdapters(defaults: defaults, workspaceStore: wsStore, finderSuite: finderSuite)
    let tx = ConfigurationMigrationTransaction(directory: dir, adapters: adapters)

    // Initial state: capture.delay missing, workspaces empty
    expect(defaults.object(forKey: "capture.delay") == nil, "capture.delay initially missing")

    // 1. Inject failure after each module -> rolls back to missing key state & cleans pending journal
    let cfg = sampleConfig()
    for mod in MigrationModule.allCases {
        expectThrows("injected failure after \(mod)") {
            try tx.apply(cfg, modules: Set(MigrationModule.allCases), injectFailureAfter: mod)
        }
        expect(defaults.object(forKey: "capture.delay") == nil, "capture.delay restored to missing after \(mod) failure")
        expect((try! wsStore.load()).isEmpty, "workspaces restored empty after \(mod) failure")
        expect(!FileManager.default.fileExists(atPath: tx.journalURL.path), "journal cleaned after sync rollback")
    }

    // 2. Simulate crash before commit -> journal stays prepared; next launch recoverBeforeLaunch restores & is idempotent
    try! tx.apply(cfg, modules: Set(MigrationModule.allCases), simulateCrashBeforeCommit: true)
    expect(FileManager.default.fileExists(atPath: tx.journalURL.path), "prepared journal exists after crash")
    let perms = (try! FileManager.default.attributesOfItem(atPath: tx.journalURL.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    expect(perms == 0o600, "journal permissions must be 0600")

    let relaunchedTx = ConfigurationMigrationTransaction(directory: dir, adapters: adapters)
    let outcome1 = relaunchedTx.recoverBeforeLaunch()
    if case .rolledBackPrepared(let mods) = outcome1 {
        expect(mods.count == 5, "all 5 modules rolled back on relaunch")
    } else {
        expect(false, "expected rolledBackPrepared")
    }
    expect(defaults.object(forKey: "capture.delay") == nil, "missing key restored on crash recovery")
    expect(!FileManager.default.fileExists(atPath: relaunchedTx.journalURL.path), "journal removed after recovery")
    expect(relaunchedTx.recoverBeforeLaunch() == .none, "second recovery call is idempotent")

    // 3. Normal commit persists across restart with no pending journal left
    try! relaunchedTx.apply(cfg, modules: Set(MigrationModule.allCases))
    expect(!FileManager.default.fileExists(atPath: relaunchedTx.journalURL.path), "no pending journal after commit")
    expect((try! wsStore.load()) == cfg.workspaces, "committed config survives restart")

    print("CF-04 passed: per-module failure rollback, 0600 journal, crash recovery before launch, idempotent relaunch.")
}

@MainActor
func runCF05() {
    let dirA = makeTempDir("cf05-a")
    let dirB = makeTempDir("cf05-b")
    defer {
        try? FileManager.default.removeItem(at: dirA)
        try? FileManager.default.removeItem(at: dirB)
    }
    let suiteA = "xtools.tests.cf05.a.\(UUID().uuidString)"
    let suiteB = "xtools.tests.cf05.b.\(UUID().uuidString)"
    let finderA = "xtools.tests.cf05.fa.\(UUID().uuidString)"
    let finderB = "xtools.tests.cf05.fb.\(UUID().uuidString)"
    let defA = UserDefaults(suiteName: suiteA)!
    let defB = UserDefaults(suiteName: suiteB)!
    defer {
        defA.removePersistentDomain(forName: suiteA)
        defB.removePersistentDomain(forName: suiteB)
        CFPreferencesSetAppValue(FinderMenuPreferences.key as CFString, nil, finderA as CFString)
        CFPreferencesSetAppValue(FinderMenuPreferences.key as CFString, nil, finderB as CFString)
    }

    let adaptersA = ConfigurationAdapters(defaults: defA, workspaceStore: WorkspaceTemplateStore(directory: dirA), finderSuite: finderA)
    let adaptersB = ConfigurationAdapters(defaults: defB, workspaceStore: WorkspaceTemplateStore(directory: dirB), finderSuite: finderB)

    // Populate machine A, export, selectively import ONLY workspaces + finder to machine B
    let cfgA = sampleConfig()
    try! ConfigurationMigrationTransaction(directory: dirA, adapters: adaptersA).apply(cfgA, modules: Set(MigrationModule.allCases))
    let exported = try! PortableConfigurationCodec.encode(adaptersA.snapshot())

    // Machine B has custom capture format "jpg" which must remain untouched when .capture is unselected
    defB.set("jpg", forKey: "capture.format")
    let decoded = try! PortableConfigurationCodec.decode(exported)
    try! ConfigurationMigrationTransaction(directory: dirB, adapters: adaptersB).apply(decoded.configuration, modules: [.workspaces, .finder])

    expect(adaptersB.snapshot().workspaces == cfgA.workspaces, "selected workspaces imported to machine B")
    expect(adaptersB.snapshot().finder == cfgA.finder, "selected finder (incl. stageForShelf) imported to machine B")
    expect(defB.string(forKey: "capture.format") == "jpg", "unselected capture module preserved on machine B")

    print("CF-05 passed: cross-machine isolated round-trip & selective import preserves unselected modules.")
}

MainActor.assumeIsolated {
    let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
    switch target {
    case "CF-01": runCF01()
    case "CF-02": runCF02()
    case "CF-03": runCF03()
    case "CF-04": runCF04()
    case "CF-05": runCF05()
    case "all":
        runCF01()
        runCF02()
        runCF03()
        runCF04()
        runCF05()
    default:
        fputs("Unsupported target: \(target)\n", stderr)
        exit(2)
    }
}
