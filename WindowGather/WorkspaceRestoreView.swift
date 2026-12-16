import AppKit
import SwiftUI

struct WorkspaceRestoreView: View {
    @ObservedObject var controller: WindowGatherController
    @State private var pendingDeleteTemplate: WorkspaceTemplate?
    @State private var deleteImpactDescriptions: [String] = []
    @State private var renamingTemplate: WorkspaceTemplate?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("工作区模板").font(.headline)
                Spacer()
                if !controller.workspaceTemplates.isEmpty {
                    Text("\(controller.workspaceTemplates.count) 个已保存")
                        .font(.caption).workbenchSecondaryText()
                }
            }

            if controller.undoBatch != nil {
                HStack {
                    Text("30 秒内可撤销位置调整，手动移动过的窗口会跳过。").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("撤销移动") { Task { await controller.undoWorkspaceMove() } }
                        .disabled(controller.isBusy)
                }
            }
            if let error = controller.workspaceError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            Text("分组中的应用退出后，重新打开会回到原桌面和分区。换屏时按显示器组合切换分组，只关联原桌面上的窗口。")
                .font(.caption).workbenchSecondaryText()
            if controller.waitingGroupCount > 0 {
                HStack {
                    Text("有 \(controller.waitingGroupCount) 个分组等待应用或桌面就绪。").font(.caption)
                    Spacer()
                    Button("重新关联") { controller.reconnectWaitingGroups() }
                        .workbenchActionButton().controlSize(.small).disabled(controller.isBusy)
                }
            }

            if controller.workspaceTemplates.isEmpty {
                Text("在已汇聚的分组卡片点击「保存为工作区」，重启后可一键恢复布局与窗口位置。")
                    .font(.callout)
                    .workbenchSecondaryText()
            } else {
                ForEach(controller.workspaceTemplates) { template in
                    templateRow(template)
                }
            }

            if let preview = controller.activeWorkspacePreview {
                Divider()
                restorePreviewCard(preview).disabled(controller.isBusy)
            }

            if let receipt = controller.lastWorkspaceReceipt {
                Divider()
                restoreReceiptCard(receipt)
            }
        }
        .padding(16)
        .modifier(WorkbenchSurface())
        .sheet(item: $renamingTemplate) { template in
            WorkspaceRenameSheet(controller: controller, template: template)
        }
        .alert("删除工作区模板？", isPresented: Binding(
            get: { pendingDeleteTemplate != nil },
            set: { if !$0 { pendingDeleteTemplate = nil } }
        )) {
            Button("取消", role: .cancel) { pendingDeleteTemplate = nil }
            Button("删除", role: .destructive) {
                if let target = pendingDeleteTemplate {
                    try? controller.deleteWorkspaceTemplate(target.id)
                }
                pendingDeleteTemplate = nil
            }
        } message: {
            if deleteImpactDescriptions.isEmpty {
                Text("删除后无法再通过该模板恢复窗口布局。")
            } else {
                Text("以下快捷动作绑定了此模板，删除后需在设置中重新绑定：\n" + deleteImpactDescriptions.joined(separator: "\n"))
            }
        }
    }

    private func templateRow(_ template: WorkspaceTemplate) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(template.name).font(.callout.weight(.semibold))
                Text("\(template.apps.count) 个应用 · \(template.layout.mode.gatherMode.rawValue) · \(template.layout.preset.gatherPreset.rawValue)")
                    .font(.caption).workbenchSecondaryText()
            }
            Spacer()
            Button("预览恢复") {
                _ = controller.showWorkspacePreview(id: template.id)
            }
            .workbenchActionButton(primary: true)
            .controlSize(.small)
            .disabled(controller.isBusy)

            Button("重命名") { renamingTemplate = template }
                .workbenchActionButton()
                .controlSize(.small)
                .disabled(controller.isBusy)
                .accessibilityLabel("重命名工作区" + template.name)

            Button(role: .destructive) {
                deleteImpactDescriptions = controller.affectedBindingsForWorkspace?(template.id) ?? []
                pendingDeleteTemplate = template
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("删除工作区模板")
        }
        .padding(10)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
    }

    private func change(plan: UUID, item: String, update: (inout WorkspaceAppPlanItem) -> Void) {
        guard !controller.isBusy, var active = controller.activeWorkspacePreview,
              active.id == plan, let index = active.items.firstIndex(where: { $0.id == item }) else { return }
        update(&active.items[index])
        controller.activeWorkspacePreview = active
    }

    private func restorePreviewCard(_ plan: WorkspaceRestorePlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("恢复预览：\(plan.template.name)").font(.callout.weight(.semibold))
                Spacer()
                if controller.availableDisplays.count > 1, let current = plan.targetDisplay {
                    Picker("目标显示器", selection: Binding(
                        get: { current.id },
                        set: { controller.updateWorkspacePreviewDisplay($0) }
                    )) {
                        ForEach(controller.availableDisplays) { disp in
                            Text(disp.name).tag(disp.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                } else if let current = plan.targetDisplay {
                    Text(current.name).font(.caption).workbenchSecondaryText()
                }
            }
            if let notice = plan.displayNotice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
            if let display = plan.targetDisplay {
                WorkspaceLayoutPreview(plan: plan, display: display, before: controller.previewTargets.mapValues(\.frame))
            }
            if controller.resolvingTargets { ProgressView("正在核对当前窗口…").controlSize(.small) }
            ForEach(plan.items) { item in
                HStack(spacing: 8) {
                    Text(item.entry.displayName).font(.callout)
                    Spacer()
                    switch item.state {
                    case .running(let pid):
                        if controller.previewTargets[pid] != nil {
                            Text("已运行 · 将摆放").font(.caption).foregroundStyle(.green)
                        } else {
                            Text(controller.resolvingTargets ? "正在核对…" : "未确认窗口 · 将跳过").font(.caption).foregroundStyle(.secondary)
                        }
                    case .ambiguous(let candidates):
                        Picker("选择实例", selection: Binding<pid_t?>(
                            get: { item.selectedPID },
                            set: { selected in change(plan: plan.id, item: item.id) { $0.selectedPID = selected } }
                        )) {
                            Text("跳过").tag(Optional<pid_t>.none)
                            ForEach(candidates, id: \.pid) { cand in
                                Text("\(cand.name) (PID \(cand.pid))").tag(Optional(cand.pid))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 170)
                    case .launchable:
                        Toggle("启动并摆放", isOn: Binding(
                            get: { item.shouldLaunch },
                            set: { launch in change(plan: plan.id, item: item.id) { $0.shouldLaunch = launch } }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    case .notInstalled:
                        Text("本机未安装").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消") { controller.cancelWorkspacePreview() }
                    .workbenchActionButton()
                    .keyboardShortcut(.cancelAction)
                Button("确认恢复") {
                    guard let confirmed = controller.activeWorkspacePreview, confirmed == plan else { return }
                    Task { _ = await controller.restoreWorkspace(confirmed) }
                }
                .workbenchActionButton(primary: true)
                .disabled(controller.isBusy || controller.resolvingTargets || !plan.hasActionableApps || plan.targetDisplay == nil)
            }
        }
        .padding(12)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func restoreReceiptCard(_ receipt: WorkspaceRestoreReceipt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(receipt.summary).font(.callout.weight(.semibold))
                Spacer()
                if !receipt.failedBundleIDs.isEmpty {
                    Button("重试未恢复项") {
                        if let template = controller.workspaceTemplates.first(where: { $0.id == receipt.templateID }) {
                            let failedOnly = WorkspaceTemplate(
                                id: template.id,
                                name: template.name,
                                apps: template.apps.filter { receipt.failedBundleIDs.contains($0.bundleID) },
                                layout: template.layout,
                                preferredDisplayID: template.preferredDisplayID
                            )
                            let retryPlan = WorkspaceRestorePlanner().preview(failedOnly)
                            controller.activeWorkspacePreview = retryPlan
                        }
                    }
                    .workbenchActionButton()
                    .controlSize(.small)
                }
            }
            ForEach(receipt.results) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(item.succeeded ? Color.green : Color.orange)
                    Text(item.displayName).font(.callout)
                    Spacer()
                    Text(item.detail ?? "已恢复").font(.caption).workbenchSecondaryText()
                }
            }
        }
        .padding(12)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct WorkspaceRenameSheet: View {
    @ObservedObject var controller: WindowGatherController
    let template: WorkspaceTemplate
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var errorMessage: String?
    @FocusState private var editing: Bool

    init(controller: WindowGatherController, template: WorkspaceTemplate) {
        self.controller = controller
        self.template = template
        _name = State(initialValue: template.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名工作区").font(.headline)
            TextField("工作区名称", text: $name)
                .focused($editing)
                .xtoolsOnChange(of: name) { _, _ in errorMessage = nil }
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("已绑定的手势和快捷键会继续使用此工作区。")
                    .font(.callout).workbenchSecondaryText()
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try controller.renameWorkspaceTemplate(template.id, to: name)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                        editing = true
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(controller.isBusy)
            }
        }
        .padding(20)
        .frame(width: 370)
        .onAppear { editing = true }
    }
}
