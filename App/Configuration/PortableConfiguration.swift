import Foundation

enum PortableConfigurationError: LocalizedError, Equatable {
    case fileTooLarge(limitBytes: Int)
    case unsupportedSchemaVersion(Int)
    case invalidJSON(String)
    case invalidWorkspace(String)
    case invalidWindowGroup(String)
    case invalidGestureBinding(String)
    case duplicateHotKeyChord(ShortcutChord)
    case invalidHotKeyCommand
    case invalidCaptureOption(String)

    var errorDescription: String? {
        switch self {
        case .fileTooLarge(let limit):
            return "配置文件超过大小上限（\(limit) 字节）。"
        case .unsupportedSchemaVersion(let version):
            return "不支持的配置版本：v\(version)。"
        case .invalidJSON(let detail):
            return "配置文件无法解析：\(detail)"
        case .invalidWorkspace(let detail):
            return "工作区配置无效：\(detail)"
        case .invalidWindowGroup(let detail):
            return "窗口汇聚分组无效。\(detail)"
        case .invalidGestureBinding(let detail):
            return "手势配置无效：\(detail)"
        case .duplicateHotKeyChord(let chord):
            return "热键配置中组合键 \(chord.displayName) 重复。"
        case .invalidHotKeyCommand:
            return "热键动作配置无效。"
        case .invalidCaptureOption(let detail):
            return "截图选项无效：\(detail)"
        }
    }
}

struct PortableGesturesConfig: Codable, Equatable, Sendable {
    let enabled: Bool
    let bindings: [GestureBinding]
}

struct PortableHotKeysConfig: Codable, Equatable, Sendable {
    let capture: ShortcutChord?
    let commands: [ToolCommandHotKeyBinding]
}

struct PortableCaptureConfig: Codable, Equatable, Sendable {
    let mode: String
    let format: String
    let delay: Int
    let clipboard: Bool
    let sound: Bool
    let shadow: Bool
    let cursor: Bool
    let showResultCard: Bool
}

struct PortableFinderConfig: Codable, Equatable, Sendable {
    let disabledCommands: [String]
}

// Portable grouping hints only. Local screen/Space IDs, PIDs and window titles
// are resolved on the destination Mac and never belong in the export.
struct PortableWindowGroup: Codable, Equatable, Sendable {
    struct App: Codable, Equatable, Sendable {
        let bundleID: String?
        let executableName: String?
        let name: String
        let regionIndex: Int
        var windowFrame: WorkspaceNormalizedRect? = nil
    }

    let number: Int
    let displayName: String
    let desktopIndex: Int?
    let layout: WorkspaceLayoutSpec
    let apps: [App]
    let activeIndex: Int?

    fileprivate func validate() throws {
        func validName(_ value: String) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                value.rangeOfCharacter(from: .controlCharacters) == nil &&
                !value.contains("/") && !value.contains("\\") && value != "." && value != ".."
        }
        guard number > 0, number < Int.max, validName(displayName), UUID(uuidString: displayName) == nil,
              desktopIndex.map({ (0..<Int.max).contains($0) }) ?? true,
              !apps.isEmpty, activeIndex.map(apps.indices.contains) ?? true else {
            throw PortableConfigurationError.invalidWindowGroup("请检查分组编号、显示器、桌面序号及当前应用。")
        }
        for app in apps {
            guard validName(app.name), (app.bundleID == nil) != (app.executableName == nil),
                  let identity = app.bundleID ?? app.executableName, validName(identity),
                  app.windowFrame?.isValid != false,
                  (0..<layout.preset.regionCount).contains(app.regionIndex) else {
                throw PortableConfigurationError.invalidWindowGroup("分组 \(number) 的应用标识或分区无效。")
            }
        }
        let dividers = [0.0] + layout.columns + [1.0]
        guard layout.columns.count == layout.preset.expectedColumnDividerCount,
              zip(dividers, dividers.dropFirst()).allSatisfy({ $0 < $1 }),
              layout.row > 0, layout.row < 1, layout.normalizedFrame?.isValid != false else {
            throw PortableConfigurationError.invalidWindowGroup("分组 \(number) 的窗口布局无效。")
        }
    }
}

struct PortableConfiguration: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let maxFileBytes = 1_048_576

    let schemaVersion: Int
    var workspaces: [WorkspaceTemplate]?
    var windowGroups: [PortableWindowGroup]?
    var gestures: PortableGesturesConfig?
    var hotkeys: PortableHotKeysConfig?
    var capture: PortableCaptureConfig?
    var finder: PortableFinderConfig?

    init(
        schemaVersion: Int = PortableConfiguration.currentSchemaVersion,
        workspaces: [WorkspaceTemplate]? = nil,
        windowGroups: [PortableWindowGroup]? = nil,
        gestures: PortableGesturesConfig? = nil,
        hotkeys: PortableHotKeysConfig? = nil,
        capture: PortableCaptureConfig? = nil,
        finder: PortableFinderConfig? = nil
    ) {
        self.schemaVersion = schemaVersion
        // Strip machine-specific preferredDisplayID on export
        self.workspaces = workspaces?.map { tpl in
            WorkspaceTemplate(
                id: tpl.id,
                name: tpl.name,
                apps: tpl.apps,
                layout: tpl.layout,
                preferredDisplayID: nil
            )
        }
        self.windowGroups = windowGroups
        self.gestures = gestures
        self.hotkeys = hotkeys
        self.capture = capture
        self.finder = finder
    }
}

struct PortableConfigurationDecodeResult: Equatable, Sendable {
    let configuration: PortableConfiguration
    let warnings: [String]
}

enum PortableConfigurationCodec {
    private static let validCaptureModes: Set<String> = Set(CaptureMode.allCases.map(\.rawValue))
    private static let validCaptureFormats: Set<String> = ["png", "jpg", "tiff"]
    private static let knownFinderCommands: Set<String> = Set(FinderCommand.allCases.map(\.rawValue))

    static func encode(_ config: PortableConfiguration) throws -> Data {
        let sanitized = PortableConfiguration(
            schemaVersion: PortableConfiguration.currentSchemaVersion,
            workspaces: config.workspaces,
            windowGroups: config.windowGroups,
            gestures: config.gestures,
            hotkeys: config.hotkeys,
            capture: config.capture,
            finder: config.finder
        )
        _ = try validateAndNormalize(sanitized)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sanitized)
        guard data.count <= PortableConfiguration.maxFileBytes else {
            throw PortableConfigurationError.fileTooLarge(limitBytes: PortableConfiguration.maxFileBytes)
        }
        return data
    }

    static func decode(_ data: Data) throws -> PortableConfigurationDecodeResult {
        guard data.count <= PortableConfiguration.maxFileBytes else {
            throw PortableConfigurationError.fileTooLarge(limitBytes: PortableConfiguration.maxFileBytes)
        }
        let raw: PortableConfiguration
        do {
            raw = try JSONDecoder().decode(PortableConfiguration.self, from: data)
        } catch {
            throw PortableConfigurationError.invalidJSON(error.localizedDescription)
        }
        guard raw.schemaVersion == PortableConfiguration.currentSchemaVersion else {
            throw PortableConfigurationError.unsupportedSchemaVersion(raw.schemaVersion)
        }
        return try validateAndNormalize(raw)
    }

    private static func validateAndNormalize(_ config: PortableConfiguration) throws -> PortableConfigurationDecodeResult {
        var warnings: [String] = []
        var normalized = config

        if let workspaces = config.workspaces {
            do {
                try WorkspaceTemplateStore.validate(workspaces)
            } catch {
                throw PortableConfigurationError.invalidWorkspace(error.localizedDescription)
            }
            normalized.workspaces = workspaces.map {
                WorkspaceTemplate(id: $0.id, name: $0.name, apps: $0.apps, layout: $0.layout, preferredDisplayID: nil)
            }
        }

        if let groups = config.windowGroups {
            var numbers = Set<Int>()
            for group in groups {
                try group.validate()
                guard numbers.insert(group.number).inserted else {
                    throw PortableConfigurationError.invalidWindowGroup("分组编号 \(group.number) 重复。")
                }
            }
        }

        if let gestures = config.gestures {
            guard GestureBindingStore.isValidList(gestures.bindings) else {
                throw PortableConfigurationError.invalidGestureBinding("包含非法手势规则或重复绑定。")
            }
        }

        if let hotkeys = config.hotkeys {
            var seen = Set<ShortcutChord>()
            if let cap = hotkeys.capture {
                guard cap.isUsable, !cap.modifiers.intersection([.control, .option, .command]).isEmpty else {
                    throw PortableConfigurationError.invalidHotKeyCommand
                }
                seen.insert(cap)
            }
            for item in hotkeys.commands {
                guard item.command.isValid, item.chord.isUsable,
                      !item.chord.modifiers.intersection([.control, .option, .command]).isEmpty else {
                    throw PortableConfigurationError.invalidHotKeyCommand
                }
                guard seen.insert(item.chord).inserted else {
                    throw PortableConfigurationError.duplicateHotKeyChord(item.chord)
                }
            }
        }

        if let capture = config.capture {
            guard validCaptureModes.contains(capture.mode) else {
                throw PortableConfigurationError.invalidCaptureOption("未知截图模式：\(capture.mode)")
            }
            guard validCaptureFormats.contains(capture.format) else {
                throw PortableConfigurationError.invalidCaptureOption("未知图像格式：\(capture.format)")
            }
            guard (0...10).contains(capture.delay) else {
                throw PortableConfigurationError.invalidCaptureOption("延迟秒数超出 0...10 范围：\(capture.delay)")
            }
        }

        if let finder = config.finder {
            var kept: [String] = []
            var unknown: [String] = []
            for rawCmd in finder.disabledCommands {
                if knownFinderCommands.contains(rawCmd) {
                    if !kept.contains(rawCmd) { kept.append(rawCmd) }
                } else {
                    unknown.append(rawCmd)
                }
            }
            if !unknown.isEmpty {
                warnings.append("忽略未识别的 Finder 命令：\(unknown.joined(separator: ", "))")
            }
            normalized.finder = PortableFinderConfig(disabledCommands: kept.sorted())
        }

        return PortableConfigurationDecodeResult(configuration: normalized, warnings: warnings)
    }
}
