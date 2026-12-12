import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ConfigurationMigrationView: View {
    @ObservedObject var model: ToolModel
    @State private var preview: MigrationPreview?
    @State private var statusMessage: String?
    @State private var isError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("配置导出与迁移预览").font(.headline)
            Text("导出与导入包含 5 类可携带设置：项目工作区模板、触控板手势、全局快捷键、截图选项与 Finder 右键菜单（含「放到暂存架」）。")
                .font(.callout).foregroundStyle(.secondary)
            Text("不包含项：菜单栏图标布局、划词复制偏好、在线更新开关、截图保存目录绝对路径、屏幕 UUID 与系统授权。")
                .font(.caption).foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button("导出配置…") { exportConfiguration() }
                    .workbenchActionButton(primary: true)
                Button("选择配置并预览导入…") { importConfigurationPreview() }
                    .workbenchActionButton()
            }

            if let statusMessage {
                Label(statusMessage, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(isError ? Color.orange : Color.green)
            }

            if let currentPreview = preview {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("迁移差异预览").font(.subheadline.weight(.semibold))
                    ForEach(Array(currentPreview.modules.enumerated()), id: \.element.id) { idx, mod in
                        Toggle(isOn: Binding(
                            get: { preview?.modules[idx].selected ?? false },
                            set: { preview?.modules[idx].selected = $0 }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mod.module.title).font(.callout.weight(.medium))
                                Text("当前：\(mod.oldSummary) → 导入：\(mod.newSummary)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !currentPreview.hotKeyConflicts.isEmpty {
                        Text("检测到 \(currentPreview.hotKeyConflicts.count) 项热键占用冲突，应用前请核对。").font(.caption).foregroundStyle(.orange)
                    }
                    ForEach(currentPreview.warnings, id: \.self) { warn in
                        Text("注意：\(warn)").font(.caption).foregroundStyle(.orange)
                    }
                    ForEach(currentPreview.localReselectionNotes, id: \.self) { note in
                        Text("提示：\(note)").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button("取消") { preview = nil }
                            .workbenchActionButton()
                        Button("确认应用所选模块") { applyPreview() }
                            .workbenchActionButton(primary: true)
                            .disabled(currentPreview.selectedModules.isEmpty)
                    }
                }
                .padding(12)
                .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(16)
        .modifier(WorkbenchSurface())
    }

    private func makeAdapters() -> ConfigurationAdapters {
        ConfigurationAdapters(
            applyCaptureHotKey: { chord in
                model.screenshots.setHotKey(chord)
            },
            applyToolHotKeys: { bindings in
                try model.toolCommandHotKeys.replace(bindings)
            },
            onDidApply: {
                model.windowGather.reloadWorkspaceTemplates()
                model.refresh()
            }
        )
    }

    private func exportConfiguration() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "xtools-config.xtools-config.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let snapshot = makeAdapters().snapshot()
            let data = try PortableConfigurationCodec.encode(snapshot)
            try data.write(to: url, options: .atomic)
            statusMessage = "已导出可携带配置到 \(url.lastPathComponent)。"
            isError = false
        } catch {
            statusMessage = error.localizedDescription
            isError = true
        }
    }

    private func importConfigurationPreview() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try PortableConfigurationCodec.decode(data)
            let current = makeAdapters().snapshot()
            preview = ConfigurationMigrationPlanner.preview(
                incoming: decoded.configuration,
                current: current,
                warnings: decoded.warnings,
                probeExternalSlot: { CarbonSlot.inspect($0) }
            )
            statusMessage = nil
            isError = false
        } catch {
            statusMessage = error.localizedDescription
            isError = true
        }
    }

    private func applyPreview() {
        guard let currentPreview = preview else { return }
        model.isMigratingConfiguration = true
        defer { model.isMigratingConfiguration = false }
        let tx = ConfigurationMigrationTransaction(adapters: makeAdapters())
        do {
            try tx.apply(currentPreview.incoming, modules: currentPreview.selectedModules)
            preview = nil
            statusMessage = "已成功应用 \(currentPreview.selectedModules.count) 个配置模块。"
            isError = false
        } catch {
            statusMessage = "配置应用失败并已自动回滚：\(error.localizedDescription)"
            isError = true
        }
    }
}
