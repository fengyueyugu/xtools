import AppKit
import Carbon
import Foundation

enum ToolCommandSource: String, Equatable, Sendable {
    case gesture
    case hotkey
    case menu
}

struct ToolCommandContext: Equatable, Sendable {
    let source: ToolCommandSource
    let generation: UInt64
    let isPreviewMode: Bool
    let isFrontmostValid: Bool
    let isSecureInputEnabled: Bool
    let isRecordingShortcut: Bool

    init(
        source: ToolCommandSource,
        generation: UInt64 = 0,
        isPreviewMode: Bool = false,
        isFrontmostValid: Bool = true,
        isSecureInputEnabled: Bool = IsSecureEventInputEnabled(),
        isRecordingShortcut: Bool = false
    ) {
        self.source = source
        self.generation = generation
        self.isPreviewMode = isPreviewMode
        self.isFrontmostValid = isFrontmostValid
        self.isSecureInputEnabled = isSecureInputEnabled
        self.isRecordingShortcut = isRecordingShortcut
    }
}

enum ToolCommandOutcome: Equatable, Sendable {
    case dispatched(String)
    case blocked(String)
    case busy(String)
    case unauthorized(String)
    case missingTemplate(UUID)
}

@MainActor
final class ToolCommandDispatcher {
    var currentGeneration: UInt64 = 0
    var onRecognizeRegion: (() -> ToolCommandOutcome)?
    var onRepeatCapture: (() -> ToolCommandOutcome)?
    var onRestoreWorkspace: ((UUID) -> ToolCommandOutcome)?
    var onShowFrontAppShortcuts: (() -> ToolCommandOutcome)?
    var onToggleMenuBar: (() -> ToolCommandOutcome)?
    var onQuickTool: ((XToolsCommandKind) -> ToolCommandOutcome)?

    @discardableResult
    func dispatch(_ command: XToolsCommand, context: ToolCommandContext) -> ToolCommandOutcome {
        guard command.isValid else {
            return .blocked("无效的内置动作配置。")
        }
        if context.source != .menu {
            if context.isPreviewMode {
                return .blocked("当前处于手势测试模式，未执行内置动作。")
            }
            if context.isRecordingShortcut {
                return .blocked("当前正在录入快捷键，未执行内置动作。")
            }
            if context.isSecureInputEnabled {
                return .blocked("系统处于安全输入状态，已暂停触发。")
            }
            if context.source == .gesture && !context.isFrontmostValid {
                return .blocked("前台焦点已变化，本次手势动作已取消。")
            }
            if context.generation != 0 && context.generation != currentGeneration {
                return .blocked("动作代次已过期，已丢弃。")
            }
        }

        switch command.kind {
        case .recognizeRegion:
            return onRecognizeRegion?() ?? .blocked("取字模块尚未就绪。")
        case .repeatCapture:
            return onRepeatCapture?() ?? .blocked("截图模块尚未就绪。")
        case .restoreWorkspace:
            guard let id = command.workspaceID else { return .blocked("未指定工作区模板。") }
            return onRestoreWorkspace?(id) ?? .missingTemplate(id)
        case .showFrontAppShortcuts:
            return onShowFrontAppShortcuts?() ?? .blocked("快捷键速查模块尚未就绪。")
        case .toggleMenuBar:
            return onToggleMenuBar?() ?? .blocked("菜单栏面板尚未就绪。")
        case .captureArea, .scrollCapture, .toggleRecording, .openShelf, .quickActions:
            return onQuickTool?(command.kind) ?? .blocked("工具尚未就绪。")
        }
    }
}
