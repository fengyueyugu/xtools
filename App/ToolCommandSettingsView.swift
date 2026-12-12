import SwiftUI

/// A single hotkey row for one XTools built-in command. Each feature page embeds the rows it owns,
/// so hotkeys live next to the feature they trigger instead of in a shared catch-all list.
struct ToolCommandHotKeyRow: View {
    @ObservedObject var hotKeys: ToolCommandHotKeys
    let title: String
    var caption: String? = nil
    var symbol: String? = nil
    let command: XToolsCommand
    @State private var error: String?

    private var current: ShortcutChord? {
        hotKeys.bindings.first(where: { $0.command == command })?.chord
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(title: title, caption: caption, symbol: symbol) {
                HStack(spacing: 6) {
                    ShortcutRecorder(chord: Binding(get: { current }, set: { update($0) }))
                        .frame(width: 170)
                    if current != nil {
                        Button("清除") { update(nil) }.controlSize(.small)
                    }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .padding(.horizontal, 16).padding(.bottom, 6)
            }
        }.shortcutDestination(ShortcutReviewTarget.command(command).row)
    }

    private func update(_ chord: ShortcutChord?) {
        var next = hotKeys.bindings.filter { $0.command != command }
        if let chord { next.append(ToolCommandHotKeyBinding(command: command, chord: chord)) }
        do {
            try hotKeys.replace(next)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Hotkeys for restoring saved workspace templates. Shown on the window-gather page that owns templates.
struct WorkspaceHotKeysCard: View {
    @ObservedObject var hotKeys: ToolCommandHotKeys
    @ObservedObject var windowGather: WindowGatherController

    var body: some View {
        if !windowGather.workspaceTemplates.isEmpty {
            SettingsCard(title: "工作区快捷键", caption: "为常用工作区模板绑定全局快捷键，按下后打开恢复预览。") {
                ForEach(Array(windowGather.workspaceTemplates.enumerated()), id: \.element.id) { index, template in
                    if index > 0 { SettingsDivider() }
                    ToolCommandHotKeyRow(hotKeys: hotKeys, title: template.name, symbol: "rectangle.3.group",
                                         command: .restoreWorkspace(template.id))
                }
            }
        }
    }
}
