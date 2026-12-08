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
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(14).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    HStack {
                        Text(sample.custom ? "温度采样暂时不可用" : "当前设备未提供已验证的芯片温度读数")
                            .font(.callout).foregroundStyle(.secondary)
                        if sample.custom { Button("重新读取测点", action: controller.retryObservation) }
                    }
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
         .onChange(of: receipt) { _, _ in copied = false }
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
