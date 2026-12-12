import Foundation

struct UpdateActivityState: Equatable, Sendable {
    var screenshotBusy: Bool = false
    var windowGatherBusy: Bool = false
    var windowGatherHasActiveGroups: Bool = false
    var pinnedScreenshotCount: Int = 0
    var shelfItemCount: Int = 0
    var ocrPreviewOpen: Bool = false
    var shortRecordingActiveOrReview: Bool = false
    var finderTransferActive: Bool = false
    var fanAuthorizationActive: Bool = false
    var powerSessionActive: Bool = false
    var configMigrationActive: Bool = false
    var workbenchFocused: Bool = false

    var blockingReasons: [String] {
        var reasons: [String] = []
        if screenshotBusy { reasons.append("正在截屏或取字") }
        if windowGatherBusy { reasons.append("正在汇聚或恢复窗口") }
        if windowGatherHasActiveGroups { reasons.append("存在活跃窗口汇聚分组") }
        if pinnedScreenshotCount > 0 { reasons.append("存在 \(pinnedScreenshotCount) 张钉图") }
        if shelfItemCount > 0 { reasons.append("暂存架尚有 \(shelfItemCount) 项未清空") }
        if ocrPreviewOpen { reasons.append("OCR 识别预览尚未关闭") }
        if shortRecordingActiveOrReview { reasons.append("短录屏正在录制或预览") }
        if finderTransferActive { reasons.append("Finder 文件传输正在进行") }
        if fanAuthorizationActive { reasons.append("风扇控制会话正在运行") }
        if powerSessionActive { reasons.append("请先恢复屏幕亮度，关闭合盖常驻并切回出行休眠") }
        if configMigrationActive { reasons.append("配置迁移事务正在进行") }
        if workbenchFocused { reasons.append("工作台窗口处于前台焦点") }
        return reasons
    }

    var isIdleForAutoInstall: Bool {
        blockingReasons.isEmpty
    }
}

@MainActor
final class UpdateReadiness {
    nonisolated static let defaultIdleThresholdSeconds: TimeInterval = 30.0

    let idleThresholdSeconds: TimeInterval
    private let clock: () -> TimeInterval
    private let stateProvider: () -> UpdateActivityState
    private var idleSince: TimeInterval?

    init(
        idleThresholdSeconds: TimeInterval = UpdateReadiness.defaultIdleThresholdSeconds,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        stateProvider: @escaping () -> UpdateActivityState
    ) {
        self.idleThresholdSeconds = idleThresholdSeconds
        self.clock = clock
        self.stateProvider = stateProvider
    }

    func currentBlockingReasons(excludingWorkbenchFocus: Bool = false) -> [String] {
        var current = stateProvider()
        if excludingWorkbenchFocus { current.workbenchFocused = false }
        return current.blockingReasons
    }

    /// Evaluates whether the app has stayed completely idle (including stateful sessions) for >= idleThresholdSeconds.
    func evaluateReadyForAutoInstall() -> Bool {
        let state = stateProvider()
        guard state.isIdleForAutoInstall else {
            idleSince = nil
            return false
        }
        let now = clock()
        if let start = idleSince {
            return (now - start) >= idleThresholdSeconds
        } else {
            idleSince = now
            return idleThresholdSeconds <= 0
        }
    }

    func reset() {
        idleSince = nil
    }
}
