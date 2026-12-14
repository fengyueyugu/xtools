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
            Text("导出当前显示器组合的窗口分组、工作区模板、触控板手势、全局快捷键、截图选项和 Finder 右键菜单。")
                .font(.callout).foregroundStyle(.secondary)
            Text("分组按屏幕名称和桌面序号匹配。导出不含窗口标题、屏幕 UUID、系统授权、暂存架文件、截图保存路径、菜单栏布局、划词偏好和在线更新开关。")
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
                    if let groups = currentPreview.incoming.windowGroups, !groups.isEmpty {
                        Toggle("恢复窗口汇聚分组（\(groups.count) 组）", isOn: Binding(
                            get: { preview?.restoreWindowGroups ?? false },
                            set: { preview?.restoreWindowGroups = $0 }
                        ))
                        ForEach(groups, id: \.number) { group in
                            let desktop = group.desktopIndex.map { "桌面 \($0 + 1)" } ?? "当前桌面"
                            Text("分组 \(group.number) · \(group.displayName) · \(desktop) · \(group.apps.count) 个应用")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("文件没有窗口分组，现有分组会保留。").font(.caption).foregroundStyle(.secondary)
                    }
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
                            .disabled(currentPreview.selectedModules.isEmpty && !currentPreview.restoreWindowGroups)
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

    private static func exportFileName(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMddHHmmss"
        return "xtools-config-\(formatter.string(from: date)).json"
    }

    private func exportConfiguration() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.exportFileName()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var snapshot = makeAdapters().snapshot()
            let groups = try model.windowGather.portableGroups()
            snapshot.windowGroups = groups.isEmpty ? nil : groups
            let data = try PortableConfigurationCodec.encode(snapshot)
            try data.write(to: url, options: .atomic)
            statusMessage = "已导出 \(groups.count) 个窗口分组和 \(snapshot.workspaces?.count ?? 0) 个工作区模板到 \(url.lastPathComponent)。"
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
            let restore = try currentPreview.restoreWindowGroups
                ? model.windowGather.prepareGroupImport(currentPreview.incoming.windowGroups ?? []) : nil
            if !currentPreview.selectedModules.isEmpty {
                try tx.apply(currentPreview.incoming, modules: currentPreview.selectedModules)
            }
            restore?.apply()
            preview = nil
            let settings = currentPreview.selectedModules.isEmpty ? "" : "已应用 \(currentPreview.selectedModules.count) 项设置。"
            statusMessage = settings + (restore?.summary ?? "")
            isError = false
        } catch {
            statusMessage = "配置未能应用。\(error.localizedDescription)"
            isError = true
        }
    }
}
