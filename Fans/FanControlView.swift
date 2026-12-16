import SwiftUI

struct FanControlView: View {
    /// Speed tiers between the current system demand and the hardware maximum.
    enum Tier: Hashable, CaseIterable {
        case quiet, balanced, strong, maximum, custom
        var label: String {
            switch self {
            case .quiet: "低速"
            case .balanced: "中速"
            case .strong: "高速"
            case .maximum: "最高"
            case .custom: "自定义"
            }
        }
        var fraction: Double? {
            switch self {
            case .quiet: 0.30
            case .balanced: 0.60
            case .strong: 0.85
            case .maximum, .custom: nil
            }
        }
    }

    @StateObject private var controller = FanController.shared
    @State private var selected = -1
    @State private var tier: Tier = .balanced
    @State private var rpm = 5000.0
    @State private var minutes = 5
    @State private var visible = false
    @State private var unobscured = false

    private var selectedFan: FanReading? { controller.snapshot?.fans.first { $0.id == selected } }
    private var group: [FanReading] {
        controller.snapshot?.fans.filter { selected == -1 || $0.id == selected } ?? []
    }
    /// Lowest RPM the firmware will accept: never below the current automatic demand.
    private var floorRPM: Int { group.map { max($0.minimum, $0.target, $0.rpm) }.max() ?? 0 }
    private var ceilingRPM: Int { group.map(\.maximum).min() ?? 0 }
    private var tiersAvailable: Bool { (controller.snapshot?.custom ?? false) && ceilingRPM - floorRPM >= 300 }

    private func rpm(for tier: Tier) -> Int {
        switch tier {
        case .maximum: return ceilingRPM
        case .custom: return Int(rpm)
        default:
            let value = Double(floorRPM) + Double(ceilingRPM - floorRPM) * (tier.fraction ?? 1)
            return min(ceilingRPM, Int((value / 50).rounded(.up) * 50))
        }
    }

    /// 0 asks the helper for the hardware maximum.
    private var requestedRPM: Int {
        guard tiersAvailable, tier != .maximum else { return 0 }
        return max(floorRPM, rpm(for: tier))
    }
    private var controllable: Bool {
        guard let sample = controller.snapshot else { return false }
        let group = sample.fans.filter { selected == -1 || $0.id == selected }
        return !group.isEmpty && group.allSatisfy { $0.writable && $0.mode == 0 && $0.maximum > $0.minimum }
    }
    private var authorization: FanAuthorizationOptions {
        FanAuthorizationOptions(mode: controller.authorizationMode, installed: controller.serviceInstalled,
                                touchIDAvailable: controller.touchIDAvailable, busy: controller.busy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let error = controller.readError {
                HStack { Text(error); Spacer(); Button("重新读取") { controller.observe() } }
            } else if let sample = controller.snapshot {
                HStack {
                    Text(sample.model).font(.headline.monospaced())
                    Spacer()
                    Text(sample.custom ? "支持单风扇增强目标" : "按固件能力提供控制")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let temp = sample.temperature, FanTemperatureReport.valid(temp) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("芯片当前最高温度").font(.headline)
                            Spacer()
                            Text(String(format: "%.1f °C", temp)).font(.title2.monospacedDigit().weight(.semibold))
                        }
                        if controller.busy, let receipt = controller.receipt, let baseline = receipt.requestedTemperature {
                            let difference = temp - baseline
                            Text(String(format: "请求增强时 %.1f °C  ·  当前变化 %+.1f °C", baseline, difference))
                                .font(.callout.monospacedDigit())
                        }
                        ThermalTrace(points: controller.thermalHistory)
                        Text("CPU/GPU 可读测点最高值 · \(sample.sensorCount ?? 0) 个测点 · 约每 2.5 秒更新")
                            .font(.caption).workbenchSecondaryText()
                    }.padding(14).modifier(WorkbenchSurface(radius: 14))
                } else {
                    HStack {
                        Text(sample.custom ? "温度采样暂时不可用" : "当前设备未提供已验证的芯片温度读数")
                            .font(.callout).workbenchSecondaryText()
                        if sample.custom { Button("重新读取测点", action: controller.retryObservation) }
                    }
                }
                if sample.fans.isEmpty {
                    Label("此设备未报告内置风扇", systemImage: "fan")
                } else {
                    ForEach(sample.fans) { fan in
                        HStack(spacing: 12) {
                            Image(systemName: "fanblades").font(.title2).workbenchSecondaryText()
                            VStack(alignment: .leading, spacing: 3) {
                                Text("风扇 \(fan.id + 1)").font(.headline)
                                Text(fan.modeLabel).font(.caption).workbenchSecondaryText()
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(fan.rpm >= 0 ? "实测 \(fan.rpm) RPM" : "实测转速未知")
                                    .font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                                if fan.target >= 0 { Text("固件目标 \(fan.target) RPM").font(.caption).workbenchSecondaryText().monospacedDigit() }
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .modifier(WorkbenchSurface(radius: 14))
                    }

                    Picker("调节对象", selection: $selected) {
                        Text("全部风扇").tag(-1)
                        ForEach(sample.fans) { Text("风扇 \($0.id + 1)").tag($0.id) }
                    }.disabled(controller.busy)

                    if tiersAvailable {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("转速档位", selection: $tier) {
                                ForEach(Tier.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented).disabled(controller.busy)
                            if tier == .custom {
                                HStack {
                                    Slider(value: $rpm, in: Double(floorRPM)...Double(ceilingRPM), step: 50)
                                        .accessibilityLabel("目标转速").disabled(controller.busy)
                                    Text("\(Int(rpm)) RPM").monospacedDigit().frame(minWidth: 76, alignment: .trailing)
                                }
                            } else {
                                Text("目标约 \(rpm(for: tier)) RPM · 可调范围 \(floorRPM)–\(ceilingRPM) RPM")
                                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Text("档位以当前系统需求为下限。热负载上升时会提前恢复自动控制。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else if controller.snapshot?.custom == true {
                        Text("当前系统需求已接近最高转速，只能选择最高档。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("此设备未验证自定义转速，只提供最高转速增强。")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    HStack {
                        Picker("持续时间", selection: $minutes) {
                            ForEach([1, 5, 10, 30], id: \.self) { Text("\($0) 分钟").tag($0) }
                        }.fixedSize().disabled(controller.busy)
                        Spacer()
                        Button("恢复系统自动") { controller.automatic(index: selected) }
                            .disabled(!controller.mayStop && (!authorization.canStart || !sample.fans.contains { (selected == -1 || $0.id == selected) && $0.mode == 1 }))
                        Button("增强散热") {
                            controller.boost(index: selected, rpm: requestedRPM, minutes: minutes)
                        }.buttonStyle(.borderedProminent).disabled(!authorization.canStart || !controllable)
                    }
                    Text("到时、睡眠或退出 XTools 会交还系统控制。提前结束本次增强无需再次验证。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("读取风扇…").controlSize(.small)
            }
            // Keep revocation available even if telemetry fails or a previous installation has expired.
            if controller.serviceInstalled || controller.snapshot?.fans.contains(where: \.writable) == true {
                FanAuthorizationView(controller: controller, options: authorization)
            }
            if let receipt = controller.receipt {
                Divider()
                FanReceiptView(receipt: receipt)
            }
            if controller.targetConfirmed {
                Label("硬件已确认目标转速", systemImage: "checkmark.circle")
            } else if !controller.message.isEmpty && controller.message != controller.receipt?.detail {
                Text(controller.message).font(.callout).textSelection(.enabled)
            }
        }
        .background { FanWindowVisibility { showing in
            unobscured = showing
            controller.setPageVisible(visible && showing)
        } }
        .onAppear {
            visible = true
            controller.setPageVisible(unobscured)
            if !controller.busy { controller.refreshAuthorization() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if visible && !controller.busy { controller.refreshAuthorization() }
        }
        .onDisappear { visible = false; controller.setPageVisible(false) }
        .xtoolsOnChange(of: selected) { _, _ in clampCustomRPM() }
        .xtoolsOnChange(of: tier) { _, next in if next == .custom { clampCustomRPM() } }
    }

    private func clampCustomRPM() {
        guard ceilingRPM > floorRPM else { return }
        let preferred = Double(rpm(for: .balanced))
        rpm = min(Double(ceilingRPM), max(Double(floorRPM), rpm < Double(floorRPM) || rpm > Double(ceilingRPM) ? preferred : rpm))
    }
}

struct FanAuthorizationOptions {
    let mode: FanAuthorizationMode
    let installed: Bool
    let touchIDAvailable: Bool
    let busy: Bool

    var canStart: Bool { !busy && (mode != .touchID || touchIDAvailable) }

    func canSelect(_ requested: FanAuthorizationMode) -> Bool {
        guard !busy else { return false }
        switch requested {
        case .administrator: return installed
        case .touchID: return mode != .touchID && touchIDAvailable
        case .remembered: return mode != .remembered
        }
    }
}

private extension FanAuthorizationMode {
    var choiceTitle: String {
        switch self {
        case .administrator: "每次系统授权"
        case .touchID: "每次用 Touch ID"
        case .remembered: "记住风扇授权"
        }
    }

    var explanation: String {
        switch self {
        case .administrator: "每次调节由 macOS 请求管理员授权。"
        case .touchID: "每次开始调节都需要验证指纹。"
        case .remembered: "当前用户可直接调节风扇，无需每次验证。"
        }
    }
}

private struct FanAuthorizationView: View {
    @ObservedObject var controller: FanController
    let options: FanAuthorizationOptions
    @Environment(\.colorScheme) private var scheme
    @State private var pending: FanAuthorizationMode?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("风扇授权", systemImage: "lock.shield").font(.headline)
                Spacer()
                if options.installed {
                    Button("登录项与扩展…") { controller.openLoginItems() }.controlSize(.small)
                    Button("撤销并卸载…") { pending = .administrator }
                        .controlSize(.small).disabled(options.busy)
                }
            }
            HStack(spacing: 8) {
                ForEach(FanAuthorizationMode.allCases, id: \.self) { mode in
                    if mode == options.mode {
                        Label(mode.choiceTitle, systemImage: "checkmark.circle.fill")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .foregroundStyle(WorkbenchColors.accent(for: scheme))
                            .background(WorkbenchColors.accent(for: scheme).opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                            .accessibilityAddTraits(.isSelected)
                    } else {
                        Button { pending = mode } label: {
                            let unavailable = mode == .touchID && !options.touchIDAvailable
                            Text(unavailable ? "Touch ID 不可用" : mode.choiceTitle).frame(maxWidth: .infinity)
                        }.disabled(!options.canSelect(mode))
                    }
                }
            }
            if options.mode == .touchID && !options.touchIDAvailable {
                Text("指纹暂不可用，无法开始调节。可撤销授权，改回每次由系统验证。")
            } else {
                Text(options.mode.explanation + "XTools 不读取、保存或上传系统密码。")
                    .font(.caption).workbenchSecondaryText()
            }
            if !controller.authorizationNote.isEmpty {
                Text(controller.authorizationNote).font(.callout).textSelection(.enabled)
            }
        }
        .tint(nil).padding(14).modifier(WorkbenchSurface(radius: 14))
        .confirmationDialog(pending == .administrator ? "撤销风扇授权并卸载服务？" : "启用「\(pending?.choiceTitle ?? "")」？",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible, presenting: pending) { mode in
            Button(mode == .administrator ? "撤销并卸载" : "授权安装并启用", role: mode == .administrator ? .destructive : nil) {
                controller.configureAuthorization(mode)
            }.disabled(!options.canSelect(mode))
            Button("取消", role: .cancel) {}
        } message: { mode in
            if mode == .administrator {
                Text("macOS 将请求管理员授权以移除本机风扇服务。之后每次调节均需系统授权。")
            } else {
                Text(mode.explanation + "macOS 将请求管理员授权以安装风扇服务。授权仅对本机当前用户和此版本有效，更新后需重新启用。XTools 不读取、保存或上传系统密码。")
            }
        }
    }
}

private struct FanReceiptView: View {
    let receipt: FanReceipt
    @State private var copied = false

    private var outcome: String {
        switch receipt.state {
        case .requested: return receipt.targetReadAt == nil ? "已请求增强，等待固件目标" : "增强会话进行中"
        case .returning: return "已请求交还系统"
        case .automatic: return "已确认系统自动（两次读回 0）"
        case .cancelled: return "授权已取消"
        case .interrupted: return "上次会话结束，最终状态未知"
        case .unconfirmed: return "操作结果未确认"
        }
    }

    private func display(_ value: Double?) -> String {
        value.map { String(format: "%.1f °C", $0) } ?? "未取得"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("最近控制回执").font(.headline)
                Spacer()
                Button(copied ? "已复制" : "复制报告") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    copied = board.setString(receipt.reportText, forType: .string)
                }.controlSize(.small).disabled(receipt.completedAt == nil)
            }
            Text("\(receipt.model) · " + receipt.fanIDs.map { "风扇 \($0 + 1)" }.joined(separator: "、"))
                .font(.caption).foregroundStyle(.secondary)
            Text("请求于 " + receipt.requestedAt.formatted(date: .abbreviated, time: .standard))
            if let minutes = receipt.minutes {
                Text("限时 \(minutes) 分钟 · " + receipt.fanIDs.compactMap { id in
                    receipt.targets[id].map { "风扇 \(id + 1) 目标 \($0) RPM" }
                }.joined(separator: "、"))
            }
            if let time = receipt.targetReadAt {
                LabeledContent("固件已读回目标", value: time.formatted(date: .omitted, time: .standard))
            }
            if let time = receipt.speedReadAt {
                LabeledContent("实测转速曾达到目标附近", value: time.formatted(date: .omitted, time: .standard))
                    .help("容差取 80 RPM 和目标的 3% 中较大者")
            }
            LabeledContent("控制状态", value: outcome)
            if let time = receipt.completedAt {
                LabeledContent("最后回执", value: time.formatted(date: .abbreviated, time: .standard))
            }
            if let temp = receipt.temperature {
                Divider()
                Text("增强期间温度").font(.headline)
                LabeledContent("前后实测变化", value: temp.changeDescription)
                LabeledContent("控制前 / 结束时", value: display(temp.start) + "  /  " + display(temp.end))
                LabeledContent("最低 / 最高", value: display(temp.minimum) + "  /  " + display(temp.maximum))
                ThermalTrace(points: temp.trace)
                Text("\(Int(temp.seconds.rounded())) 秒 · \(temp.samples) 次有效采样 · \(temp.missing) 次缺读。负载和环境也会影响前后差值。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if receipt.minutes != nil && receipt.completedAt != nil {
                Text("本次没有可核验的温度报告").font(.caption).foregroundStyle(.secondary)
            }
            if !receipt.detail.isEmpty {
                Text(receipt.detail).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
         .xtoolsOnChange(of: receipt) { _, _ in copied = false }
    }
}

private struct ThermalTrace: View {
    let points: [FanTemperaturePoint]
    var body: some View {
        if points.count >= 2, let start = points.first?.seconds, let end = points.last?.seconds, end > start {
            let low = points.map(\.celsius).min() ?? 0
            let high = points.map(\.celsius).max() ?? low
            let span = max(2, high - low)
            Canvas { ctx, size in
                var path = Path()
                for (index, sample) in points.enumerated() {
                    let x = (sample.seconds - start) / (end - start) * max(1, size.width - 4) + 2
                    let y = size.height / 2 - (sample.celsius - (high + low)/2) / span * (size.height - 6)
                    let point = CGPoint(x: x, y: y)
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                ctx.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }.frame(height: 34)
             .accessibilityLabel("温度趋势，最低 " + String(format: "%.1f", low) + "，最高 " + String(format: "%.1f", high) + " 摄氏度")
        }
    }
}

private struct FanWindowVisibility: NSViewRepresentable {
    let change: (Bool) -> Void
    final class Observer: NSView {
        var change: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(readVisibility),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            readVisibility()
        }

        @objc private func readVisibility() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                change?(window.occlusionState.contains(.visible) && !window.isMiniaturized)
            }
        }
    }

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.change = change
        return view
    }
    func updateNSView(_ view: Observer, context: Context) { view.change = change }
}
