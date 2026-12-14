import Foundation

enum MigrationModule: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case workspaces
    case gestures
    case hotkeys
    case capture
    case finder

    var id: String { rawValue }

    var title: String {
        switch self {
        case .workspaces: return "项目工作区模板"
        case .gestures: return "触控板手势"
        case .hotkeys: return "全局快捷键"
        case .capture: return "截图选项"
        case .finder: return "Finder 右键菜单"
        }
    }
}

enum HotKeyConflictResolution: Equatable, Sendable {
    case keepCurrent
    case clearIncoming
    case replaceWith(ShortcutChord)
}

struct HotKeyConflictItem: Identifiable, Equatable, Sendable {
    var id: String { "\(targetLabel)|\(incomingChord.displayName)" }
    let targetLabel: String
    let incomingChord: ShortcutChord
    let reason: String
    var resolution: HotKeyConflictResolution = .keepCurrent
}

struct ModuleDiffSummary: Identifiable, Equatable, Sendable {
    var id: MigrationModule { module }
    let module: MigrationModule
    let oldSummary: String
    let newSummary: String
    var selected: Bool
}

struct MigrationPreview: Equatable, Sendable {
    let incoming: PortableConfiguration
    var modules: [ModuleDiffSummary]
    var hotKeyConflicts: [HotKeyConflictItem]
    let warnings: [String]
    let localReselectionNotes: [String]
    // Runtime groups are associated after the persistent settings transaction.
    var restoreWindowGroups = false

    var selectedModules: Set<MigrationModule> {
        Set(modules.filter(\.selected).map(\.module))
    }
}

enum ConfigurationMigrationPlanner {
    static func preview(
        incoming: PortableConfiguration,
        current: PortableConfiguration,
        warnings: [String] = [],
        probeExternalSlot: (ShortcutChord) -> CarbonSlot = { _ in .available }
    ) -> MigrationPreview {
        var diffs: [ModuleDiffSummary] = []
        var conflicts: [HotKeyConflictItem] = []
        var allWarnings = warnings
        var notes: [String] = []
        let restoreWindowGroups = incoming.windowGroups?.isEmpty == false
        if restoreWindowGroups {
            notes.append("窗口汇聚只重新关联已运行的应用，不会启动应用。无法恢复时保留原分组。")
        }

        var targetWSIDs = Set((current.workspaces ?? []).map(\.id))
        if let nextWS = incoming.workspaces {
            let curWS = current.workspaces ?? []
            let curIDs = Set(curWS.map(\.id))
            let curNames = Set(curWS.map { $0.name.lowercased() })
            for tpl in nextWS where !curIDs.contains(tpl.id) && curNames.contains(tpl.name.lowercased()) {
                allWarnings.append("工作区「\(tpl.name)」与本机模板重名但 UUID 不同，应用前建议重命名或保留本机。")
            }
            if nextWS.isEmpty, !curWS.isEmpty {
                allWarnings.append("导入文件中的工作区模板为空，默认保留本机模板。勾选该项会清空本机模板。")
            }
            if !nextWS.isEmpty { targetWSIDs = Set(nextWS.map(\.id)) }
            diffs.append(ModuleDiffSummary(
                module: .workspaces,
                oldSummary: "\(curWS.count) 个本机模板",
                newSummary: "\(nextWS.count) 个待导入模板（屏幕将按本机自动选择）",
                selected: !nextWS.isEmpty
            ))
            if !nextWS.isEmpty { notes.append("工作区目标显示器将按目标机当前屏幕自动选择。") }
        }

        if let nextGestures = incoming.gestures {
            let curGestures = current.gestures
            for rule in nextGestures.bindings {
                if case .toolCommand(let cmd) = rule.action, let wsID = cmd.workspaceID, !targetWSIDs.contains(wsID) {
                    allWarnings.append("手势「\(rule.trigger.label)」引用了目标配置中不存在的工作区 UUID。")
                }
            }
            diffs.append(ModuleDiffSummary(
                module: .gestures,
                oldSummary: curGestures.map { "\($0.enabled ? "已启用" : "已关闭") · \($0.bindings.count) 条规则" } ?? "默认配置",
                newSummary: "\(nextGestures.enabled ? "已启用" : "已关闭") · \(nextGestures.bindings.count) 条规则",
                selected: true
            ))
        }

        if let nextHK = incoming.hotkeys {
            let curHK = current.hotkeys
            var ownCurrentChords = Set<ShortcutChord>()
            if let cap = curHK?.capture { ownCurrentChords.insert(cap) }
            for item in curHK?.commands ?? [] { ownCurrentChords.insert(item.chord) }

            if let cap = nextHK.capture, !ownCurrentChords.contains(cap) {
                let slot = probeExternalSlot(cap)
                if slot == .occupied {
                    conflicts.append(HotKeyConflictItem(
                        targetLabel: "启动截图",
                        incomingChord: cap,
                        reason: "系统槽位已被外部应用占用（归属未知）"
                    ))
                }
            }
            for item in nextHK.commands {
                if let wsID = item.command.workspaceID, !targetWSIDs.contains(wsID) {
                    allWarnings.append("热键「\(item.chord.displayName)」引用了不存在的工作区 UUID。")
                }
                if !ownCurrentChords.contains(item.chord) {
                    let slot = probeExternalSlot(item.chord)
                    if slot == .occupied {
                        conflicts.append(HotKeyConflictItem(
                            targetLabel: item.command.label,
                            incomingChord: item.chord,
                            reason: "系统槽位已被外部应用占用（归属未知）"
                        ))
                    }
                }
            }
            diffs.append(ModuleDiffSummary(
                module: .hotkeys,
                oldSummary: "截图 \(curHK?.capture?.displayName ?? "未设") · 动作 \(curHK?.commands.count ?? 0) 项",
                newSummary: "截图 \(nextHK.capture?.displayName ?? "未设") · 动作 \(nextHK.commands.count) 项",
                selected: true
            ))
        }

        if let nextCap = incoming.capture {
            let curCap = current.capture
            diffs.append(ModuleDiffSummary(
                module: .capture,
                oldSummary: curCap.map { "\($0.mode) / \($0.format.uppercased())" } ?? "默认截图设置",
                newSummary: "\(nextCap.mode) / \(nextCap.format.uppercased())（保存目录保留本机选择）",
                selected: true
            ))
            notes.append("截图保存目录继续使用本机当前目录，不会导入原机绝对路径。")
        }

        if let nextFinder = incoming.finder {
            let curFinder = current.finder
            diffs.append(ModuleDiffSummary(
                module: .finder,
                oldSummary: "隐藏 \(curFinder?.disabledCommands.count ?? 0) 项菜单",
                newSummary: "隐藏 \(nextFinder.disabledCommands.count) 项菜单",
                selected: true
            ))
        }

        return MigrationPreview(
            incoming: incoming,
            modules: diffs,
            hotKeyConflicts: conflicts,
            warnings: allWarnings,
            localReselectionNotes: notes,
            restoreWindowGroups: restoreWindowGroups
        )
    }
}
