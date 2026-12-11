import SwiftUI

struct OCRSettingsView: View {
    @ObservedObject var tool: ScreenshotTool
    @ObservedObject var hotKeys: ToolCommandHotKeys
    var inspect: ((ShortcutChord?) -> Void)? = nil
    @State private var hotKeyError: String?

    private var ocrBinding: ToolCommandHotKeyBinding? {
        hotKeys.bindings.first { $0.command == .recognizeRegion }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Card 1: Quick Launch
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 42, height: 42)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("框选屏幕区域并识别文字")
                            .font(.headline)
                        Text("使用本机 Apple Vision 离线引擎识别中英文，框选后立即弹出可编辑文本框。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    Button(action: tool.captureTextArea) {
                        Label("开始框选取字 (OCR)", systemImage: "text.viewfinder")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(tool.busy)

                    if tool.busy {
                        Button("取消", action: tool.cancel)
                    }
                    if tool.recent != nil {
                        Button {
                            if let recent = tool.recent {
                                tool.recognizeResult(recent)
                            }
                        } label: {
                            Label("识别上次截图", systemImage: "doc.text.viewfinder")
                        }
                        .disabled(tool.busy)
                    }
                }

                if !tool.status.isEmpty {
                    Text(tool.status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if tool.needsPermission {
                    HStack(spacing: 10) {
                        Button("申请屏幕录制权限", action: tool.requestScreenPermission)
                        Button("系统设置", action: tool.openScreenSettings)
                    }
                }
            }
            .padding(16)
            .modifier(WorkbenchSurface())

            // Card 2: Dedicated Global Hotkey
            VStack(alignment: .leading, spacing: 12) {
                Text("全局 OCR 快捷键")
                    .font(.headline)
                Text("设置后，在任意应用内按下快捷键即可直接框选取字，无需切回 XTools。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Text("框选取字 (OCR)")
                        .font(.body.weight(.medium))
                    Spacer()
                    ShortcutRecorder(
                        chord: Binding(
                            get: { ocrBinding?.chord },
                            set: { newChord in
                                var next = hotKeys.bindings.filter { $0.command != .recognizeRegion }
                                if let newChord {
                                    next.append(ToolCommandHotKeyBinding(command: .recognizeRegion, chord: newChord))
                                }
                                do {
                                    try hotKeys.replace(next)
                                    hotKeyError = nil
                                } catch {
                                    hotKeyError = error.localizedDescription
                                }
                            }
                        )
                    )
                    .frame(width: 170)

                    if ocrBinding != nil {
                        Button("清除") {
                            let next = hotKeys.bindings.filter { $0.command != .recognizeRegion }
                            do {
                                try hotKeys.replace(next)
                                hotKeyError = nil
                            } catch {
                                hotKeyError = error.localizedDescription
                            }
                        }
                        .controlSize(.small)
                    }
                }

                if let err = hotKeyError ?? hotKeys.lastError {
                    HStack {
                        Text(err).font(.callout).foregroundStyle(.orange)
                        if let chord = ocrBinding?.chord, let inspect {
                            Button("查询冲突") { inspect(chord) }
                        }
                    }
                }
            }
            .padding(16)
            .modifier(WorkbenchSurface())

            // Card 3: Workflow Tips
            VStack(alignment: .leading, spacing: 8) {
                Text("使用说明")
                    .font(.headline)
                Label("支持跨显示器选区与简体中文、英文混合识别，全部在本机完成，不上传云端。", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(.secondary)
                Label("框选释放鼠标后立即弹出文本框；识别完成后可直接修改文字，按 ↩ 一键复制并返回原应用。", systemImage: "keyboard")
                    .font(.callout).foregroundStyle(.secondary)
                Label("也可在截图结果卡中点击「识别文字」对任意已有截图执行 OCR。", systemImage: "sparkles.rectangle.stack")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(16)
            .modifier(WorkbenchSurface())
        }
    }
}
