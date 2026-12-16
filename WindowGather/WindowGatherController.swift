import AppKit
import ApplicationServices
import SwiftUI

enum WindowGatherStep: Int {
    case selectApps = 1
    case chooseTarget = 2
    case active = 3
}

enum WindowGatherTargetChoice: Equatable {
    case existingSpace(DisplaySpaceInfo)
    case newBlankDesktop
    case currentDesktop
    case group(UUID)
}

struct WindowGatherIssue: Identifiable {
    let id: pid_t
    let name: String
    let reason: String
}

@MainActor final class WindowGatherController: ObservableObject {
    @Published var step: WindowGatherStep = .selectApps
    @Published var targetDisplay: MenuBarDisplay?
    @Published var availableDisplays: [MenuBarDisplay] = []
    @Published var availableSpaces: [DisplaySpaceInfo] = []
    @Published var runningApps: [GatherableApp] = []
    @Published var selectedPIDs: Set<pid_t> = []
    @Published var targetChoice: WindowGatherTargetChoice = .newBlankDesktop
    @Published var customStageAppKitFrame: CGRect?
    @Published var previewStageAppKitFrame: CGRect?
    @Published var draftMode = WindowGatherMode.maximized
    @Published var draftLayout = WindowGatherLayout()
    @Published var editingGroupID: UUID?
    @Published var statusNotice: String?
    @Published var placementIssues: [WindowGatherIssue] = []
    @Published var isBusy = false
    @Published var workspaceTemplates: [WorkspaceTemplate] = []
    @Published var activeWorkspacePreview: WorkspaceRestorePlan? {
        didSet {
            if oldValue?.id != activeWorkspacePreview?.id ||
                oldValue?.items.compactMap(\.selectedPID) != activeWorkspacePreview?.items.compactMap(\.selectedPID) {
                resolvePreviewTargets()
            }
        }
    }
    @Published private(set) var previewTargets: [pid_t: WorkspaceWindowTarget] = [:]
    @Published private(set) var resolvingTargets = false
    var targetTask: Task<Void, Never>?
    var previewSpace: Int?

    func resolvePreviewTargets() {
        targetTask?.cancel()
        previewTargets = [:]
        resolvingTargets = false
        guard let plan = activeWorkspacePreview, let display = plan.targetDisplay else { return }
        previewSpace = WindowGatherSpaceManager.currentSpaceID(for: display.id)
        let inputs = plan.items.compactMap(\.selectedPID)
        guard !inputs.isEmpty else { return }
        resolvingTargets = true
        targetTask = Task { [weak self] in
            let resolved = await Task.detached(priority: .userInitiated) { WorkspaceWindowTarget.resolve(inputs) }.value
            guard !Task.isCancelled, let self, self.activeWorkspacePreview?.id == plan.id else { return }
            self.previewTargets = resolved
            self.resolvingTargets = false
        }
    }
    @Published var lastWorkspaceReceipt: WorkspaceRestoreReceipt?
    @Published var undoBatch: WorkspaceUndoBatch?
    var undoExpiry: Task<Void, Never>?
    @Published var workspaceError: String?
    @Published var groupStore = WindowGatherGroups() {
        didSet {
            if !loadingProfile, oldValue.groups != groupStore.groups { scheduleProfileSave() }
        }
    }
    var profiles: WindowGroupProfiles?
    var profileDisplays: [MenuBarDisplay] = []
    var saveTask: Task<Void, Never>?
    var switchTask: Task<Void, Never>?
    var dockTask: Task<Void, Never>?
    var relaunches: [pid_t: (group: UUID, task: Task<Void, Never>?)] = [:]
    var previousStages: [UUID: WindowGatherStage] = [:]
    var loadingProfile = false
    // Permission and display changes may defer a local profile across several
    // retries. Keep the stricter, all-members-present rule for new imports.
    var pendingProfileNumbers = Set<Int>()
    @Published var waitingGroups: [PortableWindowGroup] = []
    @Published var excludedDraftPIDs: Set<pid_t> = []

    var onOpenWorkbench: ((MenuBarDisplay?) -> Void)?
    var onShakenWindowFeedback: ((String) -> Void)?
    var onGatheringCompleted: (() -> Void)?
    var affectedBindingsForWorkspace: ((UUID) -> [String])?

    let workspaceStore: WorkspaceTemplateStore
    let workspacePlanner = WorkspaceRestorePlanner()
    var activeRestoreTaskID: UUID?
    private var draftToken = UUID()
    var workbenchDisplayID: String?
    private var selectedDisplayID: String?
    private var stagePreviewWindow: GatherStagePreviewWindow?
    var switchers: [UUID: GatherSwitcherWindow] = [:]
    var observations: [NSObjectProtocol] = []

    var groups: [WindowGatherGroup] { groupStore.groups }
    var isActive: Bool { !groups.isEmpty }
    var assignedAppCount: Int { groups.reduce(0) { $0 + $1.apps.count } }
    var waitingGroupCount: Int { waitingGroups.count + groups.filter { !$0.waitingApps.isEmpty }.count }
    var editingGroup: WindowGatherGroup? { editingGroupID.flatMap(groupStore.group(id:)) }
    var isPreviewingStage: Bool { previewStageAppKitFrame != nil }
    var workbenchDisplay: MenuBarDisplay? { availableDisplays.first { $0.id == workbenchDisplayID } }

    var draftPIDs: Set<pid_t> {
        var pids = selectedPIDs
        if editingGroupID == nil, let target = destinationGroup {
            pids.formUnion(target.apps.map(\.pid))
        }
        return pids.subtracting(excludedDraftPIDs)
    }

    var draftApps: [GatherableApp] {
        let included = draftPIDs
        return runningApps.filter { included.contains($0.pid) }
    }

    var draftDisplay: MenuBarDisplay? {
        if let group = destinationGroup { return display(for: group.location.displayID) }
        return targetDisplay
    }

    var destinationGroup: WindowGatherGroup? {
        switch targetChoice {
        case .group(let id): return groupStore.group(id: id)
        case .existingSpace(let space):
            guard customStageAppKitFrame == nil else { return nil }
            return groups.first {
                $0.customFrame == nil && $0.location.displayID == targetDisplay?.id && $0.location.spaceID == space.spaceID
            }
        case .currentDesktop, .newBlankDesktop: return nil
        }
    }

    init(workspaceStore: WorkspaceTemplateStore = WorkspaceTemplateStore()) {
        self.workspaceStore = workspaceStore
        reloadWorkspaceTemplates()
        updateTargetScreen(NSScreen.main ?? NSScreen.screens.first)
        let center = NSWorkspace.shared.notificationCenter
        observations.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
            [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in self?.recordActivation(pid) }
        })
        observations.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
            [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.applicationExited(app.processIdentifier) }
        })
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.screensDidWakeNotification] {
            observations.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.layoutSwitcherWindow()
                    self.scheduleDockFit()
                    if !self.isBusy, let display = self.targetDisplay {
                        self.availableSpaces = WindowGatherSpaceManager.listSpaces(for: display.id)
                    }
                }
            })
        }
    }

    func stop() {
        cancelRelaunches()
        dockTask?.cancel()
        switchTask?.cancel()
        saveTask?.cancel()
        saveProfile()
        targetTask?.cancel()
        undoExpiry?.cancel()
        undoBatch = nil
        closeStagePreview()
        for panel in switchers.values { panel.close() }
        switchers.removeAll()
        for observation in observations { NSWorkspace.shared.notificationCenter.removeObserver(observation) }
        observations.removeAll()
    }

    func updateTargetScreen(_ screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main ?? NSScreen.screens.first,
              let display = MenuBarDisplay(screen: screen) else { return }
        workbenchDisplayID = display.id
        guard !isBusy else { return }
        if selectedDisplayID == nil {
            if targetDisplay?.id != display.id, case .existingSpace = targetChoice {
                selectTarget(.newBlankDesktop)
            }
            updateDraftDisplay(display)
        }
        refreshDiscovery()
    }

    func selectDisplay(_ id: String) {
        guard !isBusy, editingGroupID == nil, let display = display(for: id) else { return }
        if targetDisplay?.id != id {
            switch targetChoice {
            case .existingSpace, .group: selectTarget(.newBlankDesktop)
            case .currentDesktop, .newBlankDesktop: break
            }
        }
        selectedDisplayID = id
        updateDraftDisplay(display)
        statusNotice = nil
        reconcileLayout()
    }

    private func updateDraftDisplay(_ display: MenuBarDisplay?) {
        if targetDisplay?.id != display?.id {
            closeStagePreview()
            if let old = targetDisplay, let display, let custom = customStageAppKitFrame {
                let translated = custom.offsetBy(dx: display.visibleFrame.minX - old.visibleFrame.minX,
                                                 dy: display.visibleFrame.minY - old.visibleFrame.minY)
                customStageAppKitFrame = WindowGatherGeometry.clampStageFrame(translated, within: display.visibleFrame)
            }
        }
        targetDisplay = display
        availableSpaces = display.map { WindowGatherSpaceManager.listSpaces(for: $0.id) } ?? []
    }

    func pinDisplay(for group: WindowGatherGroup) {
        selectedDisplayID = group.location.displayID
        updateDraftDisplay(display(for: group.location.displayID))
    }

    func group(id: UUID) -> WindowGatherGroup? { groupStore.group(id: id) }
    func owner(of pid: pid_t) -> WindowGatherGroup? { groupStore.owner(of: pid) }

    func title(for group: WindowGatherGroup) -> String {
        guard let display = display(for: group.location.displayID) else { return group.name + " · 显示器已断开" }
        let desktop = WindowGatherSpaceManager.listSpaces(for: display.id).first { $0.spaceID == group.location.spaceID }
        let space = desktop?.title ?? (group.location.spaceID == nil ? "当前桌面" : "桌面已移除")
        return group.name + " · " + display.name + " · " + space
    }

    func display(for id: String) -> MenuBarDisplay? {
        NSScreen.screens.compactMap(MenuBarDisplay.init(screen:)).first { $0.id == id }
    }

    func refreshDiscovery() {
        let screens = NSScreen.screens
        let displays = screens.compactMap(MenuBarDisplay.init(screen:))
        availableDisplays = displays
        if let current = activeWorkspacePreview {
            let next = workspacePlanner.refreshIfDisplayDisconnected(current, invocationDisplayID: workbenchDisplayID)
            if next.id != current.id { activeWorkspacePreview = next }
        }
        if let selectedDisplayID {
            updateDraftDisplay(displays.first { $0.id == selectedDisplayID })
            if targetDisplay == nil, statusNotice == nil { statusNotice = "目标显示器已断开，请重新选择。" }
        } else {
            updateDraftDisplay(displays.first { $0.id == workbenchDisplayID } ?? displays.first)
        }
        let displayBounds = displays.map(\.bounds)
        let ownPID = ProcessInfo.processInfo.processIdentifier

        let rawInfo = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var windowCountByPID: [pid_t: Int] = [:]
        var displaysByPID: [pid_t: Set<String>] = [:]

        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ownPID
        }
        let appByPID = Dictionary(regularApps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })

        for entry in rawInfo {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pidValue = entry[kCGWindowOwnerPID as String] as? Int32,
                  appByPID[pidValue] != nil,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let axRect = CGRect(dictionaryRepresentation: boundsDict),
                  axRect.width >= 40, axRect.height >= 40 else { continue }

            windowCountByPID[pidValue, default: 0] += 1
            if let index = WindowGatherGeometry.matchingDisplayIndex(forAXRect: axRect, displayAXBounds: displayBounds) {
                displaysByPID[pidValue, default: []].insert(displays[index].name)
            }
        }

        runningApps = regularApps.map { app in
            let pid = app.processIdentifier
            let icon = app.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
            let names = Array(displaysByPID[pid] ?? []).sorted()
            return GatherableApp(
                pid: pid,
                name: app.localizedName ?? "未命名应用",
                icon: icon,
                windowCount: windowCountByPID[pid] ?? 0,
                displayNames: names
            )
        }.sorted { lhs, rhs in
            if lhs.windowCount != rhs.windowCount {
                if (lhs.windowCount > 0) != (rhs.windowCount > 0) { return lhs.windowCount > 0 }
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let livePIDs = Set(runningApps.map(\.pid))
        selectedPIDs = selectedPIDs.intersection(livePIDs)
        excludedDraftPIDs.formIntersection(livePIDs)

        if case .existingSpace(let picked) = targetChoice,
           !availableSpaces.contains(where: { $0.spaceID == picked.spaceID }), statusNotice == nil {
            statusNotice = "所选桌面已不可用，请重新选择。"
        }
        reconcileLayout()
    }

    func toggleAppSelection(_ pid: pid_t) {
        guard !isBusy else { return }
        if draftPIDs.contains(pid) {
            removeDraftApp(pid)
        } else {
            selectedPIDs.insert(pid)
            excludedDraftPIDs.remove(pid)
            reconcileLayout()
        }
    }

    func removeDraftApp(_ pid: pid_t) {
        guard !isBusy, draftApps.contains(where: { $0.pid == pid }) else { return }
        selectedPIDs.remove(pid)
        excludedDraftPIDs.insert(pid)
        placementIssues.removeAll { $0.id == pid }
        if placementIssues.isEmpty { statusNotice = nil }
        reconcileLayout()
    }

    func selectAllApps() {
        guard !isBusy else { return }
        selectedPIDs = Set(runningApps.map(\.pid))
        excludedDraftPIDs.removeAll()
        reconcileLayout()
    }

    func clearSelection() {
        guard !isBusy else { return }
        excludedDraftPIDs.formUnion(draftPIDs)
        selectedPIDs.removeAll()
        reconcileLayout()
    }

    func proceedToTargetStep() {
        guard !isBusy else { return }
        refreshDiscovery()
        guard !draftApps.isEmpty else {
            statusNotice = "请先选择要汇聚的应用。"
            return
        }
        statusNotice = nil
        step = .chooseTarget
    }

    func backToAppSelection() {
        guard !isBusy else { return }
        closeStagePreview()
        statusNotice = nil
        step = .selectApps
        refreshDiscovery()
    }

    func showGroups() {
        guard !isBusy, isActive else { return }
        closeStagePreview()
        step = .active
        statusNotice = nil
    }

    func beginNewGroup() {
        guard !isBusy else { return }
        closeStagePreview()
        editingGroupID = nil
        targetChoice = .newBlankDesktop
        selectedDisplayID = nil
        selectedPIDs = []
        excludedDraftPIDs = []
        customStageAppKitFrame = nil
        draftMode = .maximized
        draftLayout = WindowGatherLayout()
        draftToken = UUID()
        statusNotice = nil
        placementIssues = []
        step = .selectApps
        refreshDiscovery()
    }

    func beginEditing(_ id: UUID, openWorkbench: Bool = false) {
        guard !isBusy, let group = group(id: id) else { return }
        closeStagePreview()
        if targetChoice == .group(id), !placementIssues.isEmpty {
            step = .chooseTarget
            if openWorkbench { onOpenWorkbench?(display(for: group.location.displayID)) }
            return
        }
        editingGroupID = id
        targetChoice = .group(id)
        pinDisplay(for: group)
        selectedPIDs = Set(group.apps.map(\.pid))
        excludedDraftPIDs = []
        customStageAppKitFrame = group.customFrame
        draftMode = group.mode
        draftLayout = group.layout
        draftToken = UUID()
        statusNotice = nil
        placementIssues = []
        step = .chooseTarget
        refreshDiscovery()
        if openWorkbench { onOpenWorkbench?(display(for: group.location.displayID)) }
    }

    func selectTarget(_ choice: WindowGatherTargetChoice) {
        guard !isBusy, editingGroupID == nil, choice != targetChoice else { return }
        let previous = destinationGroup
        closeStagePreview()
        if previous != nil { customStageAppKitFrame = nil }
        targetChoice = choice
        statusNotice = nil
        placementIssues = []
        if let group = destinationGroup {
            if case .group = choice { pinDisplay(for: group) }
            if group.id != previous?.id {
                draftMode = group.mode
                draftLayout = group.layout
                customStageAppKitFrame = group.customFrame
            }
        } else if previous != nil {
            draftMode = .maximized
            draftLayout = WindowGatherLayout()
        }
        reconcileLayout()
    }

    func setDraftMode(_ mode: WindowGatherMode) {
        guard !isBusy else { return }
        draftMode = mode
    }

    func choosePreset(_ preset: WindowGatherPreset) {
        guard !isBusy else { return }
        draftLayout.choose(preset, members: draftApps.map(\.pid))
    }

    func moveDivider(vertical: Bool, index: Int = 0, fraction: CGFloat) {
        guard !isBusy, let display = draftDisplay else { return }
        let size = stageFrame(customFrame: customStageAppKitFrame, on: display).size
        draftLayout.setDivider(vertical: vertical, index: index, fraction: fraction, stageSize: size)
    }

    func layoutDragPayload(for pid: pid_t) -> String { draftToken.uuidString + "/" + String(pid) }

    func acceptLayoutDrop(_ items: [String], in region: Int) -> Bool {
        let prefix = draftToken.uuidString + "/"
        guard items.count == 1, let item = items.first, item.hasPrefix(prefix),
              let pid = pid_t(item.dropFirst(prefix.count)) else { return false }
        return assignRegion(region, to: pid)
    }

    @discardableResult
    func assignRegion(_ region: Int, to pid: pid_t) -> Bool {
        guard !isBusy else { return false }
        return draftLayout.assign(pid, to: region)
    }

    private func reconcileLayout() {
        var next = draftLayout
        next.reconcile(draftApps.map(\.pid))
        if next != draftLayout { draftLayout = next }
    }

    func useFullStage() {
        guard !isBusy else { return }
        closeStagePreview()
        customStageAppKitFrame = nil
        reconcileLayout()
    }

    func openStageEditor() {
        guard !isBusy, let display = draftDisplay else { return }
        if let existing = stagePreviewWindow {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let desktop = WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: display.visibleFrame)
        let initial = customStageAppKitFrame ?? desktop.insetBy(dx: desktop.width * 0.13, dy: desktop.height * 0.12)
        let frame = WindowGatherGeometry.clampStageFrame(initial, within: display.visibleFrame)
        let window = GatherStagePreviewWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "汇聚目标窗口"
        window.titleVisibility = .hidden
        configureGlassWindow(window)
        window.minSize = NSSize(width: min(420, display.visibleFrame.width), height: min(300, display.visibleFrame.height))
        window.maxSize = display.visibleFrame.size
        window.setFrame(frame, display: false)
        window.level = .floating
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.onFrameChanged = { [weak self, weak window] newFrame in
            guard let self, let window, self.stagePreviewWindow === window else { return }
            let clamped = WindowGatherGeometry.clampStageFrame(newFrame, within: display.visibleFrame)
            self.previewStageAppKitFrame = clamped
            if clamped != newFrame { window.setFrame(clamped, display: true) }
        }
        window.onClose = { [weak self, weak window] in
            guard let self, let window, self.stagePreviewWindow === window else { return }
            self.stagePreviewWindow = nil
            self.previewStageAppKitFrame = nil
        }
        window.contentView = NSHostingView(rootView: GatherStagePreviewContent(
            controller: self,
            confirm: { [weak self, weak window] in
                guard let self, let window, self.stagePreviewWindow === window else { return }
                self.customStageAppKitFrame = WindowGatherGeometry.clampStageFrame(window.frame, within: display.visibleFrame)
                self.closeStagePreview()
                self.reconcileLayout()
            },
            cancel: { [weak self] in self?.closeStagePreview() }
        ))
        stagePreviewWindow = window
        previewStageAppKitFrame = frame
        window.makeKeyAndOrderFront(nil)
    }

    func closeStagePreview() {
        let preview = stagePreviewWindow
        stagePreviewWindow = nil
        previewStageAppKitFrame = nil
        preview?.close()
    }

    func startGathering() {
        guard !isBusy, !isPreviewingStage else { return }
        guard AXIsProcessTrusted() else {
            statusNotice = "窗口汇聚需要辅助功能权限。"
            return
        }
        let previous = destinationGroup
        guard let destination = draftDisplay else {
            statusNotice = "目标显示器已断开。"
            return
        }
        let requested = draftApps
        guard !requested.isEmpty else {
            statusNotice = "请先选择要汇聚的应用。"
            return
        }
        let requests = requested.map { app in
            let saved = owner(of: app.pid)?.apps.first { $0.pid == app.pid }
            return WindowGatherPlacement.Request(pid: app.pid, name: app.name, preferred: saved)
        }
        let sourceBounds = workbenchDisplay?.bounds ?? targetDisplay?.bounds
        let originalSpace = WindowGatherSpaceManager.currentSpaceID(for: destination.id)
        let choice = targetChoice
        let mode = draftMode, layout = draftLayout
        let customFrame = customStageAppKitFrame.map {
            WindowGatherGeometry.clampStageFrame($0, within: destination.visibleFrame)
        }
        isBusy = true
        placementIssues = []
        statusNotice = "正在识别 \(requested.count) 个应用的窗口…"

        Task { @MainActor [weak self] in
            guard let self else { return }
            var showOutcome = false
            defer {
                self.isBusy = false
                self.refreshDiscovery()
                self.layoutSwitcherWindow()
                if showOutcome { self.onOpenWorkbench?(destination) }
            }
            let windows = await WindowGatherPlacement.prepare(requests, sourceBounds: sourceBounds)
            guard !windows.isEmpty else {
                self.placementIssues = self.issues(for: requested, placed: [], reasons: [:])
                self.statusNotice = "所选应用暂无可移动窗口。"
                return
            }
            self.statusNotice = choice == .newBlankDesktop ? "正在新建目标桌面…" : "正在定位目标桌面…"
            let space: Int?
            if let previous {
                guard await self.visit(previous.location, on: destination) else { return }
                space = previous.location.spaceID
            } else {
                switch choice {
                case .existingSpace(let desktop):
                    let transition = await WindowGatherSpaceManager.switchToExistingSpace(desktop, on: destination)
                    guard transition.succeeded else { self.statusNotice = transition.message; return }
                    space = transition.targetSpaceID
                case .newBlankDesktop:
                    let transition = await WindowGatherSpaceManager.createAndSwitchToNewBlankSpace(on: destination)
                    guard transition.succeeded else { self.statusNotice = transition.message; return }
                    space = transition.targetSpaceID
                case .currentDesktop:
                    space = WindowGatherSpaceManager.currentSpaceID(for: destination.id)
                case .group:
                    self.statusNotice = "所选分组已解散，请重新选择目标。"
                    return
                }
            }

            let location = WindowGatherLocation(displayID: destination.id, spaceID: space)
            var group = previous ?? self.groupStore.create(at: location, customFrame: customFrame, mode: mode, layout: layout)
            group.customFrame = customFrame
            group.mode = mode
            group.layout = layout
            let stageAX = self.stageAXFrame(for: group, on: destination)
            self.statusNotice = "正在移动并调整 \(windows.count) 个窗口…"
            let result = await WindowGatherPlacement.place(windows, in: group, frame: stageAX, on: destination)
            let placed = result.placed.filter { NSRunningApplication(processIdentifier: $0.pid)?.isTerminated == false }
            let placedIDs = Set(placed.map(\.pid))
            let requestedIDs = Set(requested.map(\.pid))
            let retained = self.group(id: group.id)?.apps.filter {
                requestedIDs.contains($0.pid) && !placedIDs.contains($0.pid)
            } ?? []
            self.placementIssues = self.issues(for: requested, placed: placedIDs, reasons: result.issues)
            showOutcome = !self.placementIssues.isEmpty && originalSpace != space
            guard !placed.isEmpty else {
                self.statusNotice = "系统未能将所选窗口移动到目标桌面。"
                return
            }

            // A member may have quit while the other windows were moving.
            if let current = self.group(id: group.id) {
                group.replaceMembers(current.members)
                group.layout = layout
            }
            group.replaceApps(with: placed + retained)
            self.groupStore.submit(group)
            self.editingGroupID = nil
            if self.placementIssues.isEmpty {
                self.step = .active
                self.targetChoice = .newBlankDesktop
                self.selectedDisplayID = nil
                self.selectedPIDs = []
                self.excludedDraftPIDs = []
                self.customStageAppKitFrame = nil
                self.draftLayout = WindowGatherLayout()
                self.draftMode = .maximized
            } else {
                self.step = .chooseTarget
                self.targetChoice = .group(group.id)
                self.pinDisplay(for: group)
                self.selectedPIDs = Set(self.placementIssues.map(\.id))
            }
            self.layoutSwitcherWindow()

            var notice = "已汇聚 \(placed.count)/\(requested.count) 个应用到\(group.name)。"
            if !result.constrained.isEmpty { notice += " \(result.constrained.joined(separator: "、"))受窗口尺寸限制。" }
            self.statusNotice = notice
            self.restoreRegionFronts(group)
            if self.placementIssues.isEmpty {
                self.onGatheringCompleted?()
                if let first = placed.first(where: { $0.pid == group.activePID }) ?? placed.first {
                    await self.focusWindow(first, in: group, on: destination)
                }
            }
        }
    }

    private func issues(for requested: [GatherableApp], placed: Set<pid_t>, reasons: [pid_t: String]) -> [WindowGatherIssue] {
        requested.filter { !placed.contains($0.pid) }.map { app in
            let running = NSRunningApplication(processIdentifier: app.pid)?.isTerminated == false
            return WindowGatherIssue(id: app.pid, name: app.name,
                                     reason: reasons[app.pid] ?? (running ? "请打开应用窗口后重试" : "应用已退出"))
        }
    }

    func visit(_ location: WindowGatherLocation, on display: MenuBarDisplay) async -> Bool {
        guard let space = location.spaceID else { return true }
        let known = WindowGatherSpaceManager.listSpaces(for: display.id)
        guard let desktop = known.first(where: { $0.spaceID == space }) else {
            statusNotice = "目标桌面已不存在。"
            return false
        }
        let transition = await WindowGatherSpaceManager.switchToExistingSpace(desktop, on: display)
        if !transition.succeeded { statusNotice = transition.message }
        return transition.succeeded
    }

    func focusApp(_ pid: pid_t, in groupID: UUID) {
        guard !isBusy, let group = group(id: groupID),
              let item = group.apps.first(where: { $0.pid == pid }),
              let display = display(for: group.location.displayID) else { return }
        if isVisible(group) {
            isBusy = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isBusy = false }
                await self.focusWindow(item, in: group, on: display)
            }
        } else {
            isBusy = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isBusy = false; self.layoutSwitcherWindow() }
                guard await self.visit(group.location, on: display),
                      let current = self.group(id: groupID), current.apps.contains(where: { $0.pid == pid }) else { return }
                await self.focusWindow(item, in: current, on: display)
            }
        }
    }

    private func focusWindow(_ item: GatheredAppItem, in original: WindowGatherGroup, on display: MenuBarDisplay) async {
        guard AXIsProcessTrusted(), var group = group(id: original.id),
              let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated else { return }
        let observed = WindowGatherAX.serverWindows(for: [item.pid])[item.pid, default: []]
        guard let window = WindowGatherPlacement.window(for: item.pid, name: item.name, preferred: item, candidates: observed),
              group.location.spaceID.map({ WindowGatherPlacement.belongs(window.item, to: $0, on: display) }) ?? true else {
            statusNotice = item.name + "的窗口已离开该分组桌面。"
            return
        }
        if app.isHidden { app.unhide() }
        guard let stage = WindowGatherStage.current(on: display.id) else { return }
        let frame = group.frame(for: item.pid, in: stage.frame(for: group, display: display))
        let actual = WindowGatherAX.frame(of: window.element)
        if actual.map({ !stage.usable.contains($0) || !WindowGatherAX.matches($0, intended: frame) }) ?? true
            || WindowGatherAX.isMinimized(window.element) || WindowGatherAX.isFullscreen(window.element) {
            await stage.place(frame, on: window.element, prepare: true)
        }
        guard !Task.isCancelled, let current = self.group(id: group.id), !app.isTerminated else { return }
        group = current
        WindowGatherAX.bringApplicationToFront(pid: item.pid)
        WindowGatherAX.raise(window.element)
        app.activate()
        if window.item != item {
            group.replaceApps(with: group.apps.map { $0.pid == item.pid ? window.item : $0 })
        }
        group.bringToFront(item.pid)
        groupStore.submit(group)
        switchers[group.id]?.orderFrontRegardless()
    }

    func recordActivation(_ pid: pid_t) {
        scheduleDockFit()
        if relaunches[pid] != nil { scheduleReturn(pid) }
        guard !isBusy, var group = owner(of: pid), group.activePID != pid, isVisible(group) else { return }
        group.bringToFront(pid)
        groupStore.submit(group)
    }

    func setMode(_ mode: WindowGatherMode, in groupID: UUID) {
        guard !isBusy, AXIsProcessTrusted(), let group = group(id: groupID), group.mode != mode, isVisible(group),
              let display = display(for: group.location.displayID) else { return }
        isBusy = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isBusy = false }
            await self.applyMode(mode, in: groupID, display: display)
        }
    }

    private func applyMode(_ mode: WindowGatherMode, in groupID: UUID, display: MenuBarDisplay) async {
        guard var group = group(id: groupID), isVisible(group) else { return }
        group.mode = mode
        groupStore.submit(group)
        let observed = WindowGatherAX.serverWindows(for: Set(group.apps.map(\.pid)))
        var constrained: [String] = []
        for item in group.apps {
            guard let window = WindowGatherPlacement.window(for: item.pid, name: item.name, preferred: item,
                                                             candidates: observed[item.pid, default: []]),
                  group.location.spaceID.map({ WindowGatherPlacement.belongs(window.item, to: $0, on: display) }) ?? true else { continue }
            guard let stage = WindowGatherStage.current(on: display.id) else { return }
            let frame = group.frame(for: item.pid, in: stage.frame(for: group, display: display))
            await stage.place(frame, on: window.element, prepare: true)
            if let actual = WindowGatherAX.frame(of: window.element),
               !stage.usable.contains(actual) || !WindowGatherAX.matches(actual, intended: frame) {
                constrained.append(item.name)
            }
        }
        restoreRegionFronts(group)
        if let pid = group.activePID, let item = group.apps.first(where: { $0.pid == pid }) {
            await focusWindow(item, in: group, on: display)
        }
        statusNotice = constrained.isEmpty ? group.name + "已切换为" + mode.rawValue + "。"
            : constrained.joined(separator: "、") + "受窗口尺寸限制。"
    }

    func restoreRegionFronts(_ group: WindowGatherGroup) {
        guard group.mode == .tiled, isVisible(group), let display = display(for: group.location.displayID) else { return }
        let observed = WindowGatherAX.serverWindows(for: Set(group.apps.map(\.pid)))
        for region in group.layout.preset.regions.indices {
            guard let pid = group.front(in: region), let item = group.apps.first(where: { $0.pid == pid }),
                  let window = WindowGatherPlacement.window(for: pid, name: item.name, preferred: item,
                                                             candidates: observed[pid, default: []]),
                  group.location.spaceID.map({ WindowGatherPlacement.belongs(window.item, to: $0, on: display) }) ?? true else { continue }
            WindowGatherAX.orderFront(window.element)
        }
    }

    func applicationExited(_ pid: pid_t) {
        relaunches.removeValue(forKey: pid)?.task?.cancel()
        selectedPIDs.remove(pid)
        excludedDraftPIDs.remove(pid)
        runningApps.removeAll { $0.pid == pid }
        groupStore.applicationExited(pid)
        groupsChanged()
    }

    func forget(_ app: WindowGatherGroup.WaitingApp, in groupID: UUID) {
        guard !isBusy else { return }
        groupStore.forget(app, in: groupID)
        groupsChanged()
    }

    func dissolve(_ id: UUID) {
        guard !isBusy else { return }
        groupStore.dissolve(id)
        groupsChanged()
        statusNotice = "已解散当前分组。"
    }

    func dissolveAll() {
        guard !isBusy else { return }
        cancelRelaunches()
        waitingGroups = []
        pendingProfileNumbers.removeAll()
        groupStore.reserve([])
        groupStore.dissolveAll()
        saveProfile()
        groupsChanged()
        statusNotice = "已解散所有分组。"
    }

    func groupsChanged() {
        if !isBusy {
            if let editingGroupID, group(id: editingGroupID) == nil { beginNewGroup() }
            if case .group(let id) = targetChoice, group(id: id) == nil { selectTarget(.newBlankDesktop) }
            if step == .active, groups.isEmpty { beginNewGroup() }
        }
        reconcileLayout()
        layoutSwitcherWindow()
    }

    func icon(for pid: pid_t) -> NSImage {
        NSRunningApplication(processIdentifier: pid)?.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
    }

    func stageFrame(customFrame: CGRect?, on display: MenuBarDisplay) -> CGRect {
        if let custom = customFrame {
            return WindowGatherGeometry.clampStageFrame(custom, within: display.visibleFrame)
        }
        return WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: display.visibleFrame)
    }

    func stageAXFrame(for group: WindowGatherGroup, on display: MenuBarDisplay) -> CGRect {
        let live = self.display(for: display.id) ?? display
        return WindowGatherStage(display: live, dock: WindowDockGeometry.dockFrame()).frame(for: group, display: live)
    }

    func isVisible(_ group: WindowGatherGroup) -> Bool {
        guard display(for: group.location.displayID) != nil else { return false }
        return group.location.spaceID.map { WindowGatherSpaceManager.currentSpaceID(for: group.location.displayID) == $0 } ?? true
    }

    func layoutSwitcherWindow() {
        scheduleDockFit()
        let ids = Set(groups.map(\.id))
        for id in Array(switchers.keys) where !ids.contains(id) { switchers.removeValue(forKey: id)?.close() }
        let displays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        let currentSpaces = Dictionary(uniqueKeysWithValues: displays.map {
            ($0.id, WindowGatherSpaceManager.currentSpaceID(for: $0.id))
        })
        var rows: [String: Int] = [:]
        for group in groups {
            guard !group.apps.isEmpty, let display = displays.first(where: { $0.id == group.location.displayID }),
                  group.location.spaceID.map({ (currentSpaces[display.id] ?? nil) == $0 }) ?? true else {
                switchers[group.id]?.orderOut(nil)
                continue
            }
            let count = CGFloat(group.apps.count)
            let size = CGSize(width: count * 42 + 112 + 24, height: 48)
            let row = rows[display.id, default: 0]
            let frame = WindowGatherGeometry.switcherBarFrame(visibleAppKitFrame: display.visibleFrame, barSize: size,
                                                              topMargin: 8 + CGFloat(row) * 54)
            let panel = switchers[group.id] ?? makeSwitcher(for: group.id, frame: frame)
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !panel.isVisible { panel.orderFrontRegardless() }
            rows[display.id] = row + 1
        }
    }

    private func makeSwitcher(for id: UUID, frame: CGRect) -> GatherSwitcherWindow {
        let panel = GatherSwitcherWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        panel.title = "XTools 窗口切换条 · " + (group(id: id)?.name ?? "")
        panel.identifier = NSUserInterfaceItemIdentifier("XToolsGatherSwitcher")
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = FirstMouseHostingView(rootView: GatherSwitcherBarView(controller: self, groupID: id))
        switchers[id] = panel
        return panel
    }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

final class GatherSwitcherWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class GatherStagePreviewWindow: NSWindow, NSWindowDelegate {
    var onFrameChanged: ((CGRect) -> Void)?
    var onClose: (() -> Void)?

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        delegate = self
    }

    func windowDidMove(_ notification: Notification) {
        onFrameChanged?(frame)
    }

    func windowDidResize(_ notification: Notification) {
        onFrameChanged?(frame)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}

private struct GatherStagePreviewContent: View {
    @ObservedObject var controller: WindowGatherController
    @Environment(\.colorScheme) private var scheme
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        let accent = WorkbenchColors.accent(for: scheme)
        ZStack {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(accent.opacity(0.82), style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                .padding(4)
            VStack(spacing: 12) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(accent)
                Text("自定义汇聚区域")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                Text("拖动空白处移动区域，拖动边缘调整大小。")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .workbenchSecondaryText()
                let size = controller.previewStageAppKitFrame?.size ?? .zero
                Text("\(Int(size.width.rounded())) × \(Int(size.height.rounded())) 点")
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.primary.opacity(0.08), in: Capsule())
                HStack(spacing: 10) {
                    Button("取消", action: cancel)
                        .workbenchActionButton()
                        .keyboardShortcut(.cancelAction)
                    Button("使用此区域", action: confirm)
                        .workbenchActionButton(primary: true)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 4)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(WorkbenchSurface(radius: 18, tint: accent.opacity(0.08), prominence: .floating))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .tint(WorkbenchColors.controlTint(for: scheme))
    }
}
