import Foundation

/// The request and each hardware observation are separate facts. A parked firmware
/// controller (mode 3) or a mode read failure must never be reported as automatic.
struct FanReceipt: Codable, Equatable {
    enum State: String, Codable {
        case requested, returning, automatic, cancelled, unconfirmed, interrupted
    }

    let model: String
    let fanIDs: [Int]
    let targets: [Int: Int]
    let minutes: Int?
    let requestedAt: Date
    var targetReadAt: Date?
    var speedReadAt: Date?
    var completedAt: Date?
    var state = State.requested
    var detail = ""
    var temperature: FanTemperatureReport?
    var requestedTemperature: Double?

    init(model: String, fanIDs: [Int], targets: [Int:Int], minutes: Int?, now: Date = Date()) {
        self.model = model
        self.fanIDs = fanIDs.sorted()
        self.targets = targets
        self.minutes = minutes
        requestedAt = now
    }

    mutating func observe(_ snapshot: FanSnapshot, now: Date = Date()) {
        guard state == .requested, snapshot.model == model, !targets.isEmpty else { return }
        let confirmed = targets.allSatisfy { id, target in
            snapshot.fans.contains { $0.id == id && $0.mode == 1 && abs($0.target-target) <= 80 }
        }
        guard confirmed else { return }
        if targetReadAt == nil { targetReadAt = now }
        if speedReadAt == nil && targets.allSatisfy({ id, target in
            snapshot.fans.contains { $0.id == id && $0.rpm >= 0 && abs($0.rpm-target) <= max(80, target*3/100) }
        }) { speedReadAt = now }
    }

    var reportText: String {
        let temperatures = temperature.map { report in
            func degrees(_ value: Double?) -> String { value.map { String(format: "%.1f °C", $0) } ?? "未取得" }
            return [
                "芯片最高测点：控制前 " + degrees(report.start) + "，结束时 " + degrees(report.end),
                "实测变化：" + report.changeDescription,
                "最低 " + degrees(report.minimum) + "，最高 " + degrees(report.maximum),
                "观测 " + String(format: "%.1f 秒", report.seconds) + "，有效采样 " + String(report.samples) + " 次，缺读 " + String(report.missing) + " 次",
                "前后差值同时受系统负载和环境影响。"
            ]
        } ?? ["本次没有可核验的温度报告。"]
        let affected = fanIDs.map { id in
            let target = targets[id].map { " · 目标 \($0) RPM" } ?? ""
            return "风扇 \(id + 1)" + target
        }.joined(separator: "、")
        return (["XTools 风扇控制 · " + model, requestedAt.formatted(date: .abbreviated, time: .standard), affected]
            + temperatures + [detail]).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    mutating func finish(status: Int32, output: String, now: Date = Date()) {
        completedAt = now
        let rollback = "[XTools:restored=0]"
        var text = output
        temperature = FanTemperatureReport.extract(from: &text)
        detail = text.replacingOccurrences(of: rollback, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if output.contains(rollback) { state = .automatic }
        else if status != 0 && output.contains("(-128)") {
            state = .cancelled
            detail = output.hasPrefix("Touch ID") ? "Touch ID 验证已取消。" : "管理员授权已取消。"
        }
        else { state = .unconfirmed }
    }
}
