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
                                Text(fan.rpm >= 0 ? "\(fan.rpm) RPM" : "转速未知")
                                    .font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                                if fan.target >= 0 { Text("目标 \(fan.target) RPM").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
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
            if controller.targetConfirmed {
                Label("硬件已确认目标转速", systemImage: "checkmark.circle")
            } else if !controller.message.isEmpty {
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
