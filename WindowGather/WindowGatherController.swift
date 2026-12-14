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
    @Published private(set) var step: WindowGatherStep = .selectApps
    @Published private(set) var targetDisplay: MenuBarDisplay?
    @Published private(set) var availableDisplays: [MenuBarDisplay] = []
    @Published private(set) var availableSpaces: [DisplaySpaceInfo] = []
    @Published private(set) var runningApps: [GatherableApp] = []
    @Published private(set) var selectedPIDs: Set<pid_t> = []
    @Published private(set) var targetChoice: WindowGatherTargetChoice = .newBlankDesktop
    @Published private(set) var customStageAppKitFrame: CGRect?
    @Published private(set) var previewStageAppKitFrame: CGRect?
    @Published private(set) var draftMode = WindowGatherMode.maximized
    @Published private(set) var draftLayout = WindowGatherLayout()
    @Published private(set) var editingGroupID: UUID?
    @Published private(set) var statusNotice: String?
    @Published private(set) var placementIssues: [WindowGatherIssue] = []
    @Published private(set) var isBusy = false
    @Published private(set) var workspaceTemplates: [WorkspaceTemplate] = []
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
    private var targetTask: Task<Void, Never>?
    private var previewSpace: Int?

    private func resolvePreviewTargets() {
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
    @Published private(set) var lastWorkspaceReceipt: WorkspaceRestoreReceipt?
    @Published private(set) var undoBatch: WorkspaceUndoBatch?
    private var undoExpiry: Task<Void, Never>?
    @Published private(set) var workspaceError: String?
    @Published private var groupStore = WindowGatherGroups() {
        didSet {
            if !loadingProfile, oldValue.groups != groupStore.groups { scheduleProfileSave() }
        }
    }
    private var profiles: WindowGroupProfiles?
    private var profileDisplays: [MenuBarDisplay] = []
    private var saveTask: Task<Void, Never>?
    private var switchTask: Task<Void, Never>?
    private var dockTask: Task<Void, Never>?
    private var relaunches: [pid_t: (group: UUID, task: Task<Void, Never>?)] = [:]
    private var previousStages: [UUID: WindowGatherStage] = [:]
    private var loadingProfile = false
    // Permission and display changes may defer a local profile across several
    // retries. Keep the stricter, all-members-present rule for new imports.
    private var pendingProfileNumbers = Set<Int>()
    @Published private(set) var waitingGroups: [PortableWindowGroup] = []
    @Published private var excludedDraftPIDs: Set<pid_t> = []

    var onOpenWorkbench: ((MenuBarDisplay?) -> Void)?
    var onShakenWindowFeedback: ((String) -> Void)?
    var onGatheringCompleted: (() -> Void)?
    var affectedBindingsForWorkspace: ((UUID) -> [String])?

    private let workspaceStore: WorkspaceTemplateStore
    private let workspacePlanner = WorkspaceRestorePlanner()
    private var activeRestoreTaskID: UUID?
    private var draftToken = UUID()
    private var workbenchDisplayID: String?
    private var selectedDisplayID: String?
    private var stagePreviewWindow: GatherStagePreviewWindow?
    private var switchers: [UUID: GatherSwitcherWindow] = [:]
    private var observations: [NSObjectProtocol] = []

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

    private var draftDisplay: MenuBarDisplay? {
        if let group = destinationGroup { return display(for: group.location.displayID) }
        return targetDisplay
    }

    private var destinationGroup: WindowGatherGroup? {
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

    private func pinDisplay(for group: WindowGatherGroup) {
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

    private func display(for id: String) -> MenuBarDisplay? {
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

    private func visit(_ location: WindowGatherLocation, on display: MenuBarDisplay) async -> Bool {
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

    private func recordActivation(_ pid: pid_t) {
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

    private func restoreRegionFronts(_ group: WindowGatherGroup) {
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

    private func applicationExited(_ pid: pid_t) {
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

    private func groupsChanged() {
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

    private func stageFrame(customFrame: CGRect?, on display: MenuBarDisplay) -> CGRect {
        if let custom = customFrame {
            return WindowGatherGeometry.clampStageFrame(custom, within: display.visibleFrame)
        }
        return WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: display.visibleFrame)
    }

    private func stageAXFrame(for group: WindowGatherGroup, on display: MenuBarDisplay) -> CGRect {
        let live = self.display(for: display.id) ?? display
        return WindowGatherStage(display: live, dock: WindowDockGeometry.dockFrame()).frame(for: group, display: live)
    }

    private func isVisible(_ group: WindowGatherGroup) -> Bool {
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

private final class GatherSwitcherWindow: NSPanel {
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

extension WindowGatherController {
    func reloadWorkspaceTemplates() {
        do {
            workspaceTemplates = try workspaceStore.load()
            workspaceError = nil
        } catch {
            workspaceError = error.localizedDescription
        }
    }

    func replaceWorkspaceTemplates(_ templates: [WorkspaceTemplate]) throws {
        try workspaceStore.replaceAll(templates)
        workspaceTemplates = templates
        workspaceError = nil
    }

    func previewSaveGroupAsWorkspace(_ groupID: UUID) -> WorkspaceCaptureResult? {
        guard let group = group(id: groupID),
              let disp = availableDisplays.first(where: { $0.id == group.location.displayID })
                ?? NSScreen.screens.compactMap(MenuBarDisplay.init(screen:)).first(where: { $0.id == group.location.displayID }) else {
            return nil
        }
        return WorkspaceLayoutMapping.capture(group: group, display: disp)
    }

    @discardableResult
    func saveGroupAsWorkspace(_ groupID: UUID, name: String) throws -> WorkspaceCaptureResult {
        guard let captured = previewSaveGroupAsWorkspace(groupID) else {
            throw WorkspaceTemplateError.storageFailed("找不到对应的汇聚分组或显示器。")
        }
        let template = captured.makeTemplate(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        var next = workspaceTemplates
        next.append(template)
        try replaceWorkspaceTemplates(next)
        return captured
    }

    func deleteWorkspaceTemplate(_ id: UUID) throws {
        let next = workspaceTemplates.filter { $0.id != id }
        try replaceWorkspaceTemplates(next)
        if activeWorkspacePreview?.template.id == id {
            activeWorkspacePreview = nil
        }
    }

    @discardableResult
    func showWorkspacePreview(id: UUID, invocationDisplayID: String? = nil) -> Bool {
        guard !isBusy else { return false }
        reloadWorkspaceTemplates()
        guard let template = workspaceTemplates.first(where: { $0.id == id }) else {
            workspaceError = "未找到对应的工作区模板，请在窗口汇聚页重新绑定。"
            return false
        }
        refreshDiscovery()
        let plan = workspacePlanner.preview(
            template,
            invocationDisplayID: invocationDisplayID ?? workbenchDisplayID ?? availableDisplays.first?.id
        )
        activeWorkspacePreview = plan
        lastWorkspaceReceipt = nil
        workspaceError = nil
        onOpenWorkbench?(plan.targetDisplay)
        return true
    }

    func updateWorkspacePreviewDisplay(_ displayID: String) {
        guard !isBusy, let current = activeWorkspacePreview else { return }
        activeWorkspacePreview = workspacePlanner.replan(
            current,
            invocationDisplayID: workbenchDisplayID,
            preferredDisplayOverrideID: displayID
        )
    }

    func cancelWorkspacePreview() {
        guard !isBusy else { return }
        activeWorkspacePreview = nil
    }

    private func rememberWorkspaceMove(group: WindowGatherGroup, moves: [WorkspaceWindowMove], before: [WindowGatherGroup]) {
        undoExpiry?.cancel()
        undoBatch = nil
        guard !moves.isEmpty else { return }
        let displays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        let spaces = currentWorkspaceSpaces(displays)
        let batch = WorkspaceUndoBatch(group: group, moves: moves, previous: before, resulting: groups,
            displays: displays, spaces: spaces, deadline: ProcessInfo.processInfo.systemUptime + 30)
        undoBatch = batch
        undoExpiry = Task { [weak self, id = batch.id] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if self?.undoBatch?.id == id { self?.undoBatch = nil }
        }
    }

    private func currentWorkspaceSpaces(_ displays: [MenuBarDisplay]) -> [String: Int] {
        var spaces: [String: Int] = [:]
        for display in displays { spaces[display.id] = WindowGatherSpaceManager.currentSpaceID(for: display.id) }
        return spaces
    }

    func undoWorkspaceMove() async {
        guard !isBusy, let batch = undoBatch else { return }
        undoExpiry?.cancel()
        undoBatch = nil
        let screens = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        guard ProcessInfo.processInfo.systemUptime < batch.deadline, screens == batch.displays,
              currentWorkspaceSpaces(screens) == batch.spaces, batch.unchanged(groupStore.group(id: batch.group.id)),
              AXIsProcessTrusted() else {
            statusNotice = "布局、桌面或权限已变化，未移动窗口。"
            return
        }
        isBusy = true
        var moved = Set<pid_t>()
        for movement in batch.moves {
            guard !Task.isCancelled, AXIsProcessTrusted(), screens == NSScreen.screens.compactMap(MenuBarDisplay.init(screen:)),
                  currentWorkspaceSpaces(screens) == batch.spaces, groupStore.owner(of: movement.pid)?.id == batch.group.id,
                  ProcessInfo.processInfo.systemUptime < batch.deadline else { continue }
            let ok = await Task.detached(priority: .userInitiated) {
                let windows = WindowGatherAX.serverWindows(for: [movement.pid])
                guard windows[movement.pid]?.contains(where: { $0.id == movement.windowID && $0.onScreen }) == true else { return false }
                return await movement.undo()
            }.value
            if ok { moved.insert(movement.pid) }
        }
        batch.reconcile(&groupStore, moved: moved)
        isBusy = false
        groupsChanged()
        lastWorkspaceReceipt = nil
        statusNotice = "已撤销 \(moved.count) 个窗口的位置调整，跳过 \(batch.moves.count - moved.count) 个已变化或不可用的窗口。已启动的应用保持打开。"
    }

    func restoreWorkspace(_ confirmed: WorkspaceRestorePlan) async -> WorkspaceRestoreReceipt {
        let taskID = UUID()
        guard activeRestoreTaskID == nil, !isBusy else {
            return WorkspaceRestoreReceipt(
                planID: confirmed.id,
                templateID: confirmed.template.id,
                templateName: confirmed.template.name,
                displayName: confirmed.targetDisplay?.name,
                compressed: false,
                results: [],
                summary: "已有窗口汇聚或工作区恢复操作正在进行。"
            )
        }
        activeRestoreTaskID = taskID
        isBusy = true
        defer {
            if activeRestoreTaskID == taskID { activeRestoreTaskID = nil }
            isBusy = false
            refreshDiscovery()
            layoutSwitcherWindow()
        }

        guard AXIsProcessTrusted() else {
            let receipt = WorkspaceRestoreReceipt(
                planID: confirmed.id,
                templateID: confirmed.template.id,
                templateName: confirmed.template.name,
                displayName: confirmed.targetDisplay?.name,
                compressed: false,
                results: confirmed.items.map {
                    WorkspaceRestoreAppResult(
                        bundleID: $0.entry.bundleID,
                        displayName: $0.entry.displayName,
                        pid: $0.selectedPID,
                        status: .noPermission,
                        detail: "缺少辅助功能权限"
                    )
                },
                summary: "恢复工作区需要辅助功能权限。"
            )
            lastWorkspaceReceipt = receipt
            statusNotice = receipt.summary
            return receipt
        }

        let liveDisplays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        guard let targetDisplay = confirmed.targetDisplay.flatMap({ target in
            liveDisplays.first(where: { $0.id == target.id })
        }) else {
            let receipt = WorkspaceRestoreReceipt(
                planID: confirmed.id,
                templateID: confirmed.template.id,
                templateName: confirmed.template.name,
                displayName: confirmed.targetDisplay?.name,
                compressed: false,
                results: confirmed.items.map {
                    WorkspaceRestoreAppResult(
                        bundleID: $0.entry.bundleID,
                        displayName: $0.entry.displayName,
                        pid: $0.selectedPID,
                        status: .failed("目标显示器已断开"),
                        detail: "目标显示器已断开"
                    )
                },
                summary: "目标显示器已断开，请重新预览选择显示器。"
            )
            lastWorkspaceReceipt = receipt
            statusNotice = receipt.summary
            return receipt
        }

        if resolvingTargets { await targetTask?.value }
        let expectedWindows = previewTargets
        let intendedSpace = previewSpace
        func validTarget() -> Bool {
            !Task.isCancelled && !resolvingTargets && activeWorkspacePreview == confirmed && AXIsProcessTrusted() &&
                confirmed.targetDisplay == targetDisplay && self.display(for: targetDisplay.id) == targetDisplay &&
                WindowGatherSpaceManager.currentSpaceID(for: targetDisplay.id) == intendedSpace
        }
        func expired() -> WorkspaceRestoreReceipt {
            let reason = "显示器、桌面、权限或选择已变化，请重新预览。"
            let receipt = WorkspaceRestoreReceipt(planID: confirmed.id, templateID: confirmed.template.id,
                templateName: confirmed.template.name, displayName: targetDisplay.name, compressed: false,
                results: [], summary: reason)
            if activeWorkspacePreview?.id == confirmed.id {
                activeWorkspacePreview = workspacePlanner.replan(confirmed, invocationDisplayID: workbenchDisplayID,
                    preferredDisplayOverrideID: targetDisplay.id, notice: reason)
            }
            lastWorkspaceReceipt = receipt
            statusNotice = reason
            return receipt
        }
        guard validTarget() else { return expired() }
        let launchOutcomes = await workspacePlanner.launchConfirmedApps(in: confirmed, timeoutSeconds: 5.0)
        guard validTarget() else { return expired() }
        var resolvedPIDs: [String: pid_t] = [:]
        var skippedReasons: [String: String] = [:]

        for item in confirmed.items {
            switch item.state {
            case .running(let pid):
                if NSRunningApplication(processIdentifier: pid)?.isTerminated == false {
                    resolvedPIDs[item.entry.bundleID] = pid
                } else {
                    skippedReasons[item.entry.bundleID] = "应用已退出"
                }
            case .ambiguous:
                if let picked = item.selectedPID, NSRunningApplication(processIdentifier: picked)?.isTerminated == false {
                    resolvedPIDs[item.entry.bundleID] = picked
                } else {
                    skippedReasons[item.entry.bundleID] = "存在多个同标识进程，未选择目标实例"
                }
            case .launchable:
                if !item.shouldLaunch {
                    skippedReasons[item.entry.bundleID] = "已取消启动"
                } else if let outcome = launchOutcomes[item.entry.bundleID], let pid = outcome.pid {
                    resolvedPIDs[item.entry.bundleID] = pid
                } else {
                    skippedReasons[item.entry.bundleID] = launchOutcomes[item.entry.bundleID]?.error ?? "应用启动失败"
                }
            case .notInstalled:
                skippedReasons[item.entry.bundleID] = "本机未安装该应用"
            }
        }

        for (bundle, pid) in Array(resolvedPIDs) {
            guard let process = NSRunningApplication(processIdentifier: pid), !process.isTerminated,
                  process.bundleIdentifier == bundle else {
                resolvedPIDs.removeValue(forKey: bundle)
                skippedReasons[bundle] = "进程已变化，请重新确认"
                continue
            }
        }
        let resolvedLayout = WorkspaceLayoutMapping.resolve(
            confirmed.template,
            pidsByBundleID: resolvedPIDs,
            display: targetDisplay
        )

        let currentSpace = WindowGatherSpaceManager.currentSpaceID(for: targetDisplay.id)
        let onScreenInfo = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var onScreenIDsByPID: [pid_t: Set<CGWindowID>] = [:]
        for entry in onScreenInfo {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pidVal = entry[kCGWindowOwnerPID as String] as? Int32,
                  let winNum = entry[kCGWindowNumber as String] as? UInt32 else { continue }
            onScreenIDsByPID[pidVal, default: []].insert(CGWindowID(winNum))
        }

        var accessibleWindows: [WindowGatherPlacement.Window] = []
        var preIssues: [String: WorkspaceRestoreAppResult] = [:]

        for item in confirmed.items {
            guard let pid = resolvedPIDs[item.entry.bundleID] else {
                preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: nil,
                    status: .skipped(skippedReasons[item.entry.bundleID] ?? "已跳过"),
                    detail: skippedReasons[item.entry.bundleID]
                )
                continue
            }
            let candidates = WindowGatherAX.windows(for: pid)
            let onScreenSet = onScreenIDsByPID[pid] ?? []
            let matched = candidates.filter { elem in
                guard let wid = WindowGatherAX.windowID(of: elem) else { return false }
                return onScreenSet.contains(wid)
            }
            let nonFullscreen = matched.filter { !WindowGatherAX.isFullscreen($0) && !WindowGatherAX.isMinimized($0) }
            if matched.isEmpty {
                preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .windowChanged,
                    detail: "当前桌面未找到可验证的普通窗口"
                )
                continue
            }
            if nonFullscreen.isEmpty {
                preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .fullscreen,
                    detail: "窗口仍处于系统全屏"
                )
                continue
            }
            let chosen: AXUIElement
            if nonFullscreen.count == 1 {
                chosen = nonFullscreen[0]
            } else if let focused = WindowGatherAX.focusedOrMainWindow(for: pid),
                      let focusedID = WindowGatherAX.windowID(of: focused),
                      let exact = nonFullscreen.first(where: { WindowGatherAX.windowID(of: $0) == focusedID }) {
                chosen = exact
            } else {
                preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .windowChanged,
                    detail: "检测到多个普通窗口，请先聚焦目标窗口后重试"
                )
                continue
            }

            let wid = WindowGatherAX.windowID(of: chosen)
            if item.selectedPID != nil {
                guard let target = expectedWindows[pid], target.id == wid,
                      let app = NSRunningApplication(processIdentifier: pid),
                      WorkspaceWindowMove.launchIdentity(app) == target.launch else {
                    preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                        bundleID: item.entry.bundleID, displayName: item.entry.displayName, pid: pid,
                        status: .windowChanged, detail: "目标窗口与预览不一致，请重新聚焦后重试")
                    continue
                }
            }
            let title = WindowGatherAX.title(of: chosen)
            let appItem = GatheredAppItem(pid: pid, name: item.entry.displayName, preferredTitle: title, windowID: wid,
                                          identity: .bundle(item.entry.bundleID))
            accessibleWindows.append(WindowGatherPlacement.Window(item: appItem, element: chosen))
        }

        guard validTarget() else { return expired() }
        let location = WindowGatherLocation(displayID: targetDisplay.id, spaceID: currentSpace)
        var group = groupStore.create(
            at: location,
            customFrame: resolvedLayout.customAppKitFrame,
            mode: resolvedLayout.mode,
            layout: resolvedLayout.layout
        )
        let stageAX = stageAXFrame(for: group, on: targetDisplay)
        let previousGroups = groupStore.groups
        let prepared = WindowGatherPlacement.Prepared(accessible: accessibleWindows, offSpace: [])
        let placeResult = await WindowGatherPlacement.place(
            prepared,
            in: group,
            frame: stageAX,
            on: targetDisplay,
            policy: .currentDesktopOnly
        )

        let placedByPID: [pid_t: GatheredAppItem] = Dictionary(uniqueKeysWithValues: placeResult.placed.map { ($0.pid, $0) })
        let constrainedNames = Set(placeResult.constrained)

        if !placeResult.placed.isEmpty {
            group.replaceApps(with: placeResult.placed)
            groupStore.submit(group)
            step = .active
            restoreRegionFronts(group)
            rememberWorkspaceMove(group: group, moves: placeResult.reversible, before: previousGroups)
        }

        var finalResults: [WorkspaceRestoreAppResult] = []
        for item in confirmed.items {
            if let pre = preIssues[item.entry.bundleID] {
                finalResults.append(pre)
                continue
            }
            guard let pid = resolvedPIDs[item.entry.bundleID] else { continue }
            if placedByPID[pid] != nil {
                let isConstrained = constrainedNames.contains(item.entry.displayName)
                finalResults.append(WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: isConstrained ? .constrained : .placed,
                    detail: isConstrained ? "受应用窗口最小/最大尺寸限制" : nil
                ))
            } else {
                let reason = placeResult.issues[pid] ?? "窗口未能完成摆放"
                finalResults.append(WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .failed(reason),
                    detail: reason
                ))
            }
        }

        let ok = finalResults.filter(\.succeeded).count
        let receipt = WorkspaceRestoreReceipt(
            planID: confirmed.id,
            templateID: confirmed.template.id,
            templateName: confirmed.template.name,
            displayName: targetDisplay.name,
            compressed: resolvedLayout.compressed,
            results: finalResults,
            summary: "工作区「\(confirmed.template.name)」已恢复 \(ok)/\(finalResults.count) 个应用。"
        )
        lastWorkspaceReceipt = receipt
        statusNotice = receipt.summary
        activeWorkspacePreview = nil
        return receipt
    }
}

extension WindowGatherController {
    private var connectedDisplays: [MenuBarDisplay] {
        NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
    }

    func startGroupProfiles() {
        guard profiles == nil else { return }
        profiles = WindowGroupProfiles()
        switchProfileIfNeeded()
        let center = NSWorkspace.shared.notificationCenter
        observations.append(center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveProfile()
                self?.cancelRelaunches()
                // Subsequent per-app termination events during logout are not user edits.
                self?.profiles = nil
            }
        })
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                      NSWorkspace.screensDidWakeNotification] {
            observations.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, self.profiles != nil else { return }
                    if note.name == NSWorkspace.didLaunchApplicationNotification,
                       let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                       self.relaunches[app.processIdentifier] == nil, let identity = WindowAppIdentity(app),
                       let group = self.groupStore.destination(for: identity) {
                        self.relaunches[app.processIdentifier] = (group.id, nil)
                        self.scheduleReturn(app.processIdentifier)
                    }
                    if !self.waitingGroups.isEmpty ||
                        (note.name != NSWorkspace.didLaunchApplicationNotification && self.waitingGroupCount > 0) {
                        self.scheduleProfileSwitch()
                    }
                }
            })
        }
    }

    func scheduleProfileSwitch() {
        guard profiles != nil else { return }
        switchTask?.cancel()
        switchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            guard let self else { return }
            if self.isBusy { self.scheduleProfileSwitch(); return }
            self.switchProfileIfNeeded()
        }
    }

    private func switchProfileIfNeeded() {
        let displays = connectedDisplays
        guard let profiles, !displays.isEmpty else { return }
        let missingSpace = groups.contains { group in
            guard let id = group.location.spaceID else { return false }
            let spaces = WindowGatherSpaceManager.listSpaces(for: group.location.displayID)
            return !spaces.isEmpty && !spaces.contains { $0.spaceID == id }
        }
        if Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)), !missingSpace {
            reconnectWaitingGroups()
            return
        }
        // Never serialize the remaining subset of an unplugged layout under
        // the new display set, even during a multi-step dock transition.
        saveTask?.cancel()
        cancelRelaunches()
        loadingProfile = true
        defer { loadingProfile = false }
        profileDisplays = displays
        groupStore = WindowGatherGroups()
        waitingGroups = profiles.load(displays: displays)
        pendingProfileNumbers = Set(waitingGroups.map(\.number))
        groupStore.reserve(pendingProfileNumbers)
        undoExpiry?.cancel()
        undoBatch = nil
        activeWorkspacePreview = nil
        lastWorkspaceReceipt = nil
        if editingGroupID != nil || step == .active { beginNewGroup() }
        closeStagePreview()
        reconnectWaitingGroups()
        layoutSwitcherWindow()
    }

    func reconnectWaitingGroups() {
        let displays = connectedDisplays
        guard !isBusy, Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)) else { return }
        if !loadingProfile { reconnectWaitingMembers(on: displays) }
        guard !waitingGroups.isEmpty else { return }
        let result = WindowGroupMigration.resolve(waitingGroups, displays: displays,
                                                  localGroupNumbers: pendingProfileNumbers)
        guard !result.groups.isEmpty else { return }
        var next = groupStore
        do {
            try next.reconnect(result.groups)
            waitingGroups = result.deferred
            pendingProfileNumbers.formIntersection(waitingGroups.map(\.number))
            next.reserve(Set(waitingGroups.map(\.number)))
            groupStore = next
            if editingGroupID == nil && selectedPIDs.isEmpty { step = .active }
            layoutSwitcherWindow()
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    // Retry only vacant slots, keeping the UUID, layout, and live windows of
    // each group. Launch-driven moves must finish their own verification.
    private func reconnectWaitingMembers(on displays: [MenuBarDisplay]) {
        let pending = groups.filter { !$0.waitingApps.isEmpty && $0.id != editingGroupID }
        guard !pending.isEmpty, AXIsProcessTrusted() else { return }
        let snapshots = pending.compactMap { try? WindowGroupMigration.snapshot([$0], displays: displays).first }
        let matches = WindowGroupMigration.resolve(snapshots, displays: displays,
                                                    localGroupNumbers: Set(snapshots.map(\.number)))
        var next = groupStore
        for match in matches.groups {
            guard let source = pending.first(where: { $0.number == match.number && $0.location == match.location }) else { continue }
            for (slot, resolved) in zip(source.members, match.members) {
                guard let waiting = slot.waitingApp, let item = resolved.app, item.windowID != nil,
                      relaunches[item.pid] == nil, next.owner(of: item.pid) == nil,
                      let group = next.destination(for: waiting.identity), group.id == source.id,
                      let restored = group.returning(item) else { continue }
                next.submit(restored)
            }
        }
        guard next.groups != groups else { return }
        groupStore = next
        groupsChanged()
    }

    func portableGroups() throws -> [PortableWindowGroup] {
        let active = try WindowGroupMigration.snapshot(groups, displays: connectedDisplays)
        let numbers = Set(active.map(\.number))
        return (active + waitingGroups.filter { !numbers.contains($0.number) }).sorted { $0.number < $1.number }
    }

    private func scheduleProfileSave() {
        guard profiles != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.saveProfile()
        }
    }

    private func saveProfile() {
        guard let profiles, !profileDisplays.isEmpty,
              Set(connectedDisplays.map(\.id)) == Set(profileDisplays.map(\.id)) else { return }
        do {
            let snapshot = try portableGroups()
            profiles.save(snapshot, displays: profileDisplays)
        } catch {
            // During hot unplug or process termination, retain the last complete snapshot.
            return
        }
    }

    /// Validate the complete batch before committing any of the five preference modules.
    func prepareGroupImport(_ incoming: [PortableWindowGroup]) throws -> (apply: () -> Void, summary: String) {
        let displays = connectedDisplays
        guard !isBusy, Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)) else {
            throw PortableConfigurationError.invalidWindowGroup("正在切换屏幕或调整窗口，请稍后重试。")
        }
        let result = WindowGroupMigration.resolve(incoming, displays: displays)
        var next = groupStore
        try next.reconnect(result.groups)
        let applied = Set(result.groups.map(\.number))
        var waiting = waitingGroups.filter { !applied.contains($0.number) }
        // A snapshot from another office must not occupy a slot on the
        // laptop-only profile. Keep only groups that belong to this setup.
        let names = Set(displays.map { WindowGroupMigration.displayName($0) })
        for pending in result.deferred where names.contains(pending.displayName) {
            if !waiting.contains(where: { $0.number == pending.number }),
               !next.groups.contains(where: { $0.number == pending.number }) { waiting.append(pending) }
        }
        next.reserve(Set(waiting.map(\.number)))
        return ({ [weak self] in
            guard let self else { return }
            self.waitingGroups = waiting
            self.pendingProfileNumbers.subtract(applied)
            self.groupStore = next
            if !result.groups.isEmpty {
                self.undoBatch = nil
                self.activeWorkspacePreview = nil
                self.lastWorkspaceReceipt = nil
                self.step = .active
            }
            self.layoutSwitcherWindow()
            self.saveProfile()
        }, result.summary)
    }
}

extension WindowGatherController {
    private func cancelRelaunches() {
        for entry in relaunches.values { entry.task?.cancel() }
        relaunches.removeAll()
    }

    // Only observed launches are eligible. Activation can retry a slow or
    // initially windowless launch, but cannot pull in a pre-existing process.
    private func scheduleReturn(_ pid: pid_t) {
        guard let entry = relaunches[pid], entry.task == nil,
              let app = NSRunningApplication(processIdentifier: pid), let identity = WindowAppIdentity(app),
              let launch = WorkspaceWindowMove.launchIdentity(app) else { return }
        let groupID = entry.group
        relaunches[pid]?.task = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.relaunches[pid]?.task = nil } }
            var attempts = 0
            for delay in [350, 450, 700, 1000, 1500, 2000, 3000, 4000, 5000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self else { return }
                guard !app.isTerminated, self.owner(of: pid) == nil,
                      let group = self.groupStore.destination(for: identity), group.id == groupID else {
                    self.relaunches[pid] = nil
                    return
                }
                guard !self.isBusy, !self.isPreviewingStage, !app.isHidden, app.activationPolicy == .regular,
                      app.isFinishedLaunching, AXIsProcessTrusted() else { continue }
                let name = app.localizedName ?? group.waitingApps.first { $0.identity == identity }?.name ?? "应用"
                let resolved = await Task.detached(priority: .utility) {
                    await WindowGatherPlacement.SingleWindowMove.resolveReturn(
                        pid: pid, name: name, identity: identity, launch: launch, into: group)
                }.value
                guard !Task.isCancelled, !app.isTerminated, WorkspaceWindowMove.launchIdentity(app) == launch else { return }
                guard let (move, window) = resolved, !self.isBusy, !self.isPreviewingStage, !app.isHidden,
                      self.owner(of: pid) == nil, self.groupStore.destination(for: identity) == group,
                      let display = self.returnDisplay(for: group) else { continue }
                guard !NSWorkspace.shared.runningApplications.contains(where: {
                    !$0.isTerminated && $0.activationPolicy == .regular && $0.processIdentifier != pid &&
                        WindowAppIdentity($0) == identity
                }) else { return }

                if await self.returnWindow(window, using: move, app: app, launch: launch, on: display) {
                    self.relaunches[pid] = nil
                    return
                }
                // Allow an initializing window one more placement attempt.
                attempts += 1
                if attempts == 2 { return }
            }
        }
    }

    private func returnDisplay(for group: WindowGatherGroup) -> MenuBarDisplay? {
        let displays = connectedDisplays
        guard Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)),
              let display = displays.first(where: { $0.id == group.location.displayID }) else { return nil }
        if let space = group.location.spaceID,
           !WindowGatherSpaceManager.listSpaces(for: display.id).contains(where: { $0.spaceID == space }) { return nil }
        return display
    }

    private func returnWindow(_ window: WindowGatherPlacement.Window, using move: WindowGatherPlacement.SingleWindowMove,
                              app: NSRunningApplication, launch: Date, on display: MenuBarDisplay) async -> Bool {
        isBusy = true
        defer { isBusy = false; groupsChanged() }
        let pid = move.item.pid
        let result = await WindowGatherPlacement.place(.init(accessible: [window], offSpace: []),
            in: move.target, frame: stageAXFrame(for: move.target, on: display), on: display, policy: .confirmedWindow)
        // Placement refreshes AX proxies when a window changes Spaces. Use the
        // frame from the verified destination proxy, not the old source proxy.
        guard !Task.isCancelled, !app.isTerminated, WorkspaceWindowMove.launchIdentity(app) == launch,
              move.confirms(result.placed, live: group(id: move.original.id)),
              returnDisplay(for: move.target)?.bounds == display.bounds,
              let stage = WindowGatherStage.current(on: display.id), let frame = result.frames[pid],
              move.accepts(frame, on: display, stage: stage) else { return false }
        var restored = move.target
        if app.isActive { restored.bringToFront(pid) }
        groupStore.submit(restored)
        if editingGroupID == restored.id {
            selectedPIDs.insert(pid)
            refreshDiscovery()
            draftLayout.assign(pid, to: restored.layout.region(for: pid))
        }
        return true
    }
}

extension WindowGatherController {
    /// Coalesce screen, Space and activation notifications while Dock settles.
    /// Only touch a group's original window, without activating it.
    private func scheduleDockFit() {
        dockTask?.cancel()
        guard !groups.isEmpty else {
            previousStages.removeAll()
            return
        }
        dockTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            guard let self, !self.isBusy, AXIsProcessTrusted() else { return }
            await self.fitVisibleGroups()
        }
    }

    private func fitVisibleGroups() async {
        let displays = connectedDisplays
        guard Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)) else { return }
        let dock = WindowDockGeometry.dockFrame()
        let ids = Set(groups.map(\.id))
        previousStages = previousStages.filter { ids.contains($0.key) }
        for group in groups where isVisible(group) {
            guard let display = displays.first(where: { $0.id == group.location.displayID }) else { continue }
            let stage = WindowGatherStage(display: display, dock: dock)
            let prior = previousStages[group.id]
            guard prior != stage else { continue }
            let observed = WindowGatherAX.serverWindows(for: Set(group.apps.map(\.pid)))
            let target = stage.frame(for: group, display: display)
            for item in group.apps {
                guard !Task.isCancelled, !isBusy, self.group(id: group.id) == group, isVisible(group) else { return }
                let candidates = observed[item.pid, default: []]
                guard let id = item.windowID, let current = candidates.first(where: { $0.id == id && $0.onScreen }),
                      stage.screen.contains(CGPoint(x: current.frame.midX, y: current.frame.midY)),
                      group.location.spaceID.map({ WindowGatherPlacement.belongs(item, to: $0, on: display) }) ?? true else { continue }
                let slot = group.frame(for: item.pid, in: target)
                let wasTiled = prior.map {
                    WindowGatherAX.matches(current.frame, intended: group.frame(for: item.pid, in: $0.frame(for: group, display: display)))
                } ?? false
                let overlapsDock = dock.map { display.bounds.contains($0) && $0.intersects(current.frame) } ?? false
                guard wasTiled || overlapsDock,
                      !stage.usable.contains(current.frame) || !WindowGatherAX.matches(current.frame, intended: slot),
                      let element = WindowGatherAX.windows(for: item.pid).first(where: {
                          WindowGatherAX.windowID(of: $0, candidates: candidates) == id
                      }), !WindowGatherAX.isMinimized(element), !WindowGatherAX.isFullscreen(element),
                      let actual = WindowGatherAX.frame(of: element),
                      WindowGatherAX.matches(actual, intended: current.frame) else { continue }
                await stage.place(slot, on: element)
            }
            guard !Task.isCancelled else { return }
            previousStages[group.id] = stage
        }
    }
}

extension WindowGatherController {
    func moveShakenWindow(_ item: GatheredAppItem, to groupID: UUID) {
        guard !isBusy, !isPreviewingStage else { return reportShakenMove("正在调整窗口，请稍后重试。") }
        guard AXIsProcessTrusted() else { return reportShakenMove("请先授予 XTools 辅助功能权限。") }
        guard let destination = group(id: groupID) else { return reportShakenMove("目标分组已解散。") }
        guard let display = display(for: destination.location.displayID) else {
            return reportShakenMove("目标显示器已断开。")
        }
        guard item.pid != getpid(), let move = WindowGatherPlacement.ShakenMove(item: item, into: destination),
              let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated, !app.isHidden,
              let launch = WorkspaceWindowMove.launchIdentity(app) else {
            return reportShakenMove("原窗口已不可用，请重新选择。")
        }
        isBusy = true
        dockTask?.cancel()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.groupsChanged()
            }
            @MainActor func stillValid() -> Bool {
                !Task.isCancelled && AXIsProcessTrusted() && !app.isTerminated && !app.isHidden &&
                    WorkspaceWindowMove.launchIdentity(app) == launch &&
                    self.group(id: groupID) == destination && self.display(for: display.id)?.bounds == display.bounds
            }
            // Resolve the exact window while its source desktop is still visible.
            guard let window = await Task.detached(priority: .userInitiated, operation: { move.exactWindow() }).value,
                  stillValid() else {
                return self.reportShakenMove("原窗口无法移动。请确认它仍在当前桌面且未最小化或全屏。")
            }
            if !self.isVisible(destination), !(await self.visit(destination.location, on: display)) {
                return self.reportShakenMove(self.statusNotice ?? "无法切换到目标桌面。")
            }
            guard stillValid(), self.isVisible(destination),
                  WindowGatherAX.serverWindows(for: [item.pid])[item.pid]?.contains(where: { $0.id == item.windowID }) == true else {
                return self.reportShakenMove("窗口、分组或目标桌面已变化，请重试。")
            }
            let stage = self.stageAXFrame(for: move.target, on: display)
            let result = await WindowGatherPlacement.place(.init(accessible: [window], offSpace: []),
                in: move.target, frame: stage, on: display, policy: .confirmedWindow)
            guard move.confirms(result.placed, live: self.group(id: groupID)) else {
                return self.reportShakenMove(result.issues[item.pid] ?? "未能移入目标分组，已保留原分组。")
            }
            // A proxy may change across Spaces. Raise only the verified destination window.
            guard let moved = await Task.detached(priority: .userInitiated, operation: { move.exactWindow() }).value,
                  stillValid(), self.isVisible(destination),
                  let live = WindowGatherStage.current(on: display.id),
                  let actual = WindowGatherAX.frame(of: moved.element), move.accepts(actual, on: display, stage: live),
                  destination.location.spaceID.map({ WindowGatherPlacement.belongs(item, to: $0, on: display) }) ?? true else {
                return self.reportShakenMove("无法确认窗口已移到目标桌面的可用区域，已保留原分组。")
            }
            self.groupStore.submit(move.target)
            WindowGatherAX.bringApplicationToFront(pid: item.pid)
            WindowGatherAX.raise(moved.element)
            app.activate()
            self.switchers[groupID]?.orderFrontRegardless()
            let message = "已将「\(item.name)」移入\(destination.name)。"
            self.statusNotice = message
            if !result.constrained.isEmpty { self.reportShakenMove(message + "窗口大小受应用限制。") }
        }
    }

    private func reportShakenMove(_ message: String) {
        statusNotice = message
        onShakenWindowFeedback?(message)
    }
}
