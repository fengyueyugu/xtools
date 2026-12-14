import AppKit
import SwiftUI

struct WindowGatherView: View {
    @ObservedObject var controller: WindowGatherController
    @Environment(\.colorScheme) private var scheme
    @State private var savingGroupID: UUID?
    @State private var workspaceNameDraft = ""
    @State private var saveFeedback: String?
    let trusted: Bool
    let authorize: () -> Void

    private var accent: Color { WorkbenchColors.accent(for: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if controller.activeWorkspacePreview != nil || controller.lastWorkspaceReceipt != nil {
                WorkspaceRestoreView(controller: controller)
            }
            targetDisplayBanner
            if !trusted {
                permissionNotice
            }
            stepIndicator
            switch controller.step {
            case .selectApps:
                selectAppsSection
            case .chooseTarget:
                chooseTargetSection
            case .active:
                activeSessionSection
            }
            if controller.step != .chooseTarget, let notice = controller.statusNotice {
                Text(notice)
                    .font(.callout)
                    .workbenchSecondaryText()
            }
            if controller.activeWorkspacePreview == nil && controller.lastWorkspaceReceipt == nil {
                WorkspaceRestoreView(controller: controller)
            }
        }
        .onAppear { controller.refreshDiscovery() }
        .alert("保存为工作区", isPresented: Binding(
            get: { savingGroupID != nil },
            set: { if !$0 { savingGroupID = nil } }
        )) {
            TextField("工作区名称（如：开发、会议）", text: $workspaceNameDraft)
            Button("取消", role: .cancel) { savingGroupID = nil }
            Button("保存") {
                if let gid = savingGroupID {
                    do {
                        let captured = try controller.saveGroupAsWorkspace(gid, name: workspaceNameDraft)
                        if captured.skipped.isEmpty {
                            saveFeedback = "已保存工作区「\(workspaceNameDraft)」。"
                        } else {
                            saveFeedback = "已保存工作区，跳过 \(captured.skipped.count) 个重复或无标识应用。"
                        }
                    } catch {
                        saveFeedback = error.localizedDescription
                    }
                }
                savingGroupID = nil
            }
        } message: {
            Text(saveFeedback ?? "将当前分组的应用、布局与归一化范围保存为模板。")
        }
    }

    private var targetDisplayBanner: some View {
        let workbenchDisplay = controller.workbenchDisplay
        return HStack(spacing: 12) {
            Image(systemName: workbenchDisplay?.rightOfNotch == nil ? "display" : "laptopcomputer")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(workbenchDisplay?.name ?? "未检测到显示器").font(.headline)
                if let display = workbenchDisplay {
                    Text(display.sizeLabel + " · 工作台所在显示器")
                        .font(.caption)
                        .workbenchSecondaryText()
                }
            }
            Spacer()
            if controller.isActive && controller.step != .active {
                Button("新建分组", systemImage: "plus") { controller.beginNewGroup() }
                    .workbenchActionButton()
                    .controlSize(.small)
                    .disabled(controller.isBusy)
            }
            Button {
                controller.refreshDiscovery()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .workbenchActionButton()
            .controlSize(.small)
            .disabled(controller.isBusy)
        }
        .padding(14)
        .modifier(WorkbenchSurface(radius: 14))
    }

    private var permissionNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .foregroundStyle(accent)
            Text("应用窗口汇聚需要「辅助功能」权限来移动和调整其他应用窗口。")
                .font(.callout)
            Spacer()
            Button("授权辅助功能", action: authorize)
                .workbenchActionButton(primary: true)
        }
        .padding(14)
        .modifier(WorkbenchSurface(radius: 14))
    }

    private var stepIndicator: some View {
        HStack(spacing: 10) {
            stepBadge(number: 1, title: "选择应用", active: controller.step == .selectApps, completed: controller.step.rawValue > 1) {
                if controller.step == .active { controller.beginNewGroup() }
                else { controller.backToAppSelection() }
            }
            Image(systemName: "chevron.right").font(.caption2).workbenchTertiaryText()
            stepBadge(number: 2, title: "桌面与布局", active: controller.step == .chooseTarget, completed: controller.step == .active) {
                if !controller.draftApps.isEmpty { controller.proceedToTargetStep() }
            }
            .disabled(controller.draftApps.isEmpty)
            Image(systemName: "chevron.right").font(.caption2).workbenchTertiaryText()
            stepBadge(number: 3, title: "管理分组", active: controller.step == .active, completed: false) {
                controller.showGroups()
            }
            .disabled(controller.groups.isEmpty)
            Spacer()
        }
        .disabled(controller.isBusy)
    }

    private func stepBadge(number: Int, title: String, active: Bool, completed: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(active || completed ? accent : Color.primary.opacity(0.14))
                        .frame(width: 20, height: 20)
                    if completed {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(number)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(active ? .white : .primary)
                    }
                }
                Text(title)
                    .font(.callout.weight(active ? .semibold : .medium))
                    .foregroundStyle(active ? accent : .primary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(active ? accent.opacity(scheme == .dark ? 0.18 : 0.11) : Color.primary.opacity(0.04))
            }
        }
        .buttonStyle(.plain)
    }

    private var selectAppsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.editingGroup.map { "调整" + $0.name + "的应用" } ?? "选择要汇聚的应用").font(.headline)
                    Text("已选择 \(controller.draftApps.count) / \(controller.runningApps.count) 个正在运行的应用")
                        .font(.caption).workbenchSecondaryText()
                }
                Spacer()
                Button("全选") { controller.selectAllApps() }
                    .workbenchActionButton().controlSize(.small)
                    .disabled(controller.runningApps.isEmpty)
                Button("清空") { controller.clearSelection() }
                    .workbenchActionButton().controlSize(.small)
                    .disabled(controller.draftApps.isEmpty)
                Button {
                    controller.proceedToTargetStep()
                } label: {
                    Label("下一步", systemImage: "arrow.right")
                }
                .workbenchActionButton(primary: true)
                .disabled(controller.draftApps.isEmpty)
            }

            if controller.runningApps.isEmpty {
                Text("当前没有检测到其他正在运行的常规应用程序。")
                    .font(.callout).workbenchSecondaryText()
                    .padding(.vertical, 16)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 10)], spacing: 10) {
                    ForEach(controller.runningApps) { app in
                        appCard(app)
                    }
                }
            }
        }
        .padding(16)
        .modifier(WorkbenchSurface())
    }

    private func appCard(_ app: GatherableApp) -> some View {
        let selected = controller.draftPIDs.contains(app.pid)
        return Button {
            controller.toggleAppSelection(app.pid)
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: app.icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(appLocationSummary(app))
                        .font(.caption)
                        .workbenchSecondaryText()
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected ? accent : WorkbenchColors.tertiaryText(for: scheme))
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12)
                    .fill(selected ? accent.opacity(scheme == .dark ? 0.18 : 0.10) : Color.primary.opacity(0.04))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? accent.opacity(0.55) : Color.primary.opacity(0.10), lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchPress())
        .accessibilityLabel(app.name)
        .accessibilityValue(appLocationSummary(app) + (selected ? "，已选择" : "，可选择"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func appLocationSummary(_ app: GatherableApp) -> String {
        if let group = controller.owner(of: app.pid) {
            return "已在" + group.name + " · 可移组"
        }
        if app.windowCount == 0 { return "当前无可见窗口" }
        if app.displayNames.isEmpty { return "\(app.windowCount) 个窗口" }
        let suffix = app.windowCount > 1 ? " · \(app.windowCount) 窗" : ""
        return app.displayNames.joined(separator: "、") + suffix
    }

    private var chooseTargetSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button {
                    controller.backToAppSelection()
                } label: {
                    Label("返回重选应用", systemImage: "chevron.left")
                }
                .workbenchActionButton().controlSize(.small)
                .disabled(controller.isBusy)
                Spacer()
                if controller.isBusy {
                    ProgressView().controlSize(.small)
                }
                Button {
                    controller.startGathering()
                } label: {
                    Label(gatherActionTitle, systemImage: "macwindow.on.rectangle")
                }
                .workbenchActionButton(primary: true)
                .disabled(!trusted || controller.draftApps.isEmpty || controller.isBusy || controller.isPreviewingStage)
            }
            if let notice = controller.statusNotice {
                VStack(alignment: .leading, spacing: 6) {
                    Label(notice, systemImage: controller.isBusy ? "arrow.clockwise" : "exclamationmark.circle")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(controller.isBusy ? accent : WorkbenchColors.attention(for: scheme))
                    ForEach(controller.placementIssues) { issue in
                        Text(issue.name + " · " + issue.reason)
                            .font(.callout).workbenchSecondaryText()
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityElement(children: .contain)
            }

            if let group = controller.editingGroup {
                Label(controller.title(for: group), systemImage: "macwindow.on.rectangle")
                    .font(.headline)
            } else {
                if controller.availableDisplays.count > 1
                    || (controller.targetDisplay == nil && !controller.availableDisplays.isEmpty) {
                    displayChoices
                }
                desktopChoices
            }
            Divider()
            stageScopeChoices
            Divider()
            WindowGatherLayoutEditor(controller: controller)
        }
        .padding(16)
        .modifier(WorkbenchSurface())
    }

    private var gatherActionTitle: String {
        if controller.isBusy { return "正在汇聚…" }
        if !controller.placementIssues.isEmpty { return "重试汇聚（\(controller.selectedPIDs.count) 个应用）" }
        if controller.editingGroup != nil { return "应用分组设置" }
        return "开始汇聚（\(controller.draftApps.count) 个应用）"
    }

    private var displayChoices: some View {
        HStack {
            Text("目标显示器").font(.headline)
            Spacer()
            Menu {
                ForEach(controller.availableDisplays) { display in
                    Button { controller.selectDisplay(display.id) } label: {
                        let title = display.name + " · " + display.sizeLabel
                        if display.id == controller.targetDisplay?.id {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            } label: {
                Label(controller.targetDisplay?.name ?? "选择显示器", systemImage: "display")
                    .font(.callout.weight(.medium))
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .accessibilityLabel("目标显示器")
            .accessibilityValue(controller.targetDisplay?.name ?? "请选择显示器")
        }
        .disabled(controller.isBusy)
    }

    private var desktopChoices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择目标桌面").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                ForEach(controller.availableSpaces) { space in spaceChoiceCard(space) }
                if !controller.availableSpaces.contains(where: \.isCurrent) { currentDesktopFallback }
                newBlankSpaceCard
            }
            if !controller.groups.isEmpty {
                Text("加入已有分组").font(.callout.weight(.semibold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 8)], spacing: 8) {
                    ForEach(controller.groups) { group in
                        let selected = controller.targetChoice == .group(group.id)
                        Button { controller.selectTarget(.group(group.id)) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? accent : WorkbenchColors.tertiaryText(for: scheme))
                                Text(controller.title(for: group)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? accent.opacity(0.12) : .primary.opacity(0.045),
                                        in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(WorkbenchPress())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .disabled(controller.isBusy)
    }

    private var currentDesktopFallback: some View {
        let selected = controller.targetChoice == .currentDesktop
        return Button { controller.selectTarget(.currentDesktop) } label: {
            HStack {
                Label("当前桌面", systemImage: "macwindow")
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? accent : WorkbenchColors.tertiaryText(for: scheme))
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(selected ? accent.opacity(0.12) : .primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(WorkbenchPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var stageScopeChoices: some View {
        let custom = controller.customStageAppKitFrame
        let detail = custom.map { "\(Int($0.width.rounded())) × \(Int($0.height.rounded())) 点 · 点击调整" }
            ?? "拖动区域框选择位置和大小"
        return VStack(alignment: .leading, spacing: 10) {
            Text("汇聚范围").font(.headline)
            HStack(spacing: 10) {
                scopeCard("铺满桌面", detail: "使用目标桌面的可用区域",
                          symbol: "arrow.up.left.and.arrow.down.right.rectangle", selected: custom == nil) {
                    controller.useFullStage()
                }
                scopeCard("自定义区域", detail: detail, symbol: "viewfinder", selected: custom != nil) {
                    controller.openStageEditor()
                }
            }
        }
        .disabled(controller.isBusy)
    }

    private func scopeCard(_ title: String, detail: String, symbol: String, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(selected ? accent : .secondary)
                    .frame(width: 25, height: 25)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(detail).font(.caption).workbenchSecondaryText()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? accent : WorkbenchColors.tertiaryText(for: scheme))
                    .accessibilityHidden(true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(selected ? accent.opacity(0.12) : .primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? accent.opacity(0.52) : .primary.opacity(0.10))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchPress())
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func spaceChoiceCard(_ space: DisplaySpaceInfo) -> some View {
        let selected: Bool = {
            if case .existingSpace(let current) = controller.targetChoice {
                return current.spaceID == space.spaceID
            }
            return false
        }()
        return Button {
            controller.selectTarget(.existingSpace(space))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "macwindow")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(selected ? accent : .primary)
                    Spacer()
                    if space.isCurrent {
                        Text("当前")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.primary.opacity(0.10), in: Capsule())
                    }
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? accent : WorkbenchColors.tertiaryText(for: scheme))
                }
                Text(space.title).font(.headline)
                Text(space.isCurrent ? "直接在此桌面平铺" : "先切换至此桌面再移入应用")
                    .font(.caption).workbenchSecondaryText()
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 13)
                    .fill(selected ? accent.opacity(scheme == .dark ? 0.18 : 0.10) : Color.primary.opacity(0.04))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(selected ? accent.opacity(0.60) : Color.primary.opacity(0.10), lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchPress())
        .accessibilityLabel(space.title)
        .accessibilityValue(space.isCurrent ? "当前桌面" : "")
        .disabled(controller.isBusy)
    }

    private var newBlankSpaceCard: some View {
        let selected = controller.targetChoice == .newBlankDesktop
        return Button {
            controller.selectTarget(.newBlankDesktop)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "rectangle.badge.plus")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(accent)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? accent : WorkbenchColors.tertiaryText(for: scheme))
                }
                Text("新建空白桌面").font(.headline)
                Text("创建独立的 macOS 桌面")
                    .font(.caption).workbenchSecondaryText()
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 13)
                    .fill(selected ? accent.opacity(scheme == .dark ? 0.18 : 0.10) : Color.primary.opacity(0.04))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(selected ? accent.opacity(0.60) : Color.primary.opacity(0.10), lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchPress())
        .disabled(controller.isBusy)
    }

    private var activeSessionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("共 \(controller.groups.count) 个分组 · \(controller.assignedAppCount) 个应用运行中")
                    .font(.headline)
                Spacer()
                Button("新建分组", systemImage: "plus") { controller.beginNewGroup() }
                    .workbenchActionButton(primary: true)
            }
            ForEach(controller.groups) { group in groupCard(group) }
        }
        .padding(16)
        .modifier(WorkbenchSurface())
        .disabled(controller.isBusy)
    }

    private func groupCard(_ group: WindowGatherGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(controller.title(for: group)).font(.callout.weight(.semibold))
                    Text(group.mode.rawValue + (group.mode == .tiled ? " · " + group.layout.preset.rawValue : ""))
                        .font(.caption).workbenchSecondaryText()
                }
                Spacer()
                Button("保存为工作区") {
                    workspaceNameDraft = group.name
                    saveFeedback = nil
                    savingGroupID = group.id
                }
                .workbenchActionButton().controlSize(.small)
                .disabled(group.apps.isEmpty)
                Button("编辑分组") { controller.beginEditing(group.id) }
                    .workbenchActionButton().controlSize(.small)
                Menu {
                    Button("解散当前分组", role: .destructive) { controller.dissolve(group.id) }
                    Button("解散所有分组", role: .destructive) { controller.dissolveAll() }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("解散" + group.name)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 6)], spacing: 6) {
                ForEach(group.apps) { app in
                    Button { controller.focusApp(app.pid, in: group.id) } label: {
                        HStack(spacing: 7) {
                            Image(nsImage: controller.icon(for: app.pid)).resizable().scaledToFit().frame(width: 20, height: 20)
                            Text(app.name).font(.callout).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(WorkbenchPress())
                    .help("切换到 " + app.name)
                }
                ForEach(group.waitingApps) { app in
                    HStack(spacing: 7) {
                        Image(systemName: "clock")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name).font(.callout).lineLimit(1)
                            Text(group.mode == .tiled
                                ? "待归组 · " + group.layout.preset.regions[app.region(in: group.layout)]
                                : "待归组")
                                .font(.caption)
                        }
                        Spacer(minLength: 0)
                        Button { controller.forget(app, in: group.id) } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.plain)
                        .help("从分组移除，重开时不再自动归组")
                        .accessibilityLabel("从分组移除" + app.name)
                    }
                    .workbenchSecondaryText()
                    .padding(.horizontal, 8).padding(.vertical, 5)
                }
            }
        }
        .padding(12)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}
