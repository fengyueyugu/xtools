import AppKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

@MainActor
final class PowerSleepController: ObservableObject {
    @Published private(set) var mode: PowerMode = .travelSleep
    @Published private(set) var powerSnapshot: PowerSourceSnapshot = .current()
    @Published private(set) var userBlockers: [SleepBlockerItem] = []
    @Published private(set) var systemBlockers: [SleepBlockerItem] = []
    @Published private(set) var suspendedAgents: [SuspendedLaunchAgent] = []
    @Published private(set) var isScanning = false
    @Published private(set) var statusBanner: String?
    @Published private(set) var statusIsWarning = false

    @Published var allowDisplayAutoSleep: Bool {
        didSet {
            defaults.set(allowDisplayAutoSleep, forKey: "power.allowDisplayAutoSleep")
            if mode == .serverAwake { refreshAssertion() }
        }
    }
    @Published var privacyBlackoutEnabled: Bool {
        didSet {
            defaults.set(privacyBlackoutEnabled, forKey: "power.privacyBlackoutEnabled")
            if !privacyBlackoutEnabled && blackout.isBlackedOut {
                blackout.restore(triggeredByLocalKey: false)
            }
        }
    }
    @Published var wakeMode: PowerWakeMode {
        didSet {
            defaults.set(wakeMode.rawValue, forKey: "power.wakeMode")
            blackout.wakeMode = wakeMode
        }
    }
    @Published var unplugSafetyFallback: Bool {
        didSet {
            defaults.set(unplugSafetyFallback, forKey: "power.unplugSafetyFallback")
            evaluateSafetyFallback()
        }
    }
    @Published var lowBatteryThreshold: Int {
        didSet {
            let clamped = min(40, max(15, lowBatteryThreshold))
            if clamped != lowBatteryThreshold { lowBatteryThreshold = clamped; return }
            defaults.set(clamped, forKey: "power.lowBatteryThreshold")
            evaluateSafetyFallback()
        }
    }

    let blackout = DisplayBlackoutController()
    let clamshell = ClamshellLeaseController()

    private let defaults: UserDefaults
    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false
    private var powerRunLoopSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var pendingForceCheckTasks: [Int32: Task<Void, Never>] = [:]

    var summaryStatus: String {
        switch mode {
        case .travelSleep:
            if userBlockers.isEmpty { return "出行休眠 · 就绪" }
            return "出行休眠 · \(userBlockers.count) 项阻止"
        case .serverAwake:
            if blackout.isBlackedOut { return "服务器常驻 · 黑屏防偷窥" }
            if clamshell.isActive { return "服务器常驻 · 合盖不休眠" }
            return "服务器常驻"
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.allowDisplayAutoSleep = (defaults.object(forKey: "power.allowDisplayAutoSleep") as? Bool) ?? true
        self.privacyBlackoutEnabled = (defaults.object(forKey: "power.privacyBlackoutEnabled") as? Bool) ?? false
        self.wakeMode = PowerWakeMode(rawValue: defaults.string(forKey: "power.wakeMode") ?? "") ?? .tripleEscape
        self.unplugSafetyFallback = (defaults.object(forKey: "power.unplugSafetyFallback") as? Bool) ?? true
        let savedThreshold = defaults.integer(forKey: "power.lowBatteryThreshold")
        self.lowBatteryThreshold = savedThreshold >= 15 && savedThreshold <= 40 ? savedThreshold : 25

        blackout.wakeMode = wakeMode
        blackout.onRestoredByLocalKey = { [weak self] in
            self?.statusBanner = "检测到本地物理键盘唤醒，屏幕已恢复亮屏。"
            self?.statusIsWarning = false
        }

        installPowerSourceObserver()
        refreshStatus()
    }

    func setMode(_ next: PowerMode) {
        guard mode != next else {
            if next == .travelSleep { scanBlockers() }
            return
        }
        mode = next
        switch next {
        case .travelSleep:
            releaseAssertion()
            blackout.restore(triggeredByLocalKey: false)
            if clamshell.isActive { clamshell.disable() }
            statusBanner = "已切换至出行休眠模式：已释放防休眠断言并恢复系统休眠。"
            statusIsWarning = false
            scanBlockers()
            startPolling(interval: 5.0)
        case .serverAwake:
            refreshAssertion()
            statusBanner = "已开启服务器常驻：系统与网络保持在线，显示器按节能策略自动关闭。"
            statusIsWarning = false
            refreshPowerSnapshot()
            startPolling(interval: 3.0)
        }
    }

    func refreshStatus() {
        refreshPowerSnapshot()
        if mode == .travelSleep {
            scanBlockers()
        }
    }

    func scanBlockers() {
        isScanning = true
        let result = SleepBlockerScanner.scanCurrent()
        let prevForce = Set(userBlockers.filter(\.needsForceQuit).map(\.pid))
        userBlockers = result.userBlockers.map { item in
            var copy = item
            if prevForce.contains(item.pid) { copy.needsForceQuit = true }
            return copy
        }
        systemBlockers = result.systemBlockers
        isScanning = false
    }

    func quitBlocker(_ item: SleepBlockerItem, force: Bool = false) {
        guard !item.isSystemProcess else { return }
        let currentUID = getuid()
        var pausedAgentLabels: [String] = []

        // 1. If backed by a user LaunchAgent (KeepAlive), boot it out first so launchd does NOT respawn it.
        let launchdMap = SleepBlockerScanner.readUserLaunchdPIDMap()
        var targetPIDs: Set<Int32> = [item.pid]
        if let appURL = item.appBundleURL {
            for p in SleepBlockerScanner.userPIDs(inAppBundle: appURL, currentUID: currentUID) {
                targetPIDs.insert(p)
            }
        }

        var agentLabelsToBootout: Set<String> = []
        if let label = item.launchAgentLabel {
            agentLabelsToBootout.insert(label)
        }
        for pid in targetPIDs {
            if let label = launchdMap[pid], !label.hasPrefix("application.") {
                agentLabelsToBootout.insert(label)
            }
        }

        for label in agentLabelsToBootout {
            let plist = (label == item.launchAgentLabel ? item.launchAgentPlistPath : nil)
                ?? SleepBlockerScanner.findUserLaunchAgentPlist(label: label)
            if bootoutUserLaunchAgent(label: label, uid: currentUID) {
                pausedAgentLabels.append(label)
                let record = SuspendedLaunchAgent(label: label, plistPath: plist, appDisplayName: item.displayName)
                if !suspendedAgents.contains(where: { $0.label == label }) {
                    suspendedAgents.append(record)
                }
            }
        }

        // 2. Quit enclosing macOS host application(s) first so they stop respawning extensions/helpers.
        if let appURL = item.appBundleURL {
            let stdPath = appURL.standardizedFileURL.path
            for running in NSWorkspace.shared.runningApplications {
                guard let runningURL = running.bundleURL?.standardizedFileURL,
                      runningURL.path == stdPath || runningURL.path.hasPrefix(stdPath + "/") else { continue }
                _ = force ? running.forceTerminate() : running.terminate()
            }
        } else if let app = NSRunningApplication(processIdentifier: item.pid) {
            _ = force ? app.forceTerminate() : app.terminate()
        }

        // 3. Signal all remaining user-owned processes in the same app bundle family.
        var permissionDenied = false
        for pid in targetPIDs {
            let rc = kill(pid, force ? SIGKILL : SIGTERM)
            if rc != 0 && errno == EPERM {
                permissionDenied = true
            }
        }

        if permissionDenied {
            statusBanner = "部分进程无权限退出（「\(item.displayName)」），可能受系统保护。"
            statusIsWarning = true
        } else if !pausedAgentLabels.isEmpty {
            statusBanner = "已退出「\(item.displayName)」全组进程并暂停常驻服务（\(pausedAgentLabels.joined(separator: "、"))），防止装包后自动拉起。"
            statusIsWarning = false
        } else if targetPIDs.count > 1 {
            statusBanner = "已向「\(item.displayName)」及 \(targetPIDs.count) 个关联进程发送\(force ? "强制" : "")退出信号。"
            statusIsWarning = false
        }

        // 4. Two-stage verification (1.5s & 3.5s) to detect any stubborn respawn before user closes the lid.
        pendingForceCheckTasks[item.pid]?.cancel()
        let watchedPID = item.pid
        let watchedAppURL = item.appBundleURL
        pendingForceCheckTasks[watchedPID] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self else { return }
            self.scanBlockers()
            let stillPresent = self.userBlockers.contains { b in
                b.pid == watchedPID || (watchedAppURL != nil && b.appBundleURL == watchedAppURL)
            }
            if stillPresent {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.scanBlockers()
                for idx in self.userBlockers.indices {
                    let b = self.userBlockers[idx]
                    if b.pid == watchedPID || (watchedAppURL != nil && b.appBundleURL == watchedAppURL) {
                        self.userBlockers[idx].needsForceQuit = true
                    }
                }
            }
        }
    }

    func restoreSuspendedAgents() {
        let uid = getuid()
        var restored: [String] = []
        var remaining: [SuspendedLaunchAgent] = []
        for agent in suspendedAgents {
            if let plist = agent.plistPath, bootstrapUserLaunchAgent(plistPath: plist, uid: uid) {
                restored.append(agent.appDisplayName)
            } else {
                remaining.append(agent)
            }
        }
        suspendedAgents = remaining
        if !restored.isEmpty {
            statusBanner = "已恢复后台常驻服务：\(restored.joined(separator: "、"))。"
            statusIsWarning = false
        }
    }

    @discardableResult
    private func bootoutUserLaunchAgent(label: String, uid: uid_t) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["bootout", "gui/\(uid)/\(label)"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    @discardableResult
    private func bootstrapUserLaunchAgent(plistPath: String, uid: uid_t) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["bootstrap", "gui/\(uid)", plistPath]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    func quitAllUserBlockers() {
        let targets = userBlockers
        guard !targets.isEmpty else { return }
        for item in targets {
            quitBlocker(item, force: false)
        }
        statusBanner = "已向 \(targets.count) 个阻止休眠的应用发送退出请求。"
        statusIsWarning = false
    }

    func sleepDisplayNow() {
        runPmset(["displaysleepnow"])
        statusBanner = "已立即熄灭显示器，后台任务继续运行。"
        statusIsWarning = false
    }

    func sleepSystemNow() {
        if mode == .serverAwake { setMode(.travelSleep) }
        runPmset(["sleepnow"])
    }

    func togglePrivacyBlackoutNow() {
        if blackout.isBlackedOut {
            blackout.restore(triggeredByLocalKey: false)
            statusBanner = "已退出隐私黑屏，内建屏已恢复亮屏。"
            statusIsWarning = false
        } else {
            if mode != .serverAwake { setMode(.serverAwake) }
            privacyBlackoutEnabled = true
            let ok = blackout.activate()
            statusBanner = blackout.lastNotice
            statusIsWarning = !ok
        }
    }

    func setClamshellKeepAwake(_ enabled: Bool) {
        if !enabled {
            clamshell.disable()
            statusBanner = "已关闭合盖不休眠，看门狗正在恢复系统默认休眠。"
            statusIsWarning = false
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                self?.refreshPowerSnapshot()
            }
            return
        }

        refreshPowerSnapshot()
        if unplugSafetyFallback && powerSnapshot.hasBattery && !powerSnapshot.isOnACPower {
            statusBanner = "当前为电池供电且已开启「拔电自动熔断」，请接通电源适配器后再启用合盖不休眠。"
            statusIsWarning = true
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.clamshell.enable()
            self.refreshPowerSnapshot()
            if ok {
                self.statusBanner = "已启用合盖不休眠（SleepDisabled = 1），独立看门狗守护中。"
                self.statusIsWarning = false
            } else {
                self.statusBanner = self.clamshell.lastError ?? "未能启用合盖不休眠。"
                self.statusIsWarning = true
            }
        }
    }

    func shutdown() {
        pollTimer?.invalidate()
        pollTimer = nil
        for (_, task) in pendingForceCheckTasks { task.cancel() }
        pendingForceCheckTasks.removeAll()
        removePowerSourceObserver()
        releaseAssertion()
        blackout.restore(triggeredByLocalKey: false)
        clamshell.disable()
    }

    // MARK: - Assertions & Safety Fallback

    private func refreshAssertion() {
        releaseAssertion()
        guard mode == .serverAwake else { return }
        let type: CFString = allowDisplayAutoSleep
            ? (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString)
            : (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString)
        var id: IOPMAssertionID = 0
        let kr = IOPMAssertionCreateWithName(
            type,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "XTools 服务器常驻模式" as CFString,
            &id
        )
        if kr == kIOReturnSuccess {
            assertionID = id
            hasAssertion = true
        }
    }

    private func releaseAssertion() {
        if hasAssertion {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            hasAssertion = false
        }
    }

    func refreshPowerSnapshot() {
        powerSnapshot = PowerSourceSnapshot.current()
        evaluateSafetyFallback()
    }

    /// Evaluates AC unplug & low-battery safety cutoffs; testable directly with injected snapshots.
    @discardableResult
    func evaluateSafetyFallback(snapshot overrideSnapshot: PowerSourceSnapshot? = nil) -> Bool {
        let snap = overrideSnapshot ?? powerSnapshot
        guard mode == .serverAwake else { return false }

        if unplugSafetyFallback && clamshell.isActive && snap.hasBattery && !snap.isOnACPower {
            clamshell.disable()
            setMode(.travelSleep)
            statusBanner = "检测到拔掉电源！安全熔断已触发：自动撤销合盖不休眠并切回出行休眠，防止装包发热。"
            statusIsWarning = true
            return true
        }

        if snap.hasBattery, !snap.isOnACPower, let pct = snap.batteryPercent, pct <= lowBatteryThreshold {
            clamshell.disable()
            setMode(.travelSleep)
            statusBanner = "电池电量已降至 \(pct)%（≤ \(lowBatteryThreshold)%），安全熔断已自动切回出行休眠。"
            statusIsWarning = true
            return true
        }
        return false
    }

    private func startPolling(interval: TimeInterval) {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshPowerSnapshot() }
        }
    }

    private func installPowerSourceObserver() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let ctrl = Unmanaged<PowerSleepController>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in ctrl.refreshPowerSnapshot() }
        }, context)?.takeRetainedValue() {
            powerRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func removePowerSourceObserver() {
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerRunLoopSource = nil
        }
    }

    private func runPmset(_ args: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            proc.arguments = args
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
        }
    }
}
