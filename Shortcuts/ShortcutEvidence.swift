import AppKit
import SwiftUI

enum ShortcutReviewTarget: Hashable {
    case gesture(UUID), screenshots, recording, actions, recognition, repeatArea, frontApp, menuBar, shelf, workspace(UUID?)

    var row: String {
        switch self {
        case .gesture(let id): "gesture.\(id)"
        case .screenshots: "capture.shortcut"
        case .recording: "recording.shortcut"
        case .actions: "actions.shortcut"
        case .recognition: "command.recognizeRegion"
        case .repeatArea: "command.repeatCapture"
        case .frontApp: "command.showFrontAppShortcuts"
        case .menuBar: "command.toggleMenuBar"
        case .shelf: "command.openShelf"
        case .workspace(let id): "command." + (id?.uuidString ?? "restoreWorkspace")
        }
    }

    var title: String {
        switch self {
        case .gesture: "手势"
        case .screenshots: "截图"
        case .recording: "录屏"
        case .actions: "快捷操作"
        case .recognition: "屏幕 OCR"
        case .repeatArea: "重复上次选区"
        case .frontApp: "当前应用速查"
        case .menuBar: "状态栏图标"
        case .shelf: "暂存架"
        case .workspace: "恢复工作区"
        }
    }
}

enum ShortcutOverlap: Equatable {
    case none, global, potentialConflict, contextual, sharedByForegroundApps

    init(_ rows: [ShortcutFact]) {
        let receivers = rows.filter { ![.gestureOutput, .vendorDefault, .declaration].contains($0.scope) }
        if receivers.contains(where: { $0.scope.global }) {
            self = receivers.count > 1 ? .potentialConflict : .global
        } else {
            let byApp = Dictionary(grouping: receivers.filter { $0.scope == .app }, by: \.owner)
            if byApp.values.contains(where: { Set($0.map(\.action)).count > 1 }) { self = .contextual }
            else if byApp.count > 1 { self = .sharedByForegroundApps }
            else { self = .none }
        }
    }
}


extension ShortcutFact {
    var usesSystemSettings: Bool {
        scope == .system || scope == .services || owner == "NSUserKeyEquivalents" || source == "用户设置 · 匹配菜单时生效"
    }

    var verificationStep: String {
        if usesSystemSettings && scope == .app {
            return "在系统设置的「键盘 → 键盘快捷键 → App 快捷键」核对菜单标题与应用范围；标题需要与实际菜单一致。"
        }
        switch scope {
        case .system:
            return "在系统设置的「键盘 → 键盘快捷键」核对这个动作及开关。"
        case .services:
            return "在「键盘 → 键盘快捷键 → 服务」核对服务。它还取决于前台应用及选区是否适用。"
        case .text:
            return "在使用 macOS 文本系统的可编辑区域核对光标行为。网页或代码编辑器可能实现自己的键位。"
        case .gestureOutput:
            return "打开 XTools 的触控板手势，核对动作和生效范围。这是手势发送的按键。"
        case .globalPreference, .vendorDefault:
            let ownID = Bundle.main.bundleIdentifier ?? "local.xtools.app"
            if owner == ownID || owner == "local.xtools.app" {
                return "在 XTools 的「\(localTarget?.title ?? "快捷键")」设置中核对绑定和注册状态。"
            }
            if ["com.tencent.xinwechat", "com.tencent.qq", "com.tencent.weworkmac"].contains(owner.lowercased()) {
                return "在该应用的「设置 → 快捷键」找到截屏动作，核对实际组合；保留设置窗口，再刷新本页。"
            }
            return "在该应用的快捷键设置中找到同名动作，核对实际组合与开关，再返回此页复测。"
        case .app, .declaration:
            return "在此应用的相应窗口或编辑位置核对菜单及快捷键设置。随包声明可能受平台、插件和上下文限制。"
        }
    }

    var evidenceLevel: String {
        switch scope {
        case .system: return "系统热键记录"
        case .services: return "服务菜单线索"
        case .text: return "文本系统绑定"
        case .gestureOutput: return "手势发送的组合键"
        case .vendorDefault: return "产品或历史参考，当前绑定待核验"
        case .declaration: return "随包声明，启用状态待核验"
        case .globalPreference: return "应用配置，实际注册者待核验"
        case .app: return source == "运行中菜单" ? "运行中的菜单项" : "菜单或编辑器绑定"
        }
    }
}

struct ShortcutEvidenceView: View {
    let fact: ShortcutFact
    let scope: ShortcutSearchScope
    let scanned: Date?
    let openLocalSettings: ((ShortcutReviewTarget) -> Void)?
    let refresh: () -> Void
    @Binding var measurement: HotKeyMeasurement?
    @Environment(\.dismiss) private var dismiss
    @State private var openError: String?

    private var appURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: fact.owner)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("核对快捷键").font(.title2.weight(.semibold))
                Spacer()
                Text(fact.chord.displayName).monospaced().font(.headline)
            }
            LabeledContent("动作", value: fact.name + " · " + fact.action)
            LabeledContent("证据", value: fact.evidenceLevel)
            LabeledContent("范围", value: scope.rawValue + " / " + fact.scope.rawValue)
            if let scanned { LabeledContent("索引时间", value: scanned.formatted(date: .omitted, time: .standard)) }
            Text(fact.source + (fact.path.isEmpty ? "" : " · " + fact.path))
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Divider()
            Text(fact.verificationStep).fixedSize(horizontal: false, vertical: true)
            HotKeyAvailabilityView(chord: fact.chord, measurement: $measurement)
            Divider()
            HStack {
                if fact.usesSystemSettings {
                    Button("打开键盘设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"),
                           !NSWorkspace.shared.open(url) { openError = "未能打开系统设置。" }
                    }
                } else if let target = fact.localTarget, let openLocalSettings {
                    Button("打开" + target.title + "设置") {
                        dismiss()
                        openLocalSettings(target)
                    }
                } else if let appURL {
                    Button("打开 " + fact.name) {
                        NSWorkspace.shared.openApplication(at: appURL, configuration: .init()) { _, error in
                            if let error { DispatchQueue.main.async { openError = error.localizedDescription } }
                        }
                    }
                }
                Button("重新读取此范围") { dismiss(); refresh() }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let openError { Text(openError).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(22).frame(width: 490)
    }
}
