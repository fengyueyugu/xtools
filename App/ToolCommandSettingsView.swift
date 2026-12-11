import SwiftUI

struct ToolCommandSettingsView: View {
    @ObservedObject var hotKeys: ToolCommandHotKeys
    @ObservedObject var windowGather: WindowGatherController
    @State private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("XTools 快捷动作热键").font(.headline)
            Text("全局热键默认为空，由用户按需绑定。与截图热键或其他应用冲突时会保留原有绑定。")
                .font(.callout)
                .foregroundStyle(.secondary)

            if let error = feedback ?? hotKeys.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            commandRow(title: "框选取字 (OCR)", command: .recognizeRegion)
            commandRow(title: "重复上次截图", command: .repeatCapture)
            commandRow(title: "当前应用快捷键速查", command: .showFrontAppShortcuts)

            if !windowGather.workspaceTemplates.isEmpty {
                Divider()
                Text("恢复工作区模板").font(.subheadline.weight(.semibold))
                ForEach(windowGather.workspaceTemplates) { template in
                    commandRow(title: "恢复「\(template.name)」", command: .restoreWorkspace(template.id))
                }
            }
        }
        .padding(16)
        .modifier(WorkbenchSurface())
    }

    private func commandRow(title: String, command: XToolsCommand) -> some View {
        let currentChord = hotKeys.bindings.first(where: { $0.command == command })?.chord
        return HStack(spacing: 12) {
            Text(title).font(.callout)
            Spacer()
            ShortcutRecorder(chord: Binding(
                get: { currentChord },
                set: { newChord in
                    var next = hotKeys.bindings.filter { $0.command != command }
                    if let newChord {
                        next.append(ToolCommandHotKeyBinding(command: command, chord: newChord))
                    }
                    do {
                        try hotKeys.replace(next)
                        feedback = nil
                    } catch {
                        feedback = error.localizedDescription
                    }
                }
            ))
            .frame(width: 170, height: 27)
        }
    }
}
