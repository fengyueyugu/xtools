import AppKit
import CoreGraphics
import Foundation

struct WorkspaceRunningProcess: Equatable, Hashable, Sendable {
    let pid: pid_t
    let bundleID: String
    let name: String
}

enum WorkspaceAppRestoreState: Equatable, Sendable {
    case running(pid: pid_t)
    case ambiguous(candidates: [WorkspaceRunningProcess])
    case launchable(appURL: URL)
    case notInstalled
}

struct WorkspaceAppPlanItem: Identifiable, Equatable, Sendable {
    var id: String { entry.bundleID }
    let entry: WorkspaceTemplate.AppEntry
    let state: WorkspaceAppRestoreState
    var selectedPID: pid_t?
    var shouldLaunch: Bool

    init(entry: WorkspaceTemplate.AppEntry, state: WorkspaceAppRestoreState) {
        self.entry = entry
        self.state = state
        switch state {
        case .running(let pid):
            self.selectedPID = pid
            self.shouldLaunch = false
        case .ambiguous:
            self.selectedPID = nil
            self.shouldLaunch = false
        case .launchable:
            self.selectedPID = nil
            self.shouldLaunch = true
        case .notInstalled:
            self.selectedPID = nil
            self.shouldLaunch = false
        }
    }
}

enum WorkspaceDisplaySelectionSource: Equatable, Sendable {
    case userSelected
    case templatePreferred
    case invocationFallback
    case primaryFallback
}

struct WorkspaceRestorePlan: Equatable {
    let id: UUID
    let template: WorkspaceTemplate
    let targetDisplay: MenuBarDisplay?
    let displaySource: WorkspaceDisplaySelectionSource
    let displayNotice: String?
    var items: [WorkspaceAppPlanItem]

    var hasActionableApps: Bool {
        items.contains { item in
            switch item.state {
            case .running: return true
            case .ambiguous: return item.selectedPID != nil
            case .launchable: return item.shouldLaunch
            case .notInstalled: return false
            }
        }
    }
}

struct WorkspaceLaunchOutcome: Equatable, Sendable {
    let bundleID: String
    let pid: pid_t?
    let error: String?
    let timedOut: Bool
}

struct WorkspaceRestoreEnvironment {
    let displays: () -> [MenuBarDisplay]
    let runningProcesses: () -> [WorkspaceRunningProcess]
    let installedAppURL: (String) -> URL?
    let openApplication: (URL, @escaping @Sendable (pid_t?, String?) -> Void) -> Void

    static func live() -> WorkspaceRestoreEnvironment {
        WorkspaceRestoreEnvironment(
            displays: {
                MainActor.assumeIsolated {
                    NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
                }
            },
            runningProcesses: {
                NSWorkspace.shared.runningApplications.compactMap { app in
                    guard app.activationPolicy == .regular, !app.isTerminated,
                          let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return nil }
                    return WorkspaceRunningProcess(
                        pid: app.processIdentifier,
                        bundleID: bundleID,
                        name: app.localizedName ?? bundleID
                    )
                }
            },
            installedAppURL: { bundleID in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            },
            openApplication: { url, completion in
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                config.addsToRecentItems = false
                NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
                    if let error {
                        completion(nil, error.localizedDescription)
                    } else if let app {
                        completion(app.processIdentifier, nil)
                    } else {
                        completion(nil, "应用未能返回进程标识。")
                    }
                }
            }
        )
    }
}

struct WorkspaceRestoreAppResult: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case placed
        case constrained
        case noPermission
        case windowChanged
        case fullscreen
        case skipped(String)
        case failed(String)
    }

    var id: String { bundleID }
    let bundleID: String
    let displayName: String
    let pid: pid_t?
    let status: Status
    let detail: String?

    var succeeded: Bool {
        status == .placed || status == .constrained
    }
}

struct WorkspaceRestoreReceipt: Equatable, Sendable {
    let planID: UUID
    let templateID: UUID
    let templateName: String
    let displayName: String?
    let compressed: Bool
    let results: [WorkspaceRestoreAppResult]
    let summary: String

    var failedBundleIDs: Set<String> {
        Set(results.filter { !$0.succeeded }.map(\.bundleID))
    }

    var succeededCount: Int {
        results.filter(\.succeeded).count
    }
}

struct WorkspaceWindowCandidate: Equatable, Sendable {
    let pid: pid_t
    let windowID: CGWindowID
    let isFullscreen: Bool
    let isFocusedOrMain: Bool
    let onCurrentSpace: Bool
    let frame: CGRect
}

enum WorkspaceWindowSelection {
    static func pick(from candidates: [WorkspaceWindowCandidate]) -> (candidate: WorkspaceWindowCandidate?, reason: String?) {
        let onSpace = candidates.filter(\.onCurrentSpace)
        guard !onSpace.isEmpty else {
            return (nil, "窗口不在当前桌面或已关闭")
        }
        let nonFullscreen = onSpace.filter { !$0.isFullscreen }
        if nonFullscreen.isEmpty {
            return (nil, "窗口仍处于系统全屏")
        }
        if nonFullscreen.count == 1 {
            return (nonFullscreen[0], nil)
        }
        let focused = nonFullscreen.filter(\.isFocusedOrMain)
        if focused.count == 1 {
            return (focused[0], nil)
        }
        return (nil, "检测到多个普通窗口，请先聚焦目标窗口后重试")
    }
}

struct WorkspaceRestoreSimulationDriver {
    let isTrusted: () -> Bool
    let currentDisplays: () -> [MenuBarDisplay]
    let candidatesForPID: (pid_t) -> [WorkspaceWindowCandidate]
    let moveWindow: (pid_t, CGWindowID, CGRect) -> CGRect?

    func execute(
        plan: WorkspaceRestorePlan,
        resolvedPIDs: [String: pid_t],
        targetDisplay: MenuBarDisplay
    ) -> WorkspaceRestoreReceipt {
        guard isTrusted() else {
            let results = plan.items.map { item in
                WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: resolvedPIDs[item.entry.bundleID],
                    status: .noPermission,
                    detail: "缺少辅助功能权限"
                )
            }
            return WorkspaceRestoreReceipt(
                planID: plan.id,
                templateID: plan.template.id,
                templateName: plan.template.name,
                displayName: targetDisplay.name,
                compressed: false,
                results: results,
                summary: "恢复未执行：缺少辅助功能权限。"
            )
        }

        let liveDisplays = currentDisplays()
        guard liveDisplays.contains(where: { $0.id == targetDisplay.id }) else {
            let results = plan.items.map { item in
                WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: resolvedPIDs[item.entry.bundleID],
                    status: .failed("目标显示器已断开"),
                    detail: "目标显示器已断开"
                )
            }
            return WorkspaceRestoreReceipt(
                planID: plan.id,
                templateID: plan.template.id,
                templateName: plan.template.name,
                displayName: targetDisplay.name,
                compressed: false,
                results: results,
                summary: "目标显示器已断开，未移动任何窗口。"
            )
        }

        let resolvedLayout = WorkspaceLayoutMapping.resolve(
            plan.template,
            pidsByBundleID: resolvedPIDs,
            display: targetDisplay
        )
        let primaryHeight = WindowGatherGeometry.primaryDisplayHeight(screens: liveDisplays.map(\.frame))
        let stageAX = WindowGatherGeometry.appKitToAX(resolvedLayout.stageAppKitFrame, primaryHeight: primaryHeight)
        let regionFrames = resolvedLayout.layout.frames(in: stageAX)

        var outcomes: [WorkspaceRestoreAppResult] = []
        for item in plan.items {
            guard let pid = resolvedPIDs[item.entry.bundleID] else {
                let reason: String
                switch item.state {
                case .notInstalled: reason = "应用未安装"
                case .ambiguous: reason = "存在多个同标识进程，未选择具体实例"
                case .launchable: reason = item.shouldLaunch ? "应用启动未完成" : "用户未勾选启动"
                case .running: reason = "应用已退出"
                }
                outcomes.append(.init(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: nil,
                    status: .skipped(reason),
                    detail: reason
                ))
                continue
            }

            let candidates = candidatesForPID(pid)
            let picked = WorkspaceWindowSelection.pick(from: candidates)
            guard let candidate = picked.candidate else {
                let reason = picked.reason ?? "窗口已变化"
                let status: WorkspaceRestoreAppResult.Status = reason.contains("全屏") ? .fullscreen : .windowChanged
                outcomes.append(.init(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: status,
                    detail: reason
                ))
                continue
            }

            let slot: CGRect
            if resolvedLayout.mode == .maximized {
                slot = stageAX
            } else {
                let regionIndex = resolvedLayout.layout.region(for: pid)
                slot = regionFrames.indices.contains(regionIndex) ? regionFrames[regionIndex] : stageAX
            }

            guard let actual = moveWindow(pid, candidate.windowID, slot) else {
                outcomes.append(.init(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .windowChanged,
                    detail: "窗口在移动前失效或已切换桌面"
                ))
                continue
            }

            let exact = WindowGatherAX.matches(actual, intended: slot)
            outcomes.append(.init(
                bundleID: item.entry.bundleID,
                displayName: item.entry.displayName,
                pid: pid,
                status: exact ? .placed : .constrained,
                detail: exact ? nil : "应用受最小/最大窗口尺寸限制"
            ))
        }

        let ok = outcomes.filter(\.succeeded).count
        return WorkspaceRestoreReceipt(
            planID: plan.id,
            templateID: plan.template.id,
            templateName: plan.template.name,
            displayName: targetDisplay.name,
            compressed: resolvedLayout.compressed,
            results: outcomes,
            summary: "已恢复 \(ok)/\(outcomes.count) 个应用到「\(targetDisplay.name)」。"
        )
    }
}

final class WorkspaceRestorePlanner {
    private let environment: WorkspaceRestoreEnvironment
    private var launchGeneration: UInt64 = 0

    init(environment: WorkspaceRestoreEnvironment = .live()) {
        self.environment = environment
    }

    func preview(
        _ template: WorkspaceTemplate,
        invocationDisplayID: String? = nil,
        preferredDisplayOverrideID: String? = nil
    ) -> WorkspaceRestorePlan {
        let displays = environment.displays()
        let selected: MenuBarDisplay?
        let source: WorkspaceDisplaySelectionSource
        var notice: String?

        if let overrideID = preferredDisplayOverrideID,
           let match = displays.first(where: { $0.id == overrideID }) {
            selected = match
            source = .userSelected
        } else if let templateDisplayID = template.preferredDisplayID,
                  let match = displays.first(where: { $0.id == templateDisplayID }) {
            selected = match
            source = .templatePreferred
        } else if let invocationID = invocationDisplayID,
                  let match = displays.first(where: { $0.id == invocationID }) {
            selected = match
            source = .invocationFallback
            if template.preferredDisplayID != nil {
                notice = "原模板显示器未连接，已改用当前显示器「\(match.name)」。"
            }
        } else if let primary = displays.first {
            selected = primary
            source = .primaryFallback
            if template.preferredDisplayID != nil {
                notice = "原模板显示器未连接，已改用主显示器「\(primary.name)」。"
            }
        } else {
            selected = nil
            source = .primaryFallback
            notice = "当前没有可用的显示器。"
        }

        let running = environment.runningProcesses()
        let grouped = Dictionary(grouping: running, by: \.bundleID)
        let items: [WorkspaceAppPlanItem] = template.apps.map { entry in
            let matches = grouped[entry.bundleID] ?? []
            if matches.count == 1 {
                return WorkspaceAppPlanItem(entry: entry, state: .running(pid: matches[0].pid))
            } else if matches.count > 1 {
                return WorkspaceAppPlanItem(entry: entry, state: .ambiguous(candidates: matches))
            } else if let url = environment.installedAppURL(entry.bundleID) {
                return WorkspaceAppPlanItem(entry: entry, state: .launchable(appURL: url))
            } else {
                return WorkspaceAppPlanItem(entry: entry, state: .notInstalled)
            }
        }

        return WorkspaceRestorePlan(
            id: UUID(),
            template: template,
            targetDisplay: selected,
            displaySource: source,
            displayNotice: notice,
            items: items
        )
    }

    func refreshIfDisplayDisconnected(
        _ plan: WorkspaceRestorePlan,
        invocationDisplayID: String? = nil
    ) -> WorkspaceRestorePlan {
        let displays = environment.displays()
        if let target = plan.targetDisplay, displays.contains(target) { return plan }
        if displays.isEmpty && plan.targetDisplay == nil { return plan }
        return replan(plan, invocationDisplayID: invocationDisplayID,
                      preferredDisplayOverrideID: plan.targetDisplay?.id,
                      notice: "显示器或可用范围已变化，请重新确认布局。")
    }

    func replan(_ prior: WorkspaceRestorePlan, invocationDisplayID: String? = nil,
                preferredDisplayOverrideID: String? = nil, notice: String? = nil) -> WorkspaceRestorePlan {
        let next = preview(prior.template, invocationDisplayID: invocationDisplayID,
                           preferredDisplayOverrideID: preferredDisplayOverrideID)
        var items = next.items
        for index in items.indices {
            guard let old = prior.items.first(where: { $0.id == items[index].id }) else { continue }
            switch items[index].state {
            case .ambiguous(let processes):
                if let pid = old.selectedPID, processes.contains(where: { $0.pid == pid }) {
                    items[index].selectedPID = pid
                }
            case .launchable:
                // Never silently opt in to a launch that wasn't part of the last preview.
                if case .launchable = old.state { items[index].shouldLaunch = old.shouldLaunch }
                else { items[index].shouldLaunch = false }
            default: break
            }
        }
        return WorkspaceRestorePlan(id: next.id, template: next.template, targetDisplay: next.targetDisplay,
            displaySource: next.displaySource, displayNotice: next.displayNotice ?? notice, items: items)
    }

    private final class LaunchBatchState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var pending: Set<String>
        private var outcomes: [String: WorkspaceLaunchOutcome] = [:]
        private var continuation: CheckedContinuation<[String: WorkspaceLaunchOutcome], Never>?
        private let timeoutSeconds: TimeInterval

        init(
            pending: Set<String>,
            timeoutSeconds: TimeInterval,
            continuation: CheckedContinuation<[String: WorkspaceLaunchOutcome], Never>
        ) {
            self.pending = pending
            self.timeoutSeconds = timeoutSeconds
            self.continuation = continuation
        }

        func record(bundleID: String, pid: pid_t?, error: String?, isCurrentGeneration: () -> Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished, isCurrentGeneration(), pending.remove(bundleID) != nil else { return false }
            outcomes[bundleID] = WorkspaceLaunchOutcome(
                bundleID: bundleID,
                pid: pid,
                error: error,
                timedOut: false
            )
            if pending.isEmpty {
                finishLocked()
                return true
            }
            return false
        }

        func timeout() {
            lock.lock()
            defer { lock.unlock() }
            finishLocked()
        }

        private func finishLocked() {
            guard !finished else { return }
            finished = true
            for bundleID in pending {
                outcomes[bundleID] = WorkspaceLaunchOutcome(
                    bundleID: bundleID,
                    pid: nil,
                    error: "启动超时（超过 \(Int(timeoutSeconds.rounded())) 秒）。",
                    timedOut: true
                )
            }
            let result = outcomes
            let cont = continuation
            continuation = nil
            cont?.resume(returning: result)
        }
    }

    func launchConfirmedApps(
        in plan: WorkspaceRestorePlan,
        timeoutSeconds: TimeInterval = 5.0
    ) async -> [String: WorkspaceLaunchOutcome] {
        launchGeneration &+= 1
        let activeGeneration = launchGeneration

        let targets: [(bundleID: String, url: URL)] = plan.items.compactMap { item in
            guard case .launchable(let url) = item.state, item.shouldLaunch else { return nil }
            return (item.entry.bundleID, url)
        }
        guard !targets.isEmpty else { return [:] }

        return await withCheckedContinuation { continuation in
            let state = LaunchBatchState(
                pending: Set(targets.map(\.bundleID)),
                timeoutSeconds: timeoutSeconds,
                continuation: continuation
            )

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            timer.schedule(deadline: DispatchTime.now() + max(0.05, timeoutSeconds))
            timer.setEventHandler {
                state.timeout()
                timer.cancel()
            }
            timer.resume()

            var launchedBundles = Set<String>()
            for target in targets {
                guard launchedBundles.insert(target.bundleID).inserted else { continue }
                environment.openApplication(target.url) { [weak self] pid, error in
                    let done = state.record(bundleID: target.bundleID, pid: pid, error: error) {
                        guard let self else { return false }
                        return self.launchGeneration == activeGeneration
                    }
                    if done { timer.cancel() }
                }
            }
        }
    }
}
