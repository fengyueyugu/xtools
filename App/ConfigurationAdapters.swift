import Foundation

struct StoredPreferenceBox: Codable, Equatable, Sendable {
    let existed: Bool
    let data: Data?
    let boolValue: Bool?
    let intValue: Int?
    let stringValue: String?
    let stringArrayValue: [String]?

    static func missing() -> StoredPreferenceBox {
        StoredPreferenceBox(existed: false, data: nil, boolValue: nil, intValue: nil, stringValue: nil, stringArrayValue: nil)
    }
}

struct ConfigurationBackupSnapshot: Codable, Equatable, Sendable {
    var workspaces: [WorkspaceTemplate]?
    var gesturesEnabled: StoredPreferenceBox?
    var gesturesBindings: StoredPreferenceBox?
    var captureHotKey: StoredPreferenceBox?
    var toolCommandHotKeys: StoredPreferenceBox?
    var captureMode: StoredPreferenceBox?
    var captureFormat: StoredPreferenceBox?
    var captureDelay: StoredPreferenceBox?
    var captureClipboard: StoredPreferenceBox?
    var captureSound: StoredPreferenceBox?
    var captureShadow: StoredPreferenceBox?
    var captureCursor: StoredPreferenceBox?
    var captureShowResultCard: StoredPreferenceBox?
    var finderDisabledCommands: StoredPreferenceBox?
}

enum ConfigurationAdapterError: LocalizedError, Equatable {
    case readbackMismatch(String)
    case hotKeyApplyFailed(String)
    case finderSaveFailed
    case workspaceSaveFailed(String)

    var errorDescription: String? {
        switch self {
        case .readbackMismatch(let detail): return "配置回读校验不一致：\(detail)"
        case .hotKeyApplyFailed(let detail): return "热键协调失败：\(detail)"
        case .finderSaveFailed: return "Finder 菜单偏好写入失败。"
        case .workspaceSaveFailed(let detail): return "工作区保存失败：\(detail)"
        }
    }
}

@MainActor
final class ConfigurationAdapters {
    let defaults: UserDefaults
    let workspaceStore: WorkspaceTemplateStore
    let finderSuite: String
    let applyCaptureHotKey: (ShortcutChord?) throws -> Void
    let applyToolHotKeys: ([ToolCommandHotKeyBinding]) throws -> Void
    let finderSaver: (Set<String>?, String) -> Bool
    let onDidApply: (() -> Void)?

    init(
        defaults: UserDefaults = .standard,
        workspaceStore: WorkspaceTemplateStore = WorkspaceTemplateStore(),
        finderSuite: String = FinderMenuPreferences.suite,
        applyCaptureHotKey: @escaping (ShortcutChord?) throws -> Void = { _ in },
        applyToolHotKeys: @escaping ([ToolCommandHotKeyBinding]) throws -> Void = { _ in },
        finderSaver: @escaping (Set<String>?, String) -> Bool = { disabled, suite in
            if let disabled {
                CFPreferencesSetAppValue(FinderMenuPreferences.key as CFString, disabled.sorted() as CFArray, suite as CFString)
            } else {
                CFPreferencesSetAppValue(FinderMenuPreferences.key as CFString, nil, suite as CFString)
            }
            return CFPreferencesAppSynchronize(suite as CFString)
        },
        onDidApply: (() -> Void)? = nil
    ) {
        self.defaults = defaults
        self.workspaceStore = workspaceStore
        self.finderSuite = finderSuite
        self.applyCaptureHotKey = applyCaptureHotKey
        self.applyToolHotKeys = applyToolHotKeys
        self.finderSaver = finderSaver
        self.onDidApply = onDidApply
    }

    func snapshot() -> PortableConfiguration {
        let workspaces = (try? workspaceStore.load()) ?? []
        let gestureStore = GestureBindingStore(defaults: defaults)
        let gesturesEnabled = defaults.bool(forKey: "gestures.enabled")
        let captureChord: ShortcutChord? = defaults.data(forKey: "capture.shortcut")
            .flatMap { try? JSONDecoder().decode(ShortcutChord.self, from: $0) }
        let toolCommands: [ToolCommandHotKeyBinding] = defaults.data(forKey: ToolCommandHotKeys.preferenceKey)
            .flatMap { try? JSONDecoder().decode([ToolCommandHotKeyBinding].self, from: $0) } ?? []

        let capture = PortableCaptureConfig(
            mode: defaults.string(forKey: "capture.mode") ?? CaptureMode.area.rawValue,
            format: defaults.string(forKey: "capture.format") ?? "png",
            delay: defaults.integer(forKey: "capture.delay"),
            clipboard: defaults.bool(forKey: "capture.clipboard"),
            sound: defaults.bool(forKey: "capture.sound"),
            shadow: (defaults.object(forKey: "capture.shadow") as? Bool) ?? true,
            cursor: defaults.bool(forKey: "capture.cursor"),
            showResultCard: (defaults.object(forKey: "capture.showResultCard") as? Bool) ?? true
        )
        let finderDisabled = FinderMenuPreferences.refresh(suite: finderSuite).sorted()

        return PortableConfiguration(
            workspaces: workspaces,
            gestures: PortableGesturesConfig(enabled: gesturesEnabled, bindings: gestureStore.bindings),
            hotkeys: PortableHotKeysConfig(capture: captureChord, commands: toolCommands),
            capture: capture,
            finder: PortableFinderConfig(disabledCommands: finderDisabled)
        )
    }

    func captureBackup(for modules: Set<MigrationModule>) -> ConfigurationBackupSnapshot {
        var backup = ConfigurationBackupSnapshot()
        if modules.contains(.workspaces) {
            backup.workspaces = (try? workspaceStore.load()) ?? []
        }
        if modules.contains(.gestures) {
            backup.gesturesEnabled = readBoolBox("gestures.enabled")
            backup.gesturesBindings = readDataBox(GestureBindingStore.preferenceKey)
        }
        if modules.contains(.hotkeys) {
            backup.captureHotKey = readDataBox("capture.shortcut")
            backup.toolCommandHotKeys = readDataBox(ToolCommandHotKeys.preferenceKey)
        }
        if modules.contains(.capture) {
            backup.captureMode = readStringBox("capture.mode")
            backup.captureFormat = readStringBox("capture.format")
            backup.captureDelay = readIntBox("capture.delay")
            backup.captureClipboard = readBoolBox("capture.clipboard")
            backup.captureSound = readBoolBox("capture.sound")
            backup.captureShadow = readBoolBox("capture.shadow")
            backup.captureCursor = readBoolBox("capture.cursor")
            backup.captureShowResultCard = readBoolBox("capture.showResultCard")
        }
        if modules.contains(.finder) {
            let raw = CFPreferencesCopyAppValue(FinderMenuPreferences.key as CFString, finderSuite as CFString) as? [String]
            backup.finderDisabledCommands = raw.map {
                StoredPreferenceBox(existed: true, data: nil, boolValue: nil, intValue: nil, stringValue: nil, stringArrayValue: $0)
            } ?? .missing()
        }
        return backup
    }

    func apply(
        _ config: PortableConfiguration,
        modules: Set<MigrationModule>,
        injectFailureAfter: MigrationModule? = nil
    ) throws {
        let backup = captureBackup(for: modules)
        do {
            if modules.contains(.workspaces), let ws = config.workspaces {
                do {
                    // Portable files omit screen IDs. An existing template on
                    // this Mac can retain its own display preference by UUID.
                    let local = backup.workspaces ?? []
                    let restored = ws.map { entry in
                        WorkspaceTemplate(id: entry.id, name: entry.name, apps: entry.apps, layout: entry.layout,
                            preferredDisplayID: local.first { $0.id == entry.id }?.preferredDisplayID)
                    }
                    try workspaceStore.replaceAll(restored)
                    let readback = try workspaceStore.load()
                    guard readback == restored else { throw ConfigurationAdapterError.readbackMismatch("workspaces") }
                } catch let err as ConfigurationAdapterError {
                    throw err
                } catch {
                    throw ConfigurationAdapterError.workspaceSaveFailed(error.localizedDescription)
                }
                if injectFailureAfter == .workspaces { throw ConfigurationAdapterError.workspaceSaveFailed("injected failure") }
            }

            if modules.contains(.gestures), let g = config.gestures {
                let store = GestureBindingStore(defaults: defaults)
                guard store.replaceAll(validating: g.bindings) else {
                    throw ConfigurationAdapterError.readbackMismatch("gestures.bindings")
                }
                defaults.set(g.enabled, forKey: "gestures.enabled")
                let reloaded = GestureBindingStore(defaults: defaults)
                guard reloaded.bindings == g.bindings, defaults.bool(forKey: "gestures.enabled") == g.enabled else {
                    throw ConfigurationAdapterError.readbackMismatch("gestures")
                }
                if injectFailureAfter == .gestures { throw ConfigurationAdapterError.readbackMismatch("injected failure") }
            }

            if modules.contains(.hotkeys), let hk = config.hotkeys {
                let oldCapture: ShortcutChord? = backup.captureHotKey?.data.flatMap { try? JSONDecoder().decode(ShortcutChord.self, from: $0) }
                let oldCommands: [ToolCommandHotKeyBinding] = backup.toolCommandHotKeys?.data.flatMap { try? JSONDecoder().decode([ToolCommandHotKeyBinding].self, from: $0) } ?? []

                // Coordinate cross-registry swap: if incoming capture chord is currently held by toolCommands (or vice versa), release first
                let oldToolChords = Set(oldCommands.map(\.chord))
                let newToolChords = Set(hk.commands.map(\.chord))
                let swappedCapture = hk.capture.map { oldToolChords.contains($0) } ?? false
                let swappedTool = oldCapture.map { newToolChords.contains($0) } ?? false

                do {
                    if swappedCapture { try applyToolHotKeys([]) }
                    if swappedTool { try applyCaptureHotKey(nil) }
                    try applyCaptureHotKey(hk.capture)
                    try applyToolHotKeys(hk.commands)
                } catch {
                    // Best-effort restore both registries
                    try? applyToolHotKeys([])
                    try? applyCaptureHotKey(oldCapture)
                    try? applyToolHotKeys(oldCommands)
                    throw ConfigurationAdapterError.hotKeyApplyFailed(error.localizedDescription)
                }

                if let cap = hk.capture, let data = try? JSONEncoder().encode(cap) {
                    defaults.set(data, forKey: "capture.shortcut")
                } else {
                    defaults.removeObject(forKey: "capture.shortcut")
                }
                if hk.commands.isEmpty {
                    defaults.removeObject(forKey: ToolCommandHotKeys.preferenceKey)
                } else if let data = try? JSONEncoder().encode(hk.commands) {
                    defaults.set(data, forKey: ToolCommandHotKeys.preferenceKey)
                }
                if injectFailureAfter == .hotkeys { throw ConfigurationAdapterError.hotKeyApplyFailed("injected failure") }
            }

            if modules.contains(.capture), let cap = config.capture {
                defaults.set(cap.mode, forKey: "capture.mode")
                defaults.set(cap.format, forKey: "capture.format")
                defaults.set(cap.delay, forKey: "capture.delay")
                defaults.set(cap.clipboard, forKey: "capture.clipboard")
                defaults.set(cap.sound, forKey: "capture.sound")
                defaults.set(cap.shadow, forKey: "capture.shadow")
                defaults.set(cap.cursor, forKey: "capture.cursor")
                defaults.set(cap.showResultCard, forKey: "capture.showResultCard")
                guard defaults.string(forKey: "capture.mode") == cap.mode,
                      defaults.string(forKey: "capture.format") == cap.format,
                      defaults.integer(forKey: "capture.delay") == cap.delay else {
                    throw ConfigurationAdapterError.readbackMismatch("capture")
                }
                if injectFailureAfter == .capture { throw ConfigurationAdapterError.readbackMismatch("injected failure") }
            }

            if modules.contains(.finder), let finder = config.finder {
                let targetSet = Set(finder.disabledCommands)
                guard finderSaver(targetSet, finderSuite) else {
                    throw ConfigurationAdapterError.finderSaveFailed
                }
                let readback = FinderMenuPreferences.refresh(suite: finderSuite)
                guard readback == targetSet else {
                    throw ConfigurationAdapterError.readbackMismatch("finder")
                }
                if injectFailureAfter == .finder { throw ConfigurationAdapterError.finderSaveFailed }
            }

            onDidApply?()
        } catch {
            try? restore(backup: backup)
            throw error
        }
    }

    func restore(backup: ConfigurationBackupSnapshot) throws {
        if let ws = backup.workspaces {
            try workspaceStore.replaceAll(ws)
        }
        if let box = backup.gesturesEnabled { restoreBoolBox(box, key: "gestures.enabled") }
        if let box = backup.gesturesBindings { restoreDataBox(box, key: GestureBindingStore.preferenceKey) }
        if backup.captureHotKey != nil || backup.toolCommandHotKeys != nil {
            // Release both registries first so swapped chords can be restored cleanly without self-collision
            try? applyToolHotKeys([])
            try? applyCaptureHotKey(nil)
        }
        if let box = backup.captureHotKey {
            restoreDataBox(box, key: "capture.shortcut")
            let chord = box.data.flatMap { try? JSONDecoder().decode(ShortcutChord.self, from: $0) }
            try? applyCaptureHotKey(chord)
        }
        if let box = backup.toolCommandHotKeys {
            restoreDataBox(box, key: ToolCommandHotKeys.preferenceKey)
            let cmds = box.data.flatMap { try? JSONDecoder().decode([ToolCommandHotKeyBinding].self, from: $0) } ?? []
            try? applyToolHotKeys(cmds)
        }
        if let box = backup.captureMode { restoreStringBox(box, key: "capture.mode") }
        if let box = backup.captureFormat { restoreStringBox(box, key: "capture.format") }
        if let box = backup.captureDelay { restoreIntBox(box, key: "capture.delay") }
        if let box = backup.captureClipboard { restoreBoolBox(box, key: "capture.clipboard") }
        if let box = backup.captureSound { restoreBoolBox(box, key: "capture.sound") }
        if let box = backup.captureShadow { restoreBoolBox(box, key: "capture.shadow") }
        if let box = backup.captureCursor { restoreBoolBox(box, key: "capture.cursor") }
        if let box = backup.captureShowResultCard { restoreBoolBox(box, key: "capture.showResultCard") }
        if let box = backup.finderDisabledCommands {
            let restoreSet = box.existed ? Set(box.stringArrayValue ?? []) : nil
            _ = finderSaver(restoreSet, finderSuite)
        }
        onDidApply?()
    }

    private func readBoolBox(_ key: String) -> StoredPreferenceBox {
        guard defaults.object(forKey: key) != nil else { return .missing() }
        return StoredPreferenceBox(existed: true, data: nil, boolValue: defaults.bool(forKey: key), intValue: nil, stringValue: nil, stringArrayValue: nil)
    }

    private func readIntBox(_ key: String) -> StoredPreferenceBox {
        guard defaults.object(forKey: key) != nil else { return .missing() }
        return StoredPreferenceBox(existed: true, data: nil, boolValue: nil, intValue: defaults.integer(forKey: key), stringValue: nil, stringArrayValue: nil)
    }

    private func readStringBox(_ key: String) -> StoredPreferenceBox {
        guard let v = defaults.string(forKey: key) else { return .missing() }
        return StoredPreferenceBox(existed: true, data: nil, boolValue: nil, intValue: nil, stringValue: v, stringArrayValue: nil)
    }

    private func readDataBox(_ key: String) -> StoredPreferenceBox {
        guard let v = defaults.data(forKey: key) else { return .missing() }
        return StoredPreferenceBox(existed: true, data: v, boolValue: nil, intValue: nil, stringValue: nil, stringArrayValue: nil)
    }

    private func restoreBoolBox(_ box: StoredPreferenceBox, key: String) {
        if box.existed, let v = box.boolValue { defaults.set(v, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    private func restoreIntBox(_ box: StoredPreferenceBox, key: String) {
        if box.existed, let v = box.intValue { defaults.set(v, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    private func restoreStringBox(_ box: StoredPreferenceBox, key: String) {
        if box.existed, let v = box.stringValue { defaults.set(v, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    private func restoreDataBox(_ box: StoredPreferenceBox, key: String) {
        if box.existed, let v = box.data { defaults.set(v, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}
