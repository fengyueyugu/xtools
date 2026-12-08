import SwiftUI

struct FanControlView: View {
    @StateObject private var controller = FanController.shared
    @State private var selected = -1
    @State private var custom = false
    @State private var rpm = 5000.0
    @State private var minutes = 5
    @State private var visible = false

    private var selectedFan: FanReading? { controller.snapshot?.fans.first { $0.id == selected } }
    private var controllable: Bool {
        guard let sample = controller.snapshot else { return false }
        let group = sample.fans.filter { selected == -1 || $0.id == selected }
        return !group.isEmpty && group.allSatisfy { $0.writable && $0.mode == 0 && $0.maximum > $0.minimum }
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
                if sample.fans.isEmpty {
                    Label("此设备未报告内置风扇", systemImage: "fan")
                } else {
                    ForEach(sample.fans) { fan in
                        HStack(spacing: 12) {
                            Image(systemName: "fanblades").font(.title2).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("风扇 \(fan.id + 1)").font(.headline)
                                Text(fan.modeLabel).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(fan.rpm >= 0 ? "实测 \(fan.rpm) RPM" : "实测转速未知")
                                    .font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                                if fan.target >= 0 { Text("固件目标 \(fan.target) RPM").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }

                    Picker("调节对象", selection: $selected) {
                        Text("全部风扇").tag(-1)
                        ForEach(sample.fans) { Text("风扇 \($0.id + 1)").tag($0.id) }
                    }.disabled(controller.busy)

                    if sample.custom, let fan = selectedFan, fan.maximum > fan.minimum {
                        Picker("增强方式", selection: $custom) {
                            Text("最高转速").tag(false)
                            Text("指定转速").tag(true)
                        }.pickerStyle(.segmented).disabled(controller.busy)
                        if custom {
                            HStack {
                                Slider(value: $rpm, in: Double(fan.minimum)...Double(fan.maximum), step: 1)
                                    .accessibilityLabel("目标转速").disabled(controller.busy)
                                Text("\(Int(rpm)) RPM").monospacedDigit().frame(minWidth: 76, alignment: .trailing)
                            }
                            Text("目标须高于当前系统需求。热负载上升时会提前恢复自动控制。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Picker("持续时间", selection: $minutes) {
                            ForEach([1, 5, 10, 30], id: \.self) { Text("\($0) 分钟").tag($0) }
                        }.fixedSize().disabled(controller.busy)
                        Spacer()
                        Button("恢复系统自动") { controller.automatic(index: selected) }
                            .disabled(!controller.mayStop && (controller.busy || !sample.fans.contains { (selected == -1 || $0.id == selected) && $0.mode == 1 }))
                        Button("增强散热") {
                            controller.boost(index: selected, rpm: custom && selectedFan != nil ? Int(rpm) : 0, minutes: minutes)
                        }.buttonStyle(.borderedProminent).disabled(controller.busy || !controllable)
                    }
                    Text("更改转速时需要管理员授权。到时、睡眠或退出 XTools 会交还系统控制。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("读取风扇…").controlSize(.small)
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
        .onAppear { visible = true; controller.observe() }
        .onDisappear { visible = false; controller.stopObserving() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            controller.stopObserving()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if visible { controller.observe() }
        }
        .onChange(of: selected) { _, _ in
            custom = false
            if let fan = selectedFan { rpm = Double(max(fan.minimum, min(fan.maximum, max(fan.target + 500, fan.maximum * 2 / 3)))) }
        }
    }
}

private struct FanReceiptView: View {
    let receipt: FanReceipt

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

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("最近控制回执").font(.headline)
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
            if !receipt.detail.isEmpty {
                Text(receipt.detail).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
    }
}
