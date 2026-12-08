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

    mutating func finish(status: Int32, output: String, now: Date = Date()) {
        completedAt = now
        let rollback = "[XTools:restored=0]"
        detail = output.replacingOccurrences(of: rollback, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if output.contains(rollback) { state = .automatic }
        else if status != 0 && output.contains("(-128)") { state = .cancelled; detail = "管理员授权已取消。" }
        else { state = .unconfirmed }
    }
}
