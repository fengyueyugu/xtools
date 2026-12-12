import AppKit
import Combine

enum TrackpadGesture: Int, CaseIterable, Codable, Identifiable {
    case none = 0, leftTap, rightTap, fourDoubleTap, firstFourTap
    case threeTap, fiveTap
    case threeLeft, threeRight, threeUp, threeDown
    case fourLeft, fourRight, fourUp, fourDown
    case fiveLeft, fiveRight, fiveUp, fiveDown
    case twoTap, twoLeft, twoRight, twoUp, twoDown
    // Append only: raw values are persisted and shared with the C/Rust decoder.
    case twoDoubleTap = 24, threeDoubleTap, fiveDoubleTap

    var id: Self { self }
    static let selectable: [Self] = [.leftTap, .rightTap, .fourDoubleTap,
        .twoTap, .twoDoubleTap, .threeTap, .threeDoubleTap, .fiveTap, .fiveDoubleTap,
        .twoLeft, .twoRight, .twoUp, .twoDown,
        .threeLeft, .threeRight, .threeUp, .threeDown,
        .fourLeft, .fourRight, .fourUp, .fourDown,
        .fiveLeft, .fiveRight, .fiveUp, .fiveDown]

    var mask: UInt32 { rawValue >= 5 ? UInt32(1) << rawValue : 0 }
    static let previewMask = selectable.reduce(UInt32(0)) { $0 | $1.mask }

    var doubleTap: Self? {
        switch self {
        case .twoTap: .twoDoubleTap
        case .threeTap: .threeDoubleTap
        case .fiveTap: .fiveDoubleTap
        default: nil
        }
    }

    var singleTap: Self? {
        switch self {
        case .twoDoubleTap: .twoTap
        case .threeDoubleTap: .threeTap
        case .fiveDoubleTap: .fiveTap
        default: nil
        }
    }

    var label: String {
        switch self {
        case .none: "等待手势"
        case .firstFourTap: "四指轻点 · 第一下"
        case .leftTap: "双指 · 左侧轻点"
        case .rightTap: "双指 · 右侧轻点"
        case .fourDoubleTap: "四指轻点双击"
        case .twoDoubleTap: "双指轻点双击"
        case .threeDoubleTap: "三指轻点双击"
        case .fiveDoubleTap: "五指轻点双击"
        case .twoTap: "双指轻点"
        case .threeTap: "三指轻点"
        case .fiveTap: "五指轻点"
        case .twoLeft: "双指左扫"
        case .twoRight: "双指右扫"
        case .twoUp: "双指上扫"
        case .twoDown: "双指下扫"
        case .threeLeft: "三指左扫"
        case .threeRight: "三指右扫"
        case .threeUp: "三指上扫"
        case .threeDown: "三指下扫"
        case .fourLeft: "四指左扫"
        case .fourRight: "四指右扫"
        case .fourUp: "四指上扫"
        case .fourDown: "四指下扫"
        case .fiveLeft: "五指左扫"
        case .fiveRight: "五指右扫"
        case .fiveUp: "五指上扫"
        case .fiveDown: "五指下扫"
        }
    }
}

enum GestureScope: Hashable, Codable {
    case allApps
    case browsers
    case application(id: String, name: String)

    static let browserIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.beta",
        "com.google.Chrome.canary", "org.chromium.Chromium", "com.microsoft.edgemac", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition", "com.brave.Browser", "com.vivaldi.Vivaldi", "company.thebrowser.Browser"
    ]

    var label: String {
        switch self {
        case .allApps: "所有应用"
        case .browsers: "常用浏览器"
        case .application(_, let name): name
        }
    }

    var identifier: String {
        switch self {
        case .allApps: "*"
        case .browsers: "browser:*"
        case .application(let id, _): id
        }
    }

    func priority(for bundle: String) -> Int? {
        switch self {
        case .allApps: 0
        case .browsers: Self.browserIDs.contains(bundle) ? 1 : nil
        case .application(let id, _): id == bundle ? 2 : nil
        }
    }
}

/// Presets are stored as ordinary physical-key chords, so existing rules and older readers keep working.
enum GestureShortcutPreset: String, CaseIterable, Identifiable {
    case copy, paste, cut, selectAll, undo, redo
    case newWindow, newTab, closeWindow, reopenTab, save, printDocument
    case find, findNext, findPrevious, addressBar, reload
    case minimize, fullScreen
    case pastePlain, bold, italic, underline, duplicate, saveAs, openDocument, preferences
    case goBack, goForward, zoomIn, zoomOut, resetZoom, downloads, hideApp, nextWindow

    enum Group: String, CaseIterable { case edit = "文本编辑", document = "窗口与文稿", navigation = "查找与导航" }
    var id: Self { self }

    var specification: (group: Group, name: String, key: UInt16, flags: NSEvent.ModifierFlags) {
        switch self {
        case .copy: (.edit, "复制", 8, .command)
        case .paste: (.edit, "粘贴", 9, .command)
        case .cut: (.edit, "剪切", 7, .command)
        case .selectAll: (.edit, "全选", 0, .command)
        case .undo: (.edit, "撤销", 6, .command)
        case .redo: (.edit, "重做", 6, [.command, .shift])
        case .newWindow: (.document, "新建窗口或文稿", 45, .command)
        case .newTab: (.document, "新建标签页", 17, .command)
        case .closeWindow: (.document, "关闭窗口或标签页", 13, .command)
        case .reopenTab: (.document, "重新打开关闭的标签页", 17, [.command, .shift])
        case .save: (.document, "保存", 1, .command)
        case .printDocument: (.document, "打印", 35, .command)
        case .find: (.navigation, "查找", 3, .command)
        case .findNext: (.navigation, "查找下一个", 5, .command)
        case .findPrevious: (.navigation, "查找上一个", 5, [.command, .shift])
        case .addressBar: (.navigation, "定位地址栏", 37, .command)
        case .reload: (.navigation, "刷新", 15, .command)
        case .minimize: (.document, "最小化窗口", 46, .command)
        case .fullScreen: (.document, "切换全屏", 3, [.control, .command])
        case .pastePlain: (.edit, "粘贴并匹配样式", 9, [.option, .shift, .command])
        case .bold: (.edit, "加粗", 11, .command)
        case .italic: (.edit, "斜体", 34, .command)
        case .underline: (.edit, "下划线", 32, .command)
        case .duplicate: (.document, "复制副本", 2, .command)
        case .saveAs: (.document, "另存为", 1, [.command, .shift])
        case .openDocument: (.document, "打开文件", 31, .command)
        case .preferences: (.document, "应用设置", 43, .command)
        case .hideApp: (.document, "隐藏当前应用", 4, .command)
        case .nextWindow: (.document, "切换同一应用的窗口", 50, .command)
        case .goBack: (.navigation, "后退", 33, .command)
        case .goForward: (.navigation, "前进", 30, .command)
        case .zoomIn: (.navigation, "放大", 24, .command)
        case .zoomOut: (.navigation, "缩小", 27, .command)
        case .resetZoom: (.navigation, "实际大小", 29, .command)
        case .downloads: (.navigation, "浏览器下载列表", 38, [.command, .shift])
        }
    }

    var chord: ShortcutChord { ShortcutChord(keyCode: specification.key, modifiers: specification.flags) }
    var label: String { specification.name + "  " + chord.displayName }
}

struct GestureAdoptionRequest: Equatable, Identifiable {
    let id = UUID()
    let trigger: TrackpadGesture
    let scope: GestureScope
}

enum XToolsCommandKind: String, Codable, CaseIterable, Hashable, Sendable {
    case recognizeRegion
    case repeatCapture
    case restoreWorkspace
    case showFrontAppShortcuts
    case toggleMenuBar
    case captureArea, scrollCapture, toggleRecording, openShelf, quickActions
}

struct XToolsCommand: Hashable, Codable, Sendable {
    let kind: XToolsCommandKind
    let workspaceID: UUID?

    init(kind: XToolsCommandKind, workspaceID: UUID? = nil) {
        self.kind = kind
        self.workspaceID = workspaceID
    }

    static let recognizeRegion = XToolsCommand(kind: .recognizeRegion)
    static let repeatCapture = XToolsCommand(kind: .repeatCapture)
    static let showFrontAppShortcuts = XToolsCommand(kind: .showFrontAppShortcuts)
    static let toggleMenuBar = XToolsCommand(kind: .toggleMenuBar)
    static func restoreWorkspace(_ id: UUID) -> XToolsCommand {
        XToolsCommand(kind: .restoreWorkspace, workspaceID: id)
    }

    var isValid: Bool {
        switch kind {
        case .restoreWorkspace:
            return workspaceID != nil
        case .recognizeRegion, .repeatCapture, .showFrontAppShortcuts, .toggleMenuBar,
             .captureArea, .scrollCapture, .toggleRecording, .openShelf, .quickActions:
            return workspaceID == nil
        }
    }

    var label: String {
        switch kind {
        case .recognizeRegion: return "框选取字 (OCR)"
        case .repeatCapture: return "重复上次截图"
        case .restoreWorkspace: return "恢复工作区"
        case .showFrontAppShortcuts: return "当前应用快捷键速查"
        case .toggleMenuBar: return "展开或收起状态栏图标"
        case .captureArea: return "框选截图"
        case .scrollCapture: return "滚动长截图"
        case .toggleRecording: return "开始或停止录屏"
        case .openShelf: return "打开暂存架"
        case .quickActions: return "呼出快捷操作"
        }
    }
}

enum GestureBindingAction: Hashable, Codable {
    case chord(ShortcutChord)
    case previousTab
    case nextTab
    case ignore
    case toolCommand(XToolsCommand)

    var label: String {
        switch self {
        case .ignore: "忽略此手势"
        case .chord(let value):
            GestureShortcutPreset.allCases.first { $0.chord == value }?.label ?? value.displayName
        case .previousTab: "上一个标签页"
        case .nextTab: "下一个标签页"
        case .toolCommand(let command): command.label
        }
    }

    func shortcut(for bundle: String) -> ShortcutChord? {
        switch self {
        case .ignore, .toolCommand: return nil
        case .chord(let shortcut):
            return shortcut.isUsable ? shortcut : nil
        case .previousTab, .nextTab:
            guard GestureScope.browserIDs.contains(bundle) else { return nil }
            let next = self == .nextTab
            if bundle.hasPrefix("com.apple.Safari") {
                return ShortcutChord(keyCode: 48, modifiers: next ? [.control] : [.control, .shift])
            }
            return ShortcutChord(keyCode: next ? 124 : 123, modifiers: [.command, .option])
        }
    }
}

struct GestureBinding: Codable, Identifiable, Hashable {
    let id: UUID
    var trigger: TrackpadGesture
    var scope: GestureScope
    var action: GestureBindingAction
    var enabled: Bool

    init(id: UUID = UUID(), trigger: TrackpadGesture, scope: GestureScope, action: GestureBindingAction, enabled: Bool = true) {
        self.id = id
        self.trigger = trigger
        self.scope = scope
        self.action = action
        self.enabled = enabled
    }

    var isValid: Bool {
        guard trigger != .none, trigger != .firstFourTap else { return false }
        if case .application(let id, let name) = scope, id.isEmpty || name.isEmpty { return false }
        if case .ignore = action {
            if case .application = scope { return true }
            return false
        }
        if case .chord(let value) = action { return value.isUsable }
        if case .toolCommand(let command) = action { return command.isValid }
        return scope == .browsers || GestureScope.browserIDs.contains(scope.identifier)
    }
}

/// Rules are read and edited on the main thread. GestureActions receives an immutable resolved rule.
final class GestureBindingStore: ObservableObject {
    static let shared = GestureBindingStore()
    static let preferenceKey = "gestures.bindings.v3"
    private static let previousV2Key = "gestures.bindings.v2"
    private static let previousKey = "gestures.bindings.v1"
    @Published private(set) var bindings: [GestureBinding]
    @Published private(set) var loadIssue: String?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = defaults.data(forKey: Self.preferenceKey)
            ?? defaults.data(forKey: Self.previousV2Key)
            ?? defaults.data(forKey: Self.previousKey)
        if let data = raw {
            if let list = try? JSONDecoder().decode([GestureBinding].self, from: data),
               Self.isValidList(list) {
                bindings = list
            } else {
                bindings = []
                loadIssue = "规则数据无法读取。保存新规则时会备份原配置。"
            }
        } else {
            bindings = [
                GestureBinding(trigger: .leftTap, scope: .browsers, action: .previousTab),
                GestureBinding(trigger: .rightTap, scope: .browsers, action: .nextTab),
                GestureBinding(trigger: .fourDoubleTap, scope: .allApps, action: .chord(ShortcutChord(keyCode: 13, modifiers: [.command])))
            ]
        }
    }

    static func isValidList(_ list: [GestureBinding]) -> Bool {
        list.allSatisfy(\.isValid)
            && Set(list.map(\.id)).count == list.count
            && Set(list.map { "\($0.trigger.rawValue):\($0.scope.identifier)" }).count == list.count
    }

    @discardableResult
    func replaceAll(validating next: [GestureBinding]) -> Bool {
        guard Self.isValidList(next) else { return false }
        return persist(next)
    }

    var extraMask: UInt32 { bindings.filter { $0.enabled && ($0.action != .ignore || $0.trigger.singleTap != nil) }.reduce(UInt32(0)) { $0 | $1.trigger.mask } }

    func rule(for trigger: TrackpadGesture, bundle: String) -> GestureBinding? {
        var best: GestureBinding?
        var bestPriority = -1
        for binding in bindings where binding.enabled && binding.trigger == trigger {
            if let priority = binding.scope.priority(for: bundle), priority > bestPriority {
                best = binding
                bestPriority = priority
            }
        }
        return best
    }

    func exactBinding(for trigger: TrackpadGesture, scope: GestureScope) -> GestureBinding? {
        bindings.first { $0.trigger == trigger && $0.scope.identifier == scope.identifier }
    }

    func previewRule(for trigger: TrackpadGesture, scope: GestureScope) -> GestureBinding? {
        if case .application(let bundle, _) = scope { return rule(for: trigger, bundle: bundle) }
        if let exact = exactBinding(for: trigger, scope: scope), exact.enabled { return exact }
        if scope == .browsers, let inherited = exactBinding(for: trigger, scope: .allApps), inherited.enabled { return inherited }
        return nil
    }

    func issue(for candidate: GestureBinding) -> String? {
        if candidate.action == .ignore, !candidate.isValid { return "请选择要排除的具体应用。" }
        if !candidate.isValid { return "请选择有效的手势、应用和快捷键。" }
        if bindings.contains(where: { $0.id != candidate.id && $0.trigger == candidate.trigger && $0.scope.identifier == candidate.scope.identifier }) {
            return "此范围已有相同手势，可直接编辑已有规则。"
        }
        return nil
    }

    @discardableResult func save(_ binding: GestureBinding) -> Bool {
        guard issue(for: binding) == nil else { return false }
        var next = bindings
        if let index = next.firstIndex(where: { $0.id == binding.id }) { next[index] = binding }
        else { next.append(binding) }
        return persist(next)
    }

    func remove(_ id: UUID) { _ = persist(bindings.filter { $0.id != id }) }

    private func persist(_ next: [GestureBinding]) -> Bool {
        guard let data = try? JSONEncoder().encode(next) else { return false }
        if loadIssue != nil, let original = defaults.data(forKey: Self.preferenceKey) ?? defaults.data(forKey: Self.previousKey) {
            defaults.set(original, forKey: Self.preferenceKey + ".recovery")
            loadIssue = nil
        }
        defaults.set(data, forKey: Self.preferenceKey)
        bindings = next
        return true
    }
}
