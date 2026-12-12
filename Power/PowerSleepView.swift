import AppKit
import SwiftUI

struct PowerSleepView: View {
    @ObservedObject var controller: PowerSleepController
    @ObservedObject private var blackout: DisplayBlackoutController
    @ObservedObject private var clamshell: ClamshellLeaseController
    @State private var showSystemBlockers = false
    @State private var exitTargets: [SleepBlockerItem] = []
    @State private var forceExit = false

    init(controller: PowerSleepController) {
        self.controller = controller
        _blackout = ObservedObject(wrappedValue: controller.blackout)
        _clamshell = ObservedObject(wrappedValue: controller.clamshell)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. Mode Switcher (Travel Sleep vs Server Keep-Awake)
            HStack(spacing: 12) {
                modeCard(
                    mode: .travelSleep,
                    symbol: "moon.stars.fill",
                    tint: FeatureTint.window,
                    title: "出行休眠模式",
                    detail: "带回家或出差时使用。自动体检并一键退出阻止休眠的应用，防止合盖装包发热。"
                )
                modeCard(
                    mode: .serverAwake,
                    symbol: "server.rack",
                    tint: FeatureTint.input,
                    title: "服务器常驻模式",
                    detail: "在公司长时间跑任务与远程连接时使用。保持在线，可选自动息屏、防偷窥黑屏与合盖常驻。"
                )
            }

            if let banner = controller.statusBanner, !banner.isEmpty {
                SettingsNotice(
                    text: banner,
                    tone: controller.statusIsWarning ? .orange : FeatureTint.window,
                    symbol: controller.statusIsWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
            }

            if !controller.suspendedAgents.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(FeatureTint.input)
                    Text("已暂停 \(controller.suspendedAgents.count) 个常驻服务（\(controller.suspendedAgents.map(\.appDisplayName).joined(separator: "、"))），防止合盖后自动拉起。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复服务") {
                        controller.restoreSuspendedAgents()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(FeatureTint.input.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }

            if blackout.needsRestore && !blackout.isBlackedOut {
                Button("恢复亮屏") { controller.togglePrivacyBlackoutNow() }
            }

            // 2. Active Mode Content
            if controller.mode == .travelSleep {
                travelBlockerCard
            } else {
                serverPolicyCard
                safetyPolicyCard
            }

            // 3. Hardware & Power Telemetry Card
            SettingsCard(title: "当前供电与系统状态") {
                SettingsRow(title: "供电来源", symbol: controller.powerSnapshot.isOnACPower ? "powerplug.fill" : "battery.75percent") {
                    Text(controller.powerSnapshot.powerDescription)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                SettingsDivider()
                SettingsRow(title: "系统休眠开关（SleepDisabled）", symbol: "bed.double") {
                    Text(controller.powerSnapshot.sleepDisabled == true ? "已禁用休眠 (1)" : (controller.powerSnapshot.sleepDisabled == false ? "允许正常休眠 (0)" : "读取失败"))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(controller.powerSnapshot.sleepDisabled != false ? Color.orange : Color.secondary)
                }
            }
        }
        .onAppear { controller.setPageVisible(true) }
        .onDisappear { controller.setPageVisible(false) }
        .confirmationDialog(forceExit ? "强制退出整组应用？" : "退出所选应用和关联进程？",
            isPresented: Binding(get: { !exitTargets.isEmpty }, set: { if !$0 { exitTargets = [] } }),
            titleVisibility: .visible, presenting: exitTargets) { targets in
            Button(forceExit ? "强制退出" : "退出", role: .destructive) {
                if targets.count == 1 { controller.quitBlocker(targets[0], force: forceExit) }
                else { controller.quitAllUserBlockers(targets) }
            }
            Button("取消", role: .cancel) {}
        } message: { targets in
            Text("涉及 \(targets.map(\.displayName).joined(separator: "、"))。请先保存工作。可恢复的关联常驻服务会暂停，稍后可在此恢复。")
        }
    }

    // MARK: - Mode Selector Card

    private func modeCard(
        mode: PowerMode,
        symbol: String,
        tint: Color,
        title: String,
        detail: String
    ) -> some View {
        let active = controller.mode == mode
        return Button {
            controller.setMode(mode)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SymbolTile(symbol: symbol, tint: tint, size: 38)
                    Spacer()
                    Text(active ? "当前模式" : "点击切换")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(active ? tint.opacity(0.18) : Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(active ? tint : .secondary)
                }
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 136, alignment: .topLeading)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.84))
                    if active {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.03)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(active ? tint.opacity(0.65) : Color.primary.opacity(0.09), lineWidth: active ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Travel Mode: Sleep Blocker Inspector

    private var travelBlockerCard: some View {
        let empty = controller.userBlockers.isEmpty
        let ready = empty && controller.sleepIssue == nil
        return SettingsCard(
            title: empty ? "休眠阻碍体检" : "休眠阻碍体检 · 发现 \(controller.blockerCount) 个应用",
            caption: "实时读取 IOKit 电源断言（pmset assertions），仅允许退出用户应用，避免误杀系统守护进程。"
        ) {
            HStack(spacing: 8) {
                Button {
                    controller.refreshStatus()
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(controller.isScanning)

                if !empty {
                    Button(role: .destructive) {
                        forceExit = false
                        exitTargets = controller.userBlockers
                    } label: {
                        Label("一键全部退出 (\(controller.userBlockers.count))", systemImage: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                } else if ready {
                    Button {
                        controller.sleepSystemNow()
                    } label: {
                        Label("立即休眠", systemImage: "moon.zzz.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(FeatureTint.window)
                    .controlSize(.small)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            SettingsDivider()

            if let issue = controller.sleepIssue {
                SettingsNotice(text: issue, tone: .orange, symbol: "exclamationmark.triangle.fill")
            }
            if ready {
                SettingsRow(
                    title: "当前没有阻止休眠的用户应用",
                    caption: "系统任务和外设仍可能影响休眠。收纳前请确认设备已休眠。",
                    symbol: "checkmark.seal.fill"
                ) {
                    Text("未发现应用阻止")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FeatureTint.window)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(FeatureTint.window.opacity(0.14), in: Capsule())
                }
            } else {
                ForEach(Array(controller.userBlockers.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 { SettingsDivider() }
                    blockerRow(item)
                }
            }

            if !controller.systemBlockers.isEmpty {
                SettingsDivider()
                Button {
                    showSystemBlockers.toggle()
                } label: {
                    HStack {
                        Text("系统守护进程（\(controller.systemBlockers.count) 项，仅只读展示，不可误杀）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: showSystemBlockers ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showSystemBlockers {
                    ForEach(controller.systemBlockers) { sys in
                        HStack(spacing: 8) {
                            Text("• \(sys.displayName) (PID \(sys.pid))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text("— \(sys.friendlyReason)")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 3)
                    }
                    Spacer().frame(height: 6)
                }
            }
        }
    }

    private func blockerRow(_ item: SleepBlockerItem) -> some View {
        let icon = appIcon(for: item)
        return HStack(spacing: 12) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
            } else {
                Image(systemName: "app.dashed")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.displayName).font(.system(size: 13, weight: .medium))
                    Text("PID \(item.pid)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    if item.relatedPIDCount > 1 {
                        Text("共 \(item.relatedPIDCount) 个关联进程")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    if let label = item.launchAgentLabel {
                        Text("常驻服务 \(label)")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(item.assertionName.isEmpty ? item.friendlyReason : "\(item.friendlyReason) · \(item.assertionName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if item.needsForceQuit {
                Button("强制退出整组", role: .destructive) {
                    forceExit = true
                    exitTargets = [item]
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button(item.relatedPIDCount > 1 || item.launchAgentLabel != nil ? "退出整组" : "退出") {
                    forceExit = false
                    exitTargets = [item]
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func appIcon(for item: SleepBlockerItem) -> NSImage? {
        if let icon = NSRunningApplication(processIdentifier: item.pid)?.icon {
            return icon
        }
        if let execPath = SleepBlockerScanner.processPath(for: item.pid),
           let appURL = SleepBlockerScanner.enclosingAppURL(for: execPath) {
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }
        return nil
    }

    // MARK: - Server Mode: Keep-Awake & Privacy Policy

    private var serverPolicyCard: some View {
        SettingsCard(
            title: "常驻运行与屏幕隐私",
            caption: "基础防休眠采用零权限 IOKit 断言，退出 XTools 自动释放。"
        ) {
            SettingsRow(
                title: "允许显示器自动熄灭",
                caption: "保持 CPU 与网络在线，不阻止屏幕按系统节能设置自动关闭。",
                symbol: "display"
            ) {
                HStack(spacing: 10) {
                    Button("立即息屏") { controller.sleepDisplayNow() }
                        .controlSize(.small)
                    Toggle("", isOn: $controller.allowDisplayAutoSleep)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            SettingsDivider()

            SettingsRow(
                title: "远程连接防偷窥黑屏（内建屏背光归零）",
                caption: "将内建屏亮度调至最低。外接屏幕仍会显示，请单独关屏。",
                symbol: "eye.slash"
            ) {
                HStack(spacing: 10) {
                    Button(blackout.isBlackedOut ? "恢复亮屏" : "立即黑屏") {
                        controller.togglePrivacyBlackoutNow()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(blackout.isBlackedOut ? FeatureTint.window : FeatureTint.input)
                    .disabled(!blackout.isSupported)

                    Toggle("", isOn: $controller.privacyBlackoutEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!blackout.isSupported)
                }
            }

            if controller.privacyBlackoutEnabled || blackout.isBlackedOut {
                SettingsDivider()
                SettingsRow(
                    title: "本地物理键盘亮屏方式",
                    caption: "忽略带有进程标记的模拟按键。不同远程软件的行为可能不同。",
                    symbol: "keyboard"
                ) {
                    Picker("", selection: $controller.wakeMode) {
                        ForEach(PowerWakeMode.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                if blackout.hasExternalDisplay {
                    Text("提示：检测到外接显示器。背光归零仅作用于 MacBook 内建屏，外接显示器请手动关屏。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
            }

            SettingsDivider()

            SettingsRow(
                title: "笔记本合盖不休眠",
                caption: "无外接显示器时也可合盖运行（需管理员授权，退出或崩溃由看门狗自动还原）。",
                symbol: "laptopcomputer"
            ) {
                HStack(spacing: 8) {
                    if clamshell.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Toggle("", isOn: Binding(
                        get: { clamshell.isActive },
                        set: { controller.setClamshellKeepAwake($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(clamshell.isBusy || clamshell.isRestoring)
                }
            }
        }
    }

    private var safetyPolicyCard: some View {
        SettingsCard(
            title: "防过热安全熔断",
            caption: "避免忘记关闭常驻模式时把笔记本装进背包导致电池发热。"
        ) {
            SettingsRow(
                title: "拔掉电源自动恢复休眠",
                caption: "检测到拔除电源适配器后，自动撤销合盖不休眠并切回出行休眠。",
                symbol: "bolt.slash.fill"
            ) {
                Toggle("", isOn: $controller.unplugSafetyFallback)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            SettingsDivider()

            SettingsRow(
                title: "低电量自动切回休眠",
                caption: "电池供电且电量低于阈值时，自动停止常驻运行。",
                symbol: "battery.25percent"
            ) {
                Picker("", selection: $controller.lowBatteryThreshold) {
                    ForEach([15, 20, 25, 30, 40], id: \.self) { pct in
                        Text("\(pct)%").tag(pct)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }
}
