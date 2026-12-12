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
    @Published private(set) var scanSucceeded = false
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
    let clamshell: ClamshellLeaseController

    private let defaults: UserDefaults
    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false
    private var powerRunLoopSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var pendingForceCheckTasks: [Int32: Task<Void, Never>] = [:]
    private var detailsTask: Task<Void, Never>?
    private static let suspendedKey = "power.suspendedAgents"
    private var leaseTask: Task<Void, Never>?
    private var lastAC: Bool?
    private var pageVisible = false
    private var stopped = false

    var hasActiveSession: Bool {
        mode == .serverAwake || blackout.needsRestore || leaseTask != nil || clamshell.hasSession
    }

    var sleepIssue: String? {
        if clamshell.restoreDelayed { return "系统未能恢复休眠，正在重试。请先保持开盖。" }
        if clamshell.hasSession { return "合盖设置尚未恢复" }
        if powerSnapshot.sleepDisabled == true { return "系统已禁用休眠，请检查电源设置" }
        if powerSnapshot.sleepDisabled == nil { return "暂时无法确认系统休眠开关" }
        if !scanSucceeded { return "无法读取休眠阻止项，请重新扫描" }
        return nil
    }

    var blockerCount: Int { Set(userBlockers.map(\.pid)).count }

    var summaryStatus: String {
        switch mode {
        case .travelSleep:
            if let sleepIssue { return sleepIssue }
            if userBlockers.isEmpty { return "出行休眠 · 未发现用户应用阻止" }
            return "出行休眠 · \(blockerCount) 个应用"
        case .serverAwake:
            if blackout.isBlackedOut { return "服务器常驻 · 黑屏防偷窥" }
            if clamshell.isActive { return "服务器常驻 · 合盖不休眠" }
            return "服务器常驻"
        }
    }

    init(defaults: UserDefaults = .standard, clamshell: ClamshellLeaseController? = nil) {
        self.defaults = defaults
        self.clamshell = clamshell ?? ClamshellLeaseController()
        if let data = defaults.data(forKey: Self.suspendedKey),
           let saved = try? JSONDecoder().decode([SuspendedLaunchAgent].self, from: data) {
            suspendedAgents = saved
        }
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

        blackout.onFailure = { [weak self] message in self?.warn(message) }
        installPowerSourceObserver()
        scanBlockers()
    }

    private func warn(_ message: String) {
        statusBanner = message
        statusIsWarning = true
    }

    func setPageVisible(_ visible: Bool) {
        pageVisible = visible
        if visible { refreshStatus() }
        else { detailsTask?.cancel(); detailsTask = nil }
        updatePolling()
    }

    func setMode(_ next: PowerMode) {
        guard !stopped else { return }
        guard mode != next else {
            if next == .travelSleep { refreshStatus() }
            return
        }
        mode = next
        statusIsWarning = false
        switch next {
        case .travelSleep:
            releaseAssertion()
            cancelLease()
            lastAC = nil
            let restored = blackout.restore()
            powerSnapshot = .current()
            if restored {
                if clamshell.isActive { warn(clamshell.lastError ?? "合盖设置尚未恢复。") }
                else { statusBanner = "已切回出行休眠，已释放 XTools 的常驻请求。" }
            }
            scanBlockers()
        case .serverAwake:
            refreshPowerSnapshot()
            guard mode == .serverAwake else { return }
            refreshAssertion()
            guard hasAssertion else { return }
            statusBanner = allowDisplayAutoSleep ? "已开启服务器常驻，显示器可自动熄灭。" : "已开启服务器常驻，显示器保持亮屏。"
        }
        updatePolling()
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
        scanSucceeded = result.succeeded
        let previous = userBlockers
        userBlockers = result.userBlockers.map { item in
            var copy = item
            if let prior = previous.first(where: { $0.matchesProcess(item) }) {
                copy.forceMembers = prior.forceMembers
                copy.relatedPIDCount = prior.relatedPIDCount
                copy.launchAgentLabel = prior.launchAgentLabel
                copy.launchAgentPlistPath = prior.launchAgentPlistPath
            }
            return copy
        }
        systemBlockers = result.systemBlockers
        isScanning = false
        guard pageVisible, detailsTask == nil, !userBlockers.isEmpty else { return }
        let items = result.userBlockers
        detailsTask = Task { [weak self] in
            let details = await Task.detached(priority: .utility) { SleepBlockerScanner.withServiceDetails(items) }.value
            guard let self, !Task.isCancelled else { return }
            self.detailsTask = nil
            for item in details {
                guard let i = self.userBlockers.firstIndex(where: { $0.matchesProcess(item) }) else { continue }
                var updated = item
                updated.forceMembers = self.userBlockers[i].forceMembers
                if updated != self.userBlockers[i] { self.userBlockers[i] = updated }
            }
        }
    }

    func quitBlocker(_ item: SleepBlockerItem, force: Bool = false) {
        guard mode == .travelSleep, !item.isSystemProcess else { return }
        scanBlockers()
        guard requestExit(item, force: force) else {
            warn("未退出「\(item.displayName)」。请确认它仍在阻止休眠，或从应用内退出。")
            return
        }
        statusIsWarning = false
        statusBanner = "已向「\(item.displayName)」发送退出请求。"
    }

    private func requestExit(_ item: SleepBlockerItem, force: Bool) -> Bool {
        // Never use the PID from a stale row alone. A rejected normal app quit
        // must not fall through to a signal that bypasses its save dialog.
        guard !stopped, let match = userBlockers.first(where: { $0.matchesProcess(item) }),
              !force || match.needsForceQuit, item.pid != getpid(),
              let process = SleepBlockerScanner.processIdentity(for: item.pid),
              process.uid == getuid(), process.started == item.started else { return false }
        let pid = item.pid
        let currentUID = getuid()

        var family: Set<Int32> = [pid]
        if let url = match.appBundleURL {
            guard url.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else { return false }
            family.formUnion(SleepBlockerScanner.userPIDs(inAppBundle: url))
        }
        let targets = family.compactMap { member -> (Int32, UInt64, String)? in
            guard member >= 100, member != getpid(), let info = SleepBlockerScanner.processIdentity(for: member),
                  info.uid == currentUID, let path = SleepBlockerScanner.processPath(for: member),
                  SleepBlockerScanner.enclosingAppURL(for: path) == match.appBundleURL else { return nil }
            return (member, info.started, path)
        }
        guard targets.contains(where: { $0.0 == pid && $0.1 == match.started }) else { return false }
        let members = Dictionary(uniqueKeysWithValues: targets.map { ($0.0, $0.1) })
        // Force may affect only processes that received the previous quit request.
        // A newly launched host or a reused PID requires a fresh normal quit.
        if force && !members.allSatisfy({ item.forceMembers[$0.key] == $0.value && match.forceMembers[$0.key] == $0.value }) {
            if let index = userBlockers.firstIndex(where: { $0.matchesProcess(item) }) {
                userBlockers[index].forceMembers = [:]
            }
            return false
        }
        let agents = SleepBlockerScanner.readUserLaunchdPIDMap()
        var requested = false
        let hasHost = targets.contains { NSRunningApplication(processIdentifier: $0.0)?.activationPolicy == .regular }
        for (member, started, path) in targets {
            guard SleepBlockerScanner.processIdentity(for: member)?.started == started,
                  SleepBlockerScanner.processPath(for: member) == path else { continue }
            let app = NSRunningApplication(processIdentifier: member)
            if app?.activationPolicy != .regular, let label = agents[member],
               let plist = SleepBlockerScanner.findUserLaunchAgentPlist(label: label, executable: path),
               SleepBlockerScanner.readUserLaunchdPIDMap()[member] == label,
               SleepBlockerScanner.processIdentity(for: member)?.started == started,
               bootoutUserLaunchAgent(label: label, uid: currentUID) {
                let record = SuspendedLaunchAgent(label: label, plistPath: plist, appDisplayName: item.displayName)
                suspendedAgents.removeAll { $0.label == label }
                suspendedAgents.append(record)
                saveSuspendedAgents()
                requested = true
                continue
            }
            // Let a GUI app save its documents and shut down its own helpers.
            if !force, hasHost, app?.activationPolicy != .regular { continue }
            if let app {
                guard !app.isTerminated else { continue }
                if force ? app.forceTerminate() : app.terminate() { requested = true }
            } else if SleepBlockerScanner.processIdentity(for: member)?.started == started,
                      kill(member, force ? SIGKILL : SIGTERM) == 0 {
                requested = true
            }
        }
        guard requested else { return false }
        pendingForceCheckTasks[pid]?.cancel()
        pendingForceCheckTasks[pid] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(force ? 1.5 : 3)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pendingForceCheckTasks[pid] = nil
            guard self.mode == .travelSleep else { return }
            self.scanBlockers()
            if !force {
                for i in self.userBlockers.indices {
                    let b = self.userBlockers[i]
                    if b.matchesProcess(item) {
                        self.userBlockers[i].forceMembers = members
                    }
                }
            }
        }
        return true
    }

    private func saveSuspendedAgents() {
        if let data = try? JSONEncoder().encode(suspendedAgents) { defaults.set(data, forKey: Self.suspendedKey) }
    }

    func restoreSuspendedAgents() {
        let running = Set(SleepBlockerScanner.readUserLaunchdPIDMap().values)
        suspendedAgents = suspendedAgents.filter { agent in
            if running.contains(agent.label) { return false }
            guard let path = agent.plistPath,
                  SleepBlockerScanner.findUserLaunchAgentPlist(label: agent.label) == path else { return true }
            return !bootstrapUserLaunchAgent(plistPath: path, uid: getuid())
        }
        saveSuspendedAgents()
        statusIsWarning = !suspendedAgents.isEmpty
        statusBanner = statusIsWarning ? "部分服务未恢复，请检查服务配置后重试。" : "已恢复后台常驻服务。"
        refreshStatus()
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

    func quitAllUserBlockers(_ selection: [SleepBlockerItem]? = nil) {
        guard mode == .travelSleep else { return }
        var seen = Set<Int32>()
        let targets = (selection ?? userBlockers).filter { seen.insert($0.pid).inserted }
        guard !targets.isEmpty else { return }
        scanBlockers()
        let count = targets.filter { requestExit($0, force: false) }.count
        statusIsWarning = count != targets.count
        statusBanner = "已向 \(count) 个应用发送退出请求。" +
            (statusIsWarning ? "其余进程已变化或拒绝退出，请重新检查。" : "")
    }

    func sleepDisplayNow() {
        runPmset("displaysleepnow", message: "已发送显示器熄屏请求。")
    }

    func sleepSystemNow() {
        if mode == .serverAwake { setMode(.travelSleep) }
        refreshStatus()
        if let sleepIssue { warn(sleepIssue); return }
        guard userBlockers.isEmpty else { warn("检测到新的休眠阻止项，请先检查。"); return }
        runPmset("sleepnow", message: "已发送系统休眠请求。")
    }

    func togglePrivacyBlackoutNow() {
        if blackout.needsRestore {
            guard blackout.restore() else { return }
            statusBanner = "已恢复内建屏原亮度。"
            statusIsWarning = false
        } else {
            if mode != .serverAwake { setMode(.serverAwake) }
            refreshPowerSnapshot()
            guard mode == .serverAwake else { return }
            let ok = blackout.activate()
            if ok { privacyBlackoutEnabled = true }
            statusBanner = blackout.lastNotice
            statusIsWarning = !ok
        }
    }

    private func cancelLease() {
        leaseTask?.cancel()
        leaseTask = nil
        clamshell.disable()
    }

    func setClamshellKeepAwake(_ enabled: Bool) {
        if !enabled {
            cancelLease()
            if clamshell.isActive { warn(clamshell.lastError ?? "合盖设置尚未恢复。"); return }
            statusBanner = "正在恢复系统休眠，请以系统休眠开关为准。"
            statusIsWarning = false
            refreshPowerSnapshot()
            return
        }
        refreshPowerSnapshot()
        guard !stopped, mode == .serverAwake, leaseTask == nil, !clamshell.hasSession else { return }
        guard powerSnapshot.sleepDisabled == false else {
            warn("系统已禁用休眠或无法读取原设置，未更改合盖行为。")
            return
        }
        guard powerSnapshot.sourceKnown, powerSnapshot.hasBattery,
              powerSnapshot.isOnACPower || (!unplugSafetyFallback && powerSnapshot.batteryPercent != nil) else {
            warn("无法确认笔记本供电条件，请接通电源后再启用合盖不休眠。")
            return
        }
        leaseTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.mode == .serverAwake else { return }
            let ok = await self.clamshell.enable()
            guard !Task.isCancelled else { return }
            self.leaseTask = nil
            self.refreshPowerSnapshot()
            guard self.mode == .serverAwake, !self.stopped else { return }
            guard ok, self.clamshell.isActive, self.powerSnapshot.sleepDisabled == true else {
                self.clamshell.disable()
                self.warn(self.clamshell.lastError ?? "未能确认合盖设置，已撤销请求。")
                return
            }
            self.statusBanner = "已启用合盖不休眠，守护进程正在运行。"
            self.statusIsWarning = false
        }
    }

    func shutdown() {
        stopped = true
        detailsTask?.cancel()
        detailsTask = nil
        cancelLease()
        pollTimer?.invalidate()
        pollTimer = nil
        for (_, task) in pendingForceCheckTasks { task.cancel() }
        pendingForceCheckTasks.removeAll()
        removePowerSourceObserver()
        releaseAssertion()
        blackout.restore(triggeredByLocalKey: false)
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
        } else {
            setMode(.travelSleep)
            warn("系统未接受防休眠请求，已切回出行休眠。")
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

        let wasOnAC = lastAC
        if snap.sourceKnown { lastAC = snap.isOnACPower }
        let leasing = clamshell.isActive || clamshell.isBusy || leaseTask != nil
        let reason: String
        if leasing && (!snap.sourceKnown || !snap.hasBattery || (!snap.isOnACPower && snap.batteryPercent == nil)) {
            reason = "无法确认电池供电状态"
        } else if snap.sourceKnown && unplugSafetyFallback && (wasOnAC == true || leasing) &&
                    snap.hasBattery && !snap.isOnACPower {
            reason = "检测到电源适配器已拔出"
        } else if snap.hasBattery, !snap.isOnACPower, let pct = snap.batteryPercent, pct <= lowBatteryThreshold {
            reason = "电池电量已降至 \(pct)%"
        } else if clamshell.isActive && snap.sleepDisabled != true {
            reason = "系统合盖设置已变化"
        } else {
            return false
        }
        setMode(.travelSleep)
        warn("\(reason)，已切回出行休眠。请确认系统休眠开关已恢复。")
        return true
    }

    private func updatePolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard !stopped, pageVisible || mode == .serverAwake else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: mode == .serverAwake ? 3 : 5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            Task { @MainActor in
                guard !self.stopped else { return }
                self.refreshStatus()
            }
        }
        timer.tolerance = 0.5
        pollTimer = timer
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

    private func runPmset(_ action: String, message: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = [action]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] process in
            let ok = process.terminationStatus == 0
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.statusBanner = ok ? message : "系统未接受休眠请求，请检查电源设置。"
                self.statusIsWarning = !ok
            }
        }
        do { try proc.run() }
        catch { warn("无法发出休眠请求。") }
    }
}
