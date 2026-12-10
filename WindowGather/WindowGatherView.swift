import AppKit
import SwiftUI

struct WindowGatherView: View {
    @ObservedObject var controller: WindowGatherController
    @Environment(\.colorScheme) private var scheme
    let trusted: Bool
    let authorize: () -> Void

    private var accent: Color { WorkbenchColors.accent(for: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
            if let notice = controller.statusNotice {
                Text(notice)
                    .font(.callout)
                    .workbenchSecondaryText()
            }
        }
        .onAppear { controller.refreshDiscovery() }
    }

    private var targetDisplayBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: controller.targetDisplay?.rightOfNotch == nil ? "display" : "laptopcomputer")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("当前目标显示器：" + (controller.targetDisplay?.name ?? "未检测到显示器"))
                    .font(.headline)
                if let display = controller.targetDisplay {
                    Text("\(display.sizeLabel) · 汇聚后的应用将平铺于此屏幕的指定窗口区域，并在顶部显示悬浮切换条。")
                        .font(.caption)
                        .workbenchSecondaryText()
                }
            }
            Spacer()
            Button {
                controller.refreshDiscovery()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .workbenchGlassButton()
            .controlSize(.small)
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
                .workbenchGlassButton(prominent: true)
        }
        .padding(14)
        .modifier(WorkbenchSurface(radius: 14))
    }

    private var stepIndicator: some View {
        HStack(spacing: 10) {
            stepBadge(number: 1, title: "选择应用", active: controller.step == .selectApps, completed: controller.step.rawValue > 1) {
                controller.backToAppSelection()
            }
            Image(systemName: "chevron.right").font(.caption2).workbenchTertiaryText()
            stepBadge(number: 2, title: "选择目标窗口", active: controller.step == .chooseTarget, completed: controller.step == .active) {
                if !controller.selectedPIDs.isEmpty { controller.proceedToTargetStep() }
            }
            Image(systemName: "chevron.right").font(.caption2).workbenchTertiaryText()
            stepBadge(number: 3, title: "顶部悬浮切换", active: controller.step == .active, completed: false) {}
            Spacer()
        }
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
                    Text("勾选需要汇聚的应用程序").font(.headline)
                    Text("已选择 \(controller.selectedPIDs.count) / \(controller.runningApps.count) 个正在运行的应用")
                        .font(.caption).workbenchSecondaryText()
                }
                Spacer()
                Button("全选") { controller.selectAllApps() }
                    .workbenchGlassButton().controlSize(.small)
                    .disabled(controller.runningApps.isEmpty)
                Button("清空") { controller.clearSelection() }
                    .workbenchGlassButton().controlSize(.small)
                    .disabled(controller.selectedPIDs.isEmpty)
                Button {
                    controller.proceedToTargetStep()
                } label: {
                    Label("下一步", systemImage: "arrow.right")
                }
                .workbenchGlassButton(prominent: true)
                .disabled(controller.selectedPIDs.isEmpty)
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
        let selected = controller.selectedPIDs.contains(app.pid)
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
    }

    private func appLocationSummary(_ app: GatherableApp) -> String {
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
                .workbenchGlassButton().controlSize(.small)
                .disabled(controller.isBusy)
                Spacer()
                if controller.isBusy {
                    ProgressView().controlSize(.small)
                }
                Button {
                    controller.startGathering()
                } label: {
                    Label(
                        controller.isBusy ? "正在创建并汇聚…" : "开始汇聚（\(controller.selectedPIDs.count) 个应用）",
                        systemImage: "macwindow.on.rectangle"
                    )
                }
                .workbenchGlassButton(prominent: true)
                .disabled(!trusted || controller.selectedPIDs.isEmpty || controller.isBusy)
            }

            // Option A: Truly create a new blank macOS Desktop Space on current display
            let newDesktopSelected = controller.targetChoice == .newBlankDesktop
            Button {
                controller.closeStagePreview()
                controller.targetChoice = .newBlankDesktop
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.badge.plus")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("新建空白系统桌面（推荐）").font(.headline)
                            Text("真实桌面")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(accent.opacity(scheme == .dark ? 0.24 : 0.14), in: Capsule())
                                .foregroundStyle(accent)
                        }
                        Text("通过系统调度中心在当前显示器创建一个全新的空白桌面，自动切换过去并将所有选中应用移动并平铺到此桌面。")
                            .font(.caption).workbenchSecondaryText()
                    }
                    Spacer()
                    Image(systemName: newDesktopSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(newDesktopSelected ? accent : WorkbenchColors.tertiaryText(for: scheme))
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(newDesktopSelected ? accent.opacity(scheme == .dark ? 0.16 : 0.09) : Color.primary.opacity(0.03))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(newDesktopSelected ? accent.opacity(0.55) : Color.primary.opacity(0.10), lineWidth: 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkbenchPress())
            .disabled(controller.isBusy)

            // Option B: Custom resizable stage window on current desktop
            let customSelected = controller.targetChoice == .customStage
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("在当前桌面自定义汇聚窗口区域").font(.headline)
                        Text("当前尺寸：\(Int(controller.customStageAppKitFrame.width.rounded())) × \(Int(controller.customStageAppKitFrame.height.rounded())) 点 · 可自由拖拽与缩放，不切换系统桌面。")
                            .font(.caption).workbenchSecondaryText()
                    }
                    Spacer()
                    Button(controller.isPreviewingStage ? "调整区域框" : "框选自定义区域") {
                        controller.openNewStageWindow()
                    }
                    .workbenchGlassButton(prominent: customSelected)
                    .disabled(controller.isBusy)
                }
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(customSelected ? accent.opacity(scheme == .dark ? 0.16 : 0.09) : Color.primary.opacity(0.03))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(customSelected ? accent.opacity(0.55) : Color.primary.opacity(0.10), lineWidth: 1)
            }
            .onTapGesture {
                if !controller.isBusy { controller.targetChoice = .customStage }
            }

            // Option B: Existing window on current display
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("或选择当前显示器的已有窗口作为汇聚区域").font(.headline)
                    Spacer()
                    Text("\(controller.targetWindows.count) 个可选窗口")
                        .font(.caption).workbenchSecondaryText()
                }

                if controller.targetWindows.isEmpty {
                    Text("当前显示器上暂无其他可选窗口，可以直接使用上方的「新建汇聚窗口」。")
                        .font(.callout).workbenchSecondaryText()
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 8) {
                        ForEach(controller.targetWindows) { candidate in
                            targetWindowRow(candidate)
                        }
                    }
                }
            }
        }
        .padding(16)
        .modifier(WorkbenchSurface())
    }

    private func targetWindowRow(_ candidate: TargetWindowCandidate) -> some View {
        let selected: Bool = {
            if case .existingWindow(let current) = controller.targetChoice {
                return current.id == candidate.id
            }
            return false
        }()
        return Button {
            controller.closeStagePreview()
            controller.targetChoice = .existingWindow(candidate)
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: controller.icon(for: candidate.pid))
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.appName).font(.callout.weight(.semibold))
                    Text(candidate.windowTitle).font(.caption).workbenchSecondaryText().lineLimit(1)
                }
                Spacer()
                Text(candidate.sizeLabel)
                    .font(.system(.caption, design: .monospaced))
                    .workbenchSecondaryText()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? accent : WorkbenchColors.tertiaryText(for: scheme))
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: 11)
                    .fill(selected ? accent.opacity(scheme == .dark ? 0.18 : 0.10) : Color.primary.opacity(0.035))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(selected ? accent.opacity(0.55) : Color.primary.opacity(0.09), lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchPress())
    }

    private var activeSessionSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("窗口汇聚进行中").font(.headline)
                    Text("目标区域：\(Int(controller.activeStageAppKitFrame.width.rounded())) × \(Int(controller.activeStageAppKitFrame.height.rounded())) 点 · 顶部悬浮切换条已就绪")
                        .font(.caption).workbenchSecondaryText()
                }
                Spacer()
                Button("重新对齐窗口") { controller.realignAllGatheredWindows() }
                    .workbenchGlassButton()
                Button("调整应用与区域") { controller.backToAppSelection() }
                    .workbenchGlassButton()
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                ForEach(controller.gatheredApps) { item in
                    let active = controller.activePID == item.pid
                    Button {
                        controller.focusApp(item.pid)
                    } label: {
                        HStack(spacing: 8) {
                            Image(nsImage: controller.icon(for: item.pid))
                                .resizable().scaledToFit().frame(width: 24, height: 24)
                            Text(item.name).font(.callout.weight(active ? .semibold : .medium)).lineLimit(1)
                            Spacer()
                            if active {
                                Circle().fill(accent).frame(width: 7, height: 7)
                            }
                        }
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .background {
                            RoundedRectangle(cornerRadius: 11)
                                .fill(active ? accent.opacity(scheme == .dark ? 0.20 : 0.12) : Color.primary.opacity(0.04))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 11)
                                .strokeBorder(active ? accent.opacity(0.55) : Color.primary.opacity(0.09))
                        }
                    }
                    .buttonStyle(WorkbenchPress())
                }
            }

            Divider()

            HStack {
                Button("恢复原有位置并退出") { controller.restoreAndExit() }
                    .workbenchGlassButton(prominent: true)
                Button("仅关闭悬浮切换条") { controller.dismissSwitcherOnly() }
                    .workbenchGlassButton()
                Spacer()
            }
        }
        .padding(16)
        .modifier(WorkbenchSurface())
    }
}
